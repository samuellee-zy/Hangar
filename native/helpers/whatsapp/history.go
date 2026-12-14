// Older phone history stays in this process for the duration of a reading session.
package main

import (
	"cmp"
	"context"
	"database/sql"
	"errors"
	"sort"
	"strings"
	"sync"
	"time"

	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
)

type historyKey struct{ chat, id string }
type readMessage struct {
	info             types.MessageInfo
	body, sender     string
	expires, updated int64
}

func (m readMessage) row() object {
	return object{"chat": m.info.Chat.String(), "id": m.info.ID, "sender": m.sender, "body": m.body, "ts": m.info.Timestamp.UnixMilli(), "expires": m.expires}
}

type phoneHistory struct {
	sync.Mutex
	recent  map[historyKey]readMessage
	waiting string
	reply   chan []readMessage
}

func (h *phoneHistory) purge(now int64) {
	for k, m := range h.recent {
		if m.expires <= now {
			delete(h.recent, k)
		}
	}
}
func (s *session) historyEntry(e *events.Message) (readMessage, bool) {
	var empty readMessage
	if e == nil || e.IsViewOnce || e.IsViewOnceV2 || e.IsViewOnceV2Extension || e.Info.ID == "" || e.Message.GetProtocolMessage() != nil {
		return empty, false
	}
	ts, now := e.Info.Timestamp.UnixMilli(), time.Now()
	body := cmp.Or(e.Message.GetConversation(), e.Message.GetExtendedTextMessage().GetText())
	if body == "" || len(body) > 65536 || ts <= 0 || ts > now.UnixMilli()+300000 {
		return empty, false
	}
	expires := now.Add(5 * time.Minute).UnixMilli()
	timer := cmp.Or(e.SourceWebMsg.GetEphemeralDuration(), e.Message.GetExtendedTextMessage().GetContextInfo().GetExpiration())
	if timer > 0 {
		expires = min(expires, ts+int64(timer)*1000)
	} else if e.IsEphemeral {
		return empty, false
	}
	if expires <= now.UnixMilli() {
		return empty, false
	}
	sender := e.Info.Sender.ToNonAD().String()
	if e.Info.IsFromMe {
		sender = s.identity()
	}
	return readMessage{info: e.Info, body: body, sender: sender, expires: expires, updated: ts}, true
}
func (s *session) deliverPhone(chat string, messages []readMessage) {
	h := &s.phone
	h.Lock()
	defer h.Unlock()
	if h.waiting != chat || h.reply == nil {
		return
	}
	sort.Slice(messages, func(i, j int) bool {
		a, b := messages[i].info, messages[j].info
		if a.Timestamp.Equal(b.Timestamp) {
			return a.ID > b.ID
		}
		return a.Timestamp.After(b.Timestamp)
	})
	select {
	case h.reply <- messages:
	default:
	}
}
func (s *session) updatePhone(chat, id string, p *waE2E.ProtocolMessage, ts int64) {
	h := &s.phone
	h.Lock()
	defer h.Unlock()
	k := historyKey{chat, id}
	m, ok := h.recent[k]
	if !ok {
		return
	}
	switch p.GetType() {
	case waE2E.ProtocolMessage_REVOKE:
		delete(h.recent, k)
	case waE2E.ProtocolMessage_MESSAGE_EDIT:
		msg := p.GetEditedMessage()
		body := cmp.Or(msg.GetConversation(), msg.GetExtendedTextMessage().GetText())
		if ts >= m.updated && len(body) <= 65536 {
			m.updated = ts
			m.body = body
			h.recent[k] = m
		}
	}
}
func (s *session) knownPhone(chat string, known []string, now int64) map[string]readMessage {
	h := &s.phone
	h.Lock()
	defer h.Unlock()
	h.purge(now)
	rows := map[string]readMessage{}
	for _, id := range known {
		if m, ok := h.recent[historyKey{chat, id}]; ok {
			rows[id] = m
		}
	}
	return rows
}
func (s *session) older(ctx context.Context, r packet) (object, error) {
	jid, err := validChat(r.Destination)
	if err != nil {
		return nil, err
	}
	id := strings.TrimPrefix(r.Before, "phone:")
	now := time.Now().UnixMilli()
	info := types.MessageInfo{MessageSource: types.MessageSource{Chat: jid}, ID: id}
	var ts int64
	var sender string
	if cached, ok := s.knownPhone(r.Destination, []string{id}, now)[id]; ok {
		info = cached.info
	} else if err = s.db.QueryRowContext(ctx, "SELECT ts,sender FROM timeline WHERE chat=? AND id=? AND deleted=0 AND expires>?", r.Destination, id, now).Scan(&ts, &sender); err == nil {
		info.Timestamp = time.UnixMilli(ts)
		info.IsFromMe = sender == s.identity()
	} else if errors.Is(err, sql.ErrNoRows) {
		return nil, errors.New("history anchor expired")
	} else {
		return nil, err
	}
	h := &s.phone
	replies := make(chan []readMessage, 1)
	h.Lock()
	h.waiting, h.reply = r.Destination, replies
	h.Unlock()
	defer func() { h.Lock(); h.waiting, h.reply = "", nil; h.Unlock() }()
	if _, err = s.client.SendPeerMessage(ctx, s.client.BuildHistorySyncRequest(&info, 50)); err != nil {
		return nil, err
	}
	select {
	case <-ctx.Done():
		return nil, ctx.Err()
	case rows := <-replies:
		items := []object{}
		next := ""
		size := 0
		h.Lock()
		defer h.Unlock()
		h.purge(time.Now().UnixMilli())
		if h.recent == nil {
			h.recent = map[historyKey]readMessage{}
		}
		for _, m := range rows {
			if m.info.Timestamp.After(info.Timestamp) || m.info.ID == id || m.expires <= time.Now().UnixMilli() {
				continue
			}
			if len(items) >= 50 || size+len(m.body) > 256*1024 {
				break
			}
			if len(h.recent) >= 500 {
				var oldest historyKey
				var end int64
				for k, v := range h.recent {
					if end == 0 || v.expires < end {
						oldest, end = k, v.expires
					}
				}
				delete(h.recent, oldest)
			}
			h.recent[historyKey{r.Destination, m.info.ID}] = m
			items = append(items, m.row())
			size += len(m.body)
			next = "phone:" + m.info.ID
		}
		return object{"messages": items, "next": next, "phone": true, "since": s.since}, nil
	}
}
