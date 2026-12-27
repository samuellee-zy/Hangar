// Hangar's signed private stdio helper. One process and one encrypted protocol store per account.
package main

import (
	"bufio"
	"cmp"
	"context"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	_ "github.com/mattn/go-sqlite3"
	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/proto/waHistorySync"
	"go.mau.fi/whatsmeow/store/sqlstore"
	"go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
	"google.golang.org/protobuf/proto"
)

type packet struct {
	Version                                                                        int
	ID, Op, Account, Key, Remote, Destination, Body, ClientID, Query, Name, Before string
	Deadline                                                                       int64
	Recipients, Known                                                              []string
	Pair                                                                           bool
}
type object = map[string]any
type session struct {
	phone             phoneHistory
	client            *whatsmeow.Client
	db                *sql.DB
	mu                sync.Mutex
	output            *json.Encoder
	account, expected string
	since             int64
}

func (s *session) emit(row object) {
	s.mu.Lock()
	defer s.mu.Unlock()
	row["account"] = s.account
	row["version"] = 1
	_ = s.output.Encode(row)
}
func (s *session) identity() string {
	if id := s.client.Store.GetJID(); !id.IsEmpty() {
		return id.ToNonAD().String()
	}
	return ""
}
func validChat(raw string) (types.JID, error) {
	j, err := types.ParseJID(raw)
	if err != nil || j.Device != 0 || j.User == "" || len(raw) > 128 || (j.Server != types.DefaultUserServer && j.Server != types.HiddenUserServer && j.Server != types.GroupServer) {
		return types.EmptyJID, errors.New("invalid destination")
	}
	return j, nil
}
func (s *session) observe(evt *events.Message) {
	j, err := validChat(evt.Info.Chat.ToNonAD().String())
	if err != nil || evt.IsViewOnce || evt.IsViewOnceV2 || evt.IsViewOnceV2Extension {
		return
	}
	id := evt.Info.ID
	timestamp := evt.Info.Timestamp.UnixMilli()
	now := time.Now().UnixMilli()
	if id == "" || timestamp <= 0 || timestamp > now+300000 {
		return
	}
	msg := evt.Message
	if protocol := msg.GetProtocolMessage(); protocol != nil {
		original := protocol.GetKey().GetID()
		if original == "" && protocol.GetType() != waE2E.ProtocolMessage_EPHEMERAL_SETTING {
			return
		}
		s.updatePhone(j.String(), original, protocol, timestamp)
		switch protocol.GetType() {
		case waE2E.ProtocolMessage_EPHEMERAL_SETTING:
			_, _ = s.db.Exec("INSERT OR REPLACE INTO timers VALUES(?,?)", j.String(), protocol.GetEphemeralExpiration())
			return
		case waE2E.ProtocolMessage_REVOKE:
			_, _ = s.db.Exec("INSERT INTO timeline(chat,id,sender,body,ts,expires,updated,deleted) VALUES(?,?,'','',?,?,?,1) ON CONFLICT(chat,id) DO UPDATE SET body='',deleted=1,updated=excluded.updated", j.String(), original, timestamp, now+30*86400000, timestamp)
			return
		case waE2E.ProtocolMessage_MESSAGE_EDIT:
			edited := protocol.GetEditedMessage()
			body := cmp.Or(edited.GetConversation(), edited.GetExtendedTextMessage().GetText())
			if body != "" {
				_, _ = s.db.Exec("UPDATE timeline SET body=?,updated=? WHERE chat=? AND id=? AND deleted=0 AND updated<=?", body, timestamp, j.String(), original, timestamp)
			}
			return
		default:
			return
		}
	}
	body := cmp.Or(msg.GetConversation(), msg.GetExtendedTextMessage().GetText())
	if body == "" || len(body) > 65536 || timestamp < now-30*86400000 {
		return
	}
	expiry := timestamp + 30*86400000
	duration := cmp.Or(evt.SourceWebMsg.GetEphemeralDuration(), msg.GetExtendedTextMessage().GetContextInfo().GetExpiration())
	if duration != 0 {
		expiry = min(expiry, timestamp+int64(duration)*1000)
	} else if evt.IsEphemeral {
		return
	}
	if expiry <= now {
		return
	}
	sender := evt.Info.Sender.ToNonAD().String()
	if evt.Info.IsFromMe {
		sender = s.identity()
	}
	_, err = s.db.Exec("INSERT INTO timeline(chat,id,sender,body,ts,expires,updated,deleted) VALUES(?,?,?,?,?,?,?,0) ON CONFLICT(chat,id) DO NOTHING", j.String(), id, sender, body, timestamp, expiry, timestamp)
	if err == nil {
		_, _ = s.db.Exec("INSERT OR IGNORE INTO threads(id,label) VALUES(?,?)", j.String(), j.String())
	}
}
func (s *session) event(value any) {
	switch evt := value.(type) {
	case *events.Connected:
		identity := s.identity()
		if identity != "" && (s.expected == "" || s.expected == identity) {
			s.emit(object{"event": "connected", "remote": identity, "since": s.since})
		}
	case *events.LoggedOut:
		s.emit(object{"event": "revoked"})
	case *events.Disconnected:
		s.emit(object{"event": "offline"})
	case *events.Message:
		s.observe(evt)
	case *events.HistorySync:
		for _, chat := range evt.Data.GetConversations() {
			jid, err := validChat(chat.GetID())
			if err != nil {
				continue
			}
			_, _ = s.db.Exec("INSERT OR REPLACE INTO timers VALUES(?,?)", jid.String(), chat.GetEphemeralExpiration())
			label := cmp.Or(chat.GetDisplayName(), chat.GetName(), jid.String())
			_, _ = s.db.Exec("INSERT INTO threads VALUES(?,?) ON CONFLICT(id) DO UPDATE SET label=excluded.label", jid.String(), label)
			phone := evt.Data.GetSyncType() == waHistorySync.HistorySync_ON_DEMAND
			var batch []readMessage
			for _, entry := range chat.GetMessages() {
				msg, err := s.client.ParseWebMessage(jid, entry.GetMessage())
				if err == nil && msg != nil {
					s.observe(msg)
					if phone && len(batch) < 100 {
						if m, ok := s.historyEntry(msg); ok {
							batch = append(batch, m)
						}
					}
				}
			}
			if phone {
				s.deliverPhone(jid.String(), batch)
			}
		}
	}
}
func (s *session) handle(ctx context.Context, r packet) (object, error) {
	if r.Account != s.account || r.Remote == "" || r.Remote != s.identity() || s.expected != "" && s.expected != r.Remote {
		return nil, errors.New("account changed")
	}
	now := time.Now().UnixMilli()
	if _, err := s.db.ExecContext(ctx, "DELETE FROM timeline WHERE expires<=?", now); err != nil {
		return nil, err
	}
	switch r.Op {
	case "list", "contacts":
		contacts, err := s.client.Store.Contacts.GetAllContacts(ctx)
		if err != nil {
			return nil, err
		}
		names := map[string]string{}
		peers := []object{}
		for id, c := range contacts {
			key := id.ToNonAD().String()
			if _, err := validChat(key); err != nil {
				continue
			}
			name := cmp.Or(c.FullName, c.PushName, c.FirstName, c.BusinessName, key)
			names[key] = name
			peers = append(peers, object{"id": key, "name": name})
		}
		sort.Slice(peers, func(i, j int) bool { return peers[i]["name"].(string) < peers[j]["name"].(string) })
		if r.Op == "contacts" {
			return object{"peers": peers[:min(len(peers), 3000)]}, nil
		}
		rows, err := s.db.QueryContext(ctx, "SELECT t.id,t.label FROM threads t LEFT JOIN timeline m ON m.chat=t.id GROUP BY t.id ORDER BY MAX(m.ts) DESC,t.id LIMIT 2000")
		if err != nil {
			return nil, err
		}
		defer rows.Close()
		threads := []object{}
		for rows.Next() {
			var id, label string
			if err = rows.Scan(&id, &label); err != nil {
				return nil, err
			}
			threads = append(threads, object{"id": id, "label": cmp.Or(names[id], label), "group": strings.HasSuffix(id, "@g.us")})
		}
		return object{"threads": threads, "since": s.since}, rows.Err()
	case "search", "history":
		if r.Op == "history" {
			if _, err := validChat(r.Destination); err != nil {
				return nil, err
			}
		}
		if r.Op == "search" && strings.TrimSpace(r.Query) == "" {
			return object{"messages": []object{}}, nil
		}
		if r.Op == "history" && strings.HasPrefix(r.Before, "phone:") {
			return s.older(ctx, r)
		}
		deleted := []string{}
		inMemory := s.knownPhone(r.Destination, r.Known, now)
		if len(r.Known) > 500 {
			return nil, errors.New("too many known messages")
		}
		if r.Op == "history" && len(r.Known) > 0 {
			// Resolve only requested IDs. A vanished or expired message must leave the open timeline.
			params := []any{r.Destination, now}
			for _, id := range r.Known {
				params = append(params, id)
			}
			placeholders := strings.TrimSuffix(strings.Repeat("?,", len(r.Known)), ",")
			known, err := s.db.QueryContext(ctx, "SELECT id FROM timeline WHERE chat=? AND expires>? AND deleted=0 AND id IN ("+placeholders+")", params...)
			if err != nil {
				return nil, err
			}
			remaining := map[string]bool{}
			for known.Next() {
				var id string
				if err = known.Scan(&id); err != nil {
					known.Close()
					return nil, err
				}
				remaining[id] = true
			}
			err = known.Err()
			known.Close()
			if err != nil {
				return nil, err
			}
			for _, id := range r.Known {
				if _, ok := inMemory[id]; !remaining[id] && !ok {
					deleted = append(deleted, id)
				}
			}
		}
		before := r.Before
		rows, err := s.db.QueryContext(ctx, `SELECT chat,id,sender,body,ts,expires FROM timeline WHERE deleted=0 AND expires>? AND
     ((?='history' AND chat=?) OR (?='search' AND instr(lower(body),lower(?))>0))
     AND (?='' OR (ts,id)<(SELECT ts,id FROM timeline WHERE chat=? AND id=?)) ORDER BY ts DESC,id DESC LIMIT 51`,
			now, r.Op, r.Destination, r.Op, r.Query, before, r.Destination, before)
		if err != nil {
			return nil, err
		}
		defer rows.Close()
		items := []object{}
		next := ""
		size := 0
		for rows.Next() {
			var chat, id, sender, body string
			var ts, expires int64
			if err = rows.Scan(&chat, &id, &sender, &body, &ts, &expires); err != nil {
				return nil, err
			}
			if len(items) == 50 || size+len(body) > 256*1024 {
				next = items[len(items)-1]["id"].(string)
				break
			}
			size += len(body)
			items = append(items, object{"id": id, "chat": chat, "sender": sender, "body": body, "ts": ts, "expires": expires})
		}
		if r.Op == "history" && next == "" && len(items) > 0 {
			next = "phone:" + items[len(items)-1]["id"].(string)
		}
		for _, m := range inMemory {
			if size+len(m.body) > 512*1024 {
				break
			}
			items = append(items, m.row())
			size += len(m.body)
		}
		return object{"messages": items, "deleted": deleted, "next": next, "since": s.since}, rows.Err()
	case "members":
		dest, err := validChat(r.Destination)
		if err != nil || dest.Server != types.GroupServer {
			return nil, errors.New("invalid group")
		}
		g, err := s.client.GetGroupInfo(ctx, dest)
		if err != nil {
			return nil, err
		}
		members := []string{}
		for _, p := range g.Participants {
			members = append(members, p.JID.ToNonAD().String())
		}
		return object{"members": members}, nil
	case "open":
		if len(r.Recipients) < 1 || len(r.Recipients) > 8 {
			return nil, errors.New("invalid recipients")
		}
		ids := []types.JID{}
		seen := map[string]bool{}
		for _, v := range r.Recipients {
			jid, err := validChat(v)
			if err != nil || jid.Server == types.GroupServer || seen[v] {
				return nil, errors.New("invalid recipient")
			}
			seen[v] = true
			ids = append(ids, jid)
		}
		if len(ids) == 1 {
			return object{"id": ids[0].String()}, nil
		}
		name := strings.TrimSpace(r.Name)
		if name == "" || utf8.RuneCountInString(name) > 25 {
			return nil, errors.New("name required")
		}
		group, err := s.client.CreateGroup(ctx, whatsmeow.ReqCreateGroup{Name: name, Participants: ids})
		if err != nil {
			return nil, err
		}
		_, err = s.db.ExecContext(ctx, "INSERT OR REPLACE INTO threads VALUES(?,?)", group.JID.String(), name)
		return object{"id": group.JID.String()}, err
	case "send":
		dest, err := validChat(r.Destination)
		if err != nil || strings.TrimSpace(r.Body) == "" || len(r.Body) > 16384 || len(r.ClientID) != 36 {
			return nil, errors.New("invalid message")
		}
		// The host persists its outbox ID before dispatch. WhatsApp's echo carries this same ID.
		var duration uint32
		if err := s.db.QueryRowContext(ctx, "SELECT duration FROM timers WHERE chat=?", dest.String()).Scan(&duration); err != nil && !errors.Is(err, sql.ErrNoRows) {
			return nil, err
		}
		message := &waE2E.Message{Conversation: proto.String(r.Body)}
		if duration > 0 {
			message = &waE2E.Message{ExtendedTextMessage: &waE2E.ExtendedTextMessage{Text: proto.String(r.Body), ContextInfo: &waE2E.ContextInfo{Expiration: proto.Uint32(duration)}}}
		}
		response, err := s.client.SendMessage(ctx, dest, message, whatsmeow.SendRequestExtra{ID: r.ClientID})
		if err != nil || response.ID != r.ClientID || response.Timestamp.IsZero() {
			return nil, errors.New("delivery uncertain")
		}
		_, err = s.db.ExecContext(ctx, "INSERT OR IGNORE INTO threads VALUES(?,?)", dest.String(), dest.String())
		if err == nil {
			expiry := response.Timestamp.Add(30 * 24 * time.Hour)
			if duration > 0 {
				expiry = minTime(expiry, response.Timestamp.Add(time.Duration(duration)*time.Second))
			}
			_, err = s.db.ExecContext(ctx, "INSERT OR IGNORE INTO timeline VALUES(?,?,?,?,?,?,?,0)", dest.String(), response.ID, s.identity(), r.Body, response.Timestamp.UnixMilli(), expiry.UnixMilli(), response.Timestamp.UnixMilli())
		}
		return object{"id": response.ID, "chat": dest.String(), "ts": response.Timestamp.UnixMilli(), "sender": s.identity()}, err
	case "logout":
		return object{}, s.client.Logout(ctx)
	default:
		return nil, errors.New("unsupported operation")
	}
}
func minTime(a, b time.Time) time.Time {
	if a.Before(b) {
		return a
	}
	return b
}
func run() error {
	if len(os.Args) != 2 || !filepath.IsAbs(os.Args[1]) {
		return errors.New("profile required")
	}
	reader := bufio.NewScanner(os.Stdin)
	reader.Buffer(make([]byte, 8192), 128*1024)
	if !reader.Scan() {
		return nil
	}
	var init packet
	if json.Unmarshal(reader.Bytes(), &init) != nil || init.Op != "start" || init.Version != 1 || init.Account == "" {
		return errors.New("invalid start")
	}
	key, err := hex.DecodeString(init.Key)
	if err != nil || len(key) != 32 {
		return errors.New("invalid key")
	}
	address := url.URL{Scheme: "file", Path: os.Args[1]}
	q := address.Query()
	q.Set("key", "x'"+hex.EncodeToString(key)+"'")
	q.Set("_foreign_keys", "on")
	q.Set("_busy_timeout", "5000")
	q.Set("_synchronous", "FULL")
	address.RawQuery = q.Encode()
	db, err := sql.Open("sqlite3", address.String())
	if err != nil {
		return err
	}
	defer db.Close()
	db.SetMaxOpenConns(4)
	var cipher string
	if err = db.QueryRow("PRAGMA cipher_version").Scan(&cipher); err != nil || cipher == "" {
		return errors.New("encrypted storage unavailable")
	}
	_, err = db.Exec(`CREATE TABLE IF NOT EXISTS hangar_binding(account TEXT PRIMARY KEY,since INTEGER NOT NULL);
 CREATE TABLE IF NOT EXISTS timers(chat TEXT PRIMARY KEY,duration INTEGER NOT NULL);
 CREATE TABLE IF NOT EXISTS threads(id TEXT PRIMARY KEY,label TEXT NOT NULL);
 CREATE TABLE IF NOT EXISTS timeline(chat TEXT,id TEXT,sender TEXT,body TEXT,ts INTEGER,expires INTEGER,updated INTEGER,deleted INTEGER,PRIMARY KEY(chat,id));
 CREATE INDEX IF NOT EXISTS chat_time ON timeline(chat,ts);`)
	if err != nil {
		return err
	}
	_, err = db.Exec("INSERT INTO hangar_binding(account,since) SELECT ?,? WHERE NOT EXISTS(SELECT 1 FROM hangar_binding)", init.Account, time.Now().UnixMilli())
	if err != nil {
		return err
	}
	var bound string
	var since int64
	if db.QueryRow("SELECT account,since FROM hangar_binding").Scan(&bound, &since) != nil || bound != init.Account {
		return errors.New("account mismatch")
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	container := sqlstore.NewWithDB(db, "sqlite3", nil)
	if err = container.Upgrade(ctx); err != nil {
		return err
	}
	device, err := container.GetFirstDevice(ctx)
	if err != nil {
		return err
	}
	client := whatsmeow.NewClient(device, nil)
	s := &session{db: db, client: client, account: init.Account, expected: init.Remote, output: json.NewEncoder(os.Stdout), since: since}
	if own := s.identity(); own != "" && init.Remote != "" && own != init.Remote {
		return errors.New("different account")
	}
	client.AddEventHandler(s.event)
	if device.ID == nil {
		if !init.Pair || init.Remote != "" {
			return errors.New("pairing required")
		}
		qr, err := client.GetQRChannel(ctx)
		if err != nil {
			return err
		}
		go func() {
			for item := range qr {
				if item.Event == "code" {
					s.emit(object{"event": "qr", "code": item.Code})
				} else if item.Event != "success" {
					s.emit(object{"event": "pairing-ended"})
				}
			}
		}()
	} else {
		s.emit(object{"event": "bound", "remote": s.identity(), "since": since})
	}
	go func() {
		if err := client.Connect(); err != nil {
			s.emit(object{"event": "offline"})
		}
	}()
	defer client.Disconnect()
	for reader.Scan() {
		var r packet
		if json.Unmarshal(reader.Bytes(), &r) != nil || r.Version != 1 || len(r.ID) != 36 {
			return errors.New("invalid packet")
		}
		deadline := time.UnixMilli(r.Deadline)
		if left := time.Until(deadline); left <= 0 || left > 32*time.Second {
			s.emit(object{"id": r.ID, "error": "expired"})
			continue
		}
		call, done := context.WithDeadline(ctx, deadline)
		result, err := s.handle(call, r)
		done()
		if err != nil || time.Now().After(deadline) {
			s.emit(object{"id": r.ID, "error": "The WhatsApp request could not be confirmed."})
		} else {
			s.emit(object{"id": r.ID, "result": result, "remote": s.identity()})
		}
	}
	return reader.Err()
}
func main() {
	if err := run(); err != nil {
		os.Exit(1)
	}
}
