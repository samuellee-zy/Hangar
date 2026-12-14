//! Each database belongs to one verified connector identity. The Mac host supplies its Keychain key.
use rusqlite::{params, Connection, OptionalExtension};
use std::sync::{Arc, Mutex, MutexGuard};
use uuid::Uuid;

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum ChatStoreError {
    #[error("The encrypted conversation database could not be opened or updated.")]
    Database,
    #[error("The conversation or pending send changed.")]
    Destination,
}
type Result<T> = std::result::Result<T, ChatStoreError>;
impl From<rusqlite::Error> for ChatStoreError {
    fn from(_: rusqlite::Error) -> Self {
        Self::Database
    }
}
#[derive(uniffi::Record, Clone)]
pub struct ChatMessage {
    pub remote_id: String,
    pub sender: String,
    pub body: String,
    pub timestamp_ms: i64,
}
#[derive(uniffi::Record)]
pub struct PendingSend {
    pub id: String,
    pub draft_id: String,
    pub destination: Option<String>,
    pub body: String,
    pub status: String,
}

#[derive(uniffi::Object)]
pub struct ChatStore {
    db: Mutex<Connection>,
}
impl ChatStore {
    fn conn(&self) -> Result<MutexGuard<'_, Connection>> {
        self.db.lock().map_err(|_| ChatStoreError::Database)
    }
}
#[uniffi::export]
impl ChatStore {
    #[uniffi::constructor]
    pub fn open(path: String, key: Vec<u8>, identity: String, now_ms: i64) -> Result<Arc<Self>> {
        if key.len() != 32 || identity.is_empty() {
            return Err(ChatStoreError::Destination);
        }
        let mut db = Connection::open(path)?;
        let hex = key.iter().map(|b| format!("{b:02x}")).collect::<String>();
        db.execute_batch(&format!("PRAGMA key = \"x'{hex}'\";"))?;
        let version: String = db.query_row("PRAGMA cipher_version", [], |r| r.get(0))?;
        if version.is_empty() {
            return Err(ChatStoreError::Database);
        }
        db.execute_batch(
            "PRAGMA temp_store=MEMORY; PRAGMA secure_delete=ON; PRAGMA synchronous=FULL;",
        )?;
        let tx = db.transaction()?;
        tx.execute_batch("CREATE TABLE IF NOT EXISTS binding(identity TEXT PRIMARY KEY);
          CREATE TABLE IF NOT EXISTS messages(destination TEXT, remote_id TEXT, sender TEXT NOT NULL,
            body TEXT NOT NULL, timestamp_ms INTEGER NOT NULL, PRIMARY KEY(destination,remote_id));
          CREATE INDEX IF NOT EXISTS timeline ON messages(destination,timestamp_ms);
          CREATE TABLE IF NOT EXISTS drafts(destination TEXT PRIMARY KEY, body TEXT NOT NULL);
          CREATE TABLE IF NOT EXISTS outbox(id TEXT PRIMARY KEY,draft_id TEXT NOT NULL,destination TEXT,body TEXT NOT NULL,status TEXT NOT NULL);
          CREATE TABLE IF NOT EXISTS protocol_state(name TEXT PRIMARY KEY,value BLOB NOT NULL);
          CREATE TABLE IF NOT EXISTS directory(id INTEGER PRIMARY KEY CHECK(id=1), snapshot BLOB NOT NULL, updated INTEGER NOT NULL);
          CREATE TABLE IF NOT EXISTS receipts(id TEXT PRIMARY KEY,destination TEXT NOT NULL,remote_id TEXT NOT NULL,at INTEGER NOT NULL);")?;
        let existing: Option<String> = tx
            .query_row("SELECT identity FROM binding", [], |r| r.get(0))
            .optional()?;
        if existing.as_ref().is_some_and(|v| *v != identity) {
            return Err(ChatStoreError::Destination);
        }
        tx.execute("INSERT OR IGNORE INTO binding VALUES (?)", [identity])?;
        tx.execute(
            "UPDATE outbox SET status='uncertain' WHERE status IN ('sending','resolving')",
            [],
        )?;
        tx.execute(
            "UPDATE outbox SET status='failed' WHERE status='queued'",
            [],
        )?;
        tx.execute("DELETE FROM receipts WHERE at < ?", [cutoff(now_ms)])?;
        tx.execute("DELETE FROM directory WHERE updated < ?", [cutoff(now_ms)])?;
        tx.execute(
            "DELETE FROM messages WHERE timestamp_ms < ?",
            [cutoff(now_ms)],
        )?;
        tx.commit()?;
        Ok(Arc::new(Self { db: Mutex::new(db) }))
    }
    pub fn draft_destinations(&self) -> Result<Vec<String>> {
        let db = self.conn()?;
        let mut s =
            db.prepare("SELECT destination FROM drafts WHERE length(body)>0 ORDER BY rowid DESC")?;
        let ids = s
            .query_map([], |r| r.get(0))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(ids)
    }
    pub fn save_directory(&self, snapshot: Vec<u8>, now_ms: i64) -> Result<()> {
        if snapshot.len() > 8 * 1024 * 1024 {
            return Err(ChatStoreError::Database);
        }
        self.conn()?.execute(
            "INSERT OR REPLACE INTO directory VALUES (1,?,?)",
            params![snapshot, now_ms],
        )?;
        Ok(())
    }
    pub fn directory(&self, now_ms: i64) -> Result<Option<Vec<u8>>> {
        Ok(self
            .conn()?
            .query_row(
                "SELECT snapshot FROM directory WHERE updated>=?",
                [cutoff(now_ms)],
                |r| r.get(0),
            )
            .optional()?)
    }
    pub fn draft(&self, destination: String) -> Result<String> {
        Ok(self
            .conn()?
            .query_row(
                "SELECT body FROM drafts WHERE destination=?",
                [destination],
                |r| r.get(0),
            )
            .optional()?
            .unwrap_or_default())
    }
    pub fn save_draft(&self, destination: String, body: String) -> Result<()> {
        if destination.is_empty() {
            return Err(ChatStoreError::Destination);
        }
        self.conn()?.execute(
            "INSERT OR REPLACE INTO drafts VALUES (?,?)",
            params![destination, body],
        )?;
        Ok(())
    }
    pub fn cache(
        &self,
        destination: String,
        messages: Vec<ChatMessage>,
        deleted: Vec<String>,
        now_ms: i64,
    ) -> Result<()> {
        let mut db = self.conn()?;
        let tx = db.transaction()?;
        let cutoff = cutoff(now_ms);
        tx.execute("DELETE FROM messages WHERE timestamp_ms < ?", [cutoff])?;
        for m in messages.into_iter().filter(|m| m.timestamp_ms >= cutoff) {
            tx.execute(
                "INSERT OR REPLACE INTO messages VALUES (?,?,?,?,?)",
                params![destination, m.remote_id, m.sender, m.body, m.timestamp_ms],
            )?;
        }
        for id in deleted {
            tx.execute(
                "DELETE FROM messages WHERE destination=? AND remote_id=?",
                params![destination, id],
            )?;
        }
        tx.commit()?;
        Ok(())
    }
    pub fn history(&self, destination: String, now_ms: i64) -> Result<Vec<ChatMessage>> {
        let db = self.conn()?;
        let mut query = db.prepare("SELECT remote_id,sender,body,timestamp_ms FROM messages WHERE destination=? AND timestamp_ms>=? ORDER BY timestamp_ms DESC,remote_id DESC LIMIT 500")?;
        let mut rows = query
            .query_map(params![destination, cutoff(now_ms)], |r| {
                Ok(ChatMessage {
                    remote_id: r.get(0)?,
                    sender: r.get(1)?,
                    body: r.get(2)?,
                    timestamp_ms: r.get(3)?,
                })
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        rows.reverse();
        Ok(rows)
    }
    pub fn enqueue(
        &self,
        draft_id: String,
        destination: Option<String>,
        body: String,
    ) -> Result<String> {
        if body.trim().is_empty() || draft_id.is_empty() {
            return Err(ChatStoreError::Destination);
        }
        let id = Uuid::new_v4().to_string();
        let mut db = self.conn()?;
        let tx = db.transaction()?;
        if tx.query_row("SELECT EXISTS(SELECT 1 FROM outbox WHERE draft_id=? AND body=? AND status IN ('queued','resolving','sending','uncertain'))", params![draft_id,body], |r| r.get::<_,bool>(0))? {
            return Err(ChatStoreError::Destination);
        }
        tx.execute(
            "DELETE FROM outbox WHERE draft_id=? AND status='failed'",
            [&draft_id],
        )?;
        tx.execute(
            "INSERT INTO outbox VALUES (?,?,?,?,'queued')",
            params![id, draft_id, destination, body],
        )?;
        tx.commit()?;
        Ok(id)
    }
    pub fn begin_group(&self, id: String) -> Result<()> {
        if self.conn()?.execute("UPDATE outbox SET status='resolving' WHERE id=? AND status='queued' AND destination IS NULL",[id])? != 1 { return Err(ChatStoreError::Destination); }
        Ok(())
    }
    pub fn begin_send(&self, id: String, destination: String) -> Result<()> {
        let count = self.conn()?.execute("UPDATE outbox SET destination=?2,status='sending' WHERE id=?1 AND status IN ('queued','resolving') AND (destination IS NULL OR destination=?2)",params![id,destination])?;
        if count != 1 {
            return Err(ChatStoreError::Destination);
        }
        Ok(())
    }
    pub fn send_failed(&self, id: String, uncertain: bool) -> Result<()> {
        self.conn()?.execute(
            "UPDATE outbox SET status=? WHERE id=? AND status IN ('sending','queued','resolving')",
            params![if uncertain { "uncertain" } else { "failed" }, id],
        )?;
        Ok(())
    }
    pub fn acknowledge(
        &self,
        id: String,
        destination: String,
        message: ChatMessage,
        cache_body: bool,
    ) -> Result<()> {
        let mut db = self.conn()?;
        let tx = db.transaction()?;
        let draft: Option<(String,String)> = tx.query_row("SELECT draft_id,body FROM outbox WHERE id=? AND destination=? AND status IN ('sending','uncertain')",
            params![id,destination],|r|Ok((r.get(0)?,r.get(1)?))).optional()?;
        let Some((draft, body)) = draft else {
            let recorded: bool = tx.query_row(
                "SELECT EXISTS(SELECT 1 FROM receipts WHERE id=? AND destination=? AND remote_id=?)",
                params![id,destination, message.remote_id],
                |r| r.get(0),
            )?;
            return if recorded {
                Ok(())
            } else {
                Err(ChatStoreError::Destination)
            };
        };
        tx.execute(
            "INSERT INTO receipts VALUES(?,?,?,?)",
            params![id, destination, message.remote_id, message.timestamp_ms],
        )?;
        if cache_body {
            tx.execute(
                "INSERT OR REPLACE INTO messages VALUES (?,?,?,?,?)",
                params![
                    destination,
                    message.remote_id,
                    message.sender,
                    message.body,
                    message.timestamp_ms
                ],
            )?;
        }
        tx.execute(
            "DELETE FROM drafts WHERE destination=? AND body=?",
            params![draft, body],
        )?;
        tx.execute("DELETE FROM outbox WHERE id=?", [id])?;
        tx.commit()?;
        Ok(())
    }
    pub fn pending(&self, draft_id: String) -> Result<Vec<PendingSend>> {
        let db = self.conn()?;
        let mut query = db.prepare("SELECT id,draft_id,destination,body,status FROM outbox WHERE draft_id=?1 OR destination=?1 ORDER BY rowid")?;
        let items = query
            .query_map([draft_id], |r| {
                Ok(PendingSend {
                    id: r.get(0)?,
                    draft_id: r.get(1)?,
                    destination: r.get(2)?,
                    body: r.get(3)?,
                    status: r.get(4)?,
                })
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(items)
    }
    pub fn dismiss_pending(&self, id: String, draft_id: String) -> Result<()> {
        if self.conn()?.execute("DELETE FROM outbox WHERE id=?1 AND (draft_id=?2 OR destination=?2) AND status IN ('failed','uncertain')", params![id,draft_id])? != 1 {
            return Err(ChatStoreError::Destination);
        }
        Ok(())
    }
}
fn cutoff(now_ms: i64) -> i64 {
    now_ms.saturating_sub(30 * 24 * 60 * 60 * 1000)
}
