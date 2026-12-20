-- Tern's copy of one Gmail account, plus the agent's action log and review queue.

CREATE TABLE account (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  email TEXT NOT NULL,
  refresh_token TEXT,
  access_token TEXT,
  access_expires_at INTEGER,
  history_id TEXT,
  last_sync_at INTEGER,
  last_sync_error TEXT
);

CREATE TABLE threads (
  id TEXT PRIMARY KEY,
  subject TEXT NOT NULL DEFAULT '',
  snippet TEXT NOT NULL DEFAULT '',
  from_name TEXT NOT NULL DEFAULT '',
  from_email TEXT NOT NULL DEFAULT '',
  participants TEXT NOT NULL DEFAULT '[]',
  last_message_at INTEGER NOT NULL DEFAULT 0,
  message_count INTEGER NOT NULL DEFAULT 0,
  label_ids TEXT NOT NULL DEFAULT '[]',
  unread INTEGER NOT NULL DEFAULT 0,
  starred INTEGER NOT NULL DEFAULT 0,
  in_inbox INTEGER NOT NULL DEFAULT 0,
  snoozed_until INTEGER
);
CREATE INDEX threads_inbox ON threads (in_inbox, last_message_at DESC);
CREATE INDEX threads_snoozed ON threads (snoozed_until) WHERE snoozed_until IS NOT NULL;

CREATE TABLE messages (
  id TEXT PRIMARY KEY,
  thread_id TEXT NOT NULL REFERENCES threads (id) ON DELETE CASCADE,
  from_name TEXT NOT NULL DEFAULT '',
  from_email TEXT NOT NULL DEFAULT '',
  to_addrs TEXT NOT NULL DEFAULT '',
  cc_addrs TEXT NOT NULL DEFAULT '',
  reply_to TEXT NOT NULL DEFAULT '',
  subject TEXT NOT NULL DEFAULT '',
  date INTEGER NOT NULL DEFAULT 0,
  snippet TEXT NOT NULL DEFAULT '',
  body_text TEXT NOT NULL DEFAULT '',
  body_html TEXT NOT NULL DEFAULT '',
  message_id_header TEXT NOT NULL DEFAULT '',
  references_header TEXT NOT NULL DEFAULT '',
  label_ids TEXT NOT NULL DEFAULT '[]'
);
CREATE INDEX messages_thread ON messages (thread_id, date);

CREATE TABLE labels (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  type TEXT NOT NULL DEFAULT 'user'
);

-- Every change to the mailbox, by the agent or the person, with a reason and a way back.
CREATE TABLE actions (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  created_at INTEGER NOT NULL,
  actor TEXT NOT NULL CHECK (actor IN ('agent', 'human')),
  kind TEXT NOT NULL,
  thread_id TEXT,
  params TEXT NOT NULL DEFAULT '{}',
  reason TEXT NOT NULL DEFAULT '',
  undo TEXT,
  undone_at INTEGER
);
CREATE INDEX actions_recent ON actions (created_at DESC);

-- Drafts wait here until the person sends, edits or discards them. Agents cannot send.
CREATE TABLE drafts (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  created_by TEXT NOT NULL CHECK (created_by IN ('agent', 'human')),
  thread_id TEXT,
  in_reply_to_message_id TEXT,
  to_addrs TEXT NOT NULL DEFAULT '',
  cc_addrs TEXT NOT NULL DEFAULT '',
  subject TEXT NOT NULL DEFAULT '',
  body TEXT NOT NULL DEFAULT '',
  reason TEXT NOT NULL DEFAULT '',
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'sent', 'discarded')),
  sent_message_id TEXT
);
CREATE INDEX drafts_status ON drafts (status, created_at DESC);

CREATE TABLE sessions (
  token_hash TEXT PRIMARY KEY,
  email TEXT NOT NULL,
  expires_at INTEGER NOT NULL
);

CREATE TABLE settings (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL
);
