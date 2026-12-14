package main

import (
	"database/sql"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
	"google.golang.org/protobuf/proto"
)

func TestDriverEncryptsEveryPooledConnection(t *testing.T) {
	path := filepath.Join(t.TempDir(), "fixture.db")
	open := func(key string) *sql.DB {
		db, err := sql.Open("sqlite3", "file:"+path+"?key=x%27"+strings.Repeat(key, 32)+"%27")
		if err != nil {
			t.Fatal(err)
		}
		return db
	}
	db := open("45")
	if _, err := db.Exec("CREATE TABLE fixture(body); INSERT INTO fixture VALUES('synthetic private fixture')"); err != nil {
		t.Fatal(err)
	}
	tx, err := db.Begin()
	if err != nil {
		t.Fatal(err)
	}
	var body string
	if err = db.QueryRow("SELECT body FROM fixture").Scan(&body); err != nil || body != "synthetic private fixture" {
		t.Fatal("second connection lost key", err)
	}
	tx.Rollback()
	db.Close()
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(data), "synthetic private fixture") || strings.HasPrefix(string(data), "SQLite format 3") {
		t.Fatal("unencrypted protocol store")
	}
	wrong := open("46")
	defer wrong.Close()
	if err = wrong.QueryRow("SELECT body FROM fixture").Scan(&body); err == nil {
		t.Fatal("wrong key opened protocol store")
	}
}

func TestOlderHistoryExpiryEditAndRevocation(t *testing.T) {
	chat := types.NewJID("101", types.DefaultUserServer)
	s := session{}
	event := events.Message{Info: types.MessageInfo{MessageSource: types.MessageSource{Chat: chat, Sender: chat}, ID: "old", Timestamp: time.Now().Add(-36 * 24 * time.Hour)},
		Message: &waE2E.Message{Conversation: proto.String("original")}}
	row, ok := s.historyEntry(&event)
	if !ok || row.body != "original" || row.expires > time.Now().Add(6*time.Minute).UnixMilli() {
		t.Fatal("older text visibility")
	}
	s.phone.recent = map[historyKey]readMessage{{chat.String(), "old"}: row}
	s.updatePhone(chat.String(), "old", &waE2E.ProtocolMessage{Type: waE2E.ProtocolMessage_MESSAGE_EDIT.Enum(), EditedMessage: &waE2E.Message{Conversation: proto.String("edited")}}, time.Now().UnixMilli())
	if s.knownPhone(chat.String(), []string{"old"}, time.Now().UnixMilli())["old"].body != "edited" {
		t.Fatal("missing edit")
	}
	event.IsViewOnce = true
	if _, ok = s.historyEntry(&event); ok {
		t.Fatal("view-once media entered history")
	}
	event.IsViewOnce = false
	event.IsEphemeral = true
	if _, ok = s.historyEntry(&event); ok {
		t.Fatal("unknown disappearing timer entered history")
	}
	s.updatePhone(chat.String(), "old", &waE2E.ProtocolMessage{Type: waE2E.ProtocolMessage_REVOKE.Enum()}, time.Now().UnixMilli())
	if len(s.knownPhone(chat.String(), []string{"old"}, time.Now().UnixMilli())) > 0 {
		t.Fatal("revoked message retained")
	}
	s.phone.recent[historyKey{chat.String(), "old"}] = row
	if len(s.knownPhone(chat.String(), []string{"old"}, row.expires+1)) > 0 {
		t.Fatal("expired message retained")
	}
}

func TestReadDoesNotCreateGroupAndRejectsOtherAccount(t *testing.T) {
	if _, err := validChat("bogus"); err == nil {
		t.Fatal("invalid chat accepted")
	}
	s := session{account: "fixture"}
	if _, err := s.handle(t.Context(), packet{Account: "unrelated", Op: "open"}); err == nil {
		t.Fatal("cross-account operation accepted")
	}
	// A read response for another group must never satisfy an outstanding handset request.
	s.phone.waiting = "one"
	s.phone.reply = make(chan []readMessage, 1)
	s.deliverPhone("two", nil)
	select {
	case <-s.phone.reply:
		t.Fatal("cross-chat history released")
	default:
	}
}
