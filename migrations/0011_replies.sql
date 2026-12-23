-- What Tern's reply writer did with each email it looked at, and what became of it: how it learns
-- whose mail the person answers. A row with no draft is an email it left alone.
CREATE TABLE replies (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  created_at INTEGER NOT NULL,
  thread_id TEXT NOT NULL,
  -- The email it answers, who wrote it, and where answers to it go if that's another address.
  message_id TEXT NOT NULL,
  from_email TEXT NOT NULL,
  reply_to TEXT NOT NULL DEFAULT '',
  -- The date of the thread's newest message at the time. A later one is looked at again.
  seen_at INTEGER NOT NULL,
  -- 1 when the person asked for the reply, 0 when Tern looked at the email by itself.
  asked INTEGER NOT NULL DEFAULT 0,
  -- The reply as the AI wrote it, and the draft it became if Tern wrote it by itself.
  body TEXT NOT NULL DEFAULT '',
  draft_id INTEGER,
  -- 'answered' or 'unanswered', once that is clear.
  outcome TEXT
);
-- Two runs at once can't both draft for the same email.
CREATE UNIQUE INDEX replies_once ON replies (message_id) WHERE asked = 0;
CREATE INDEX replies_thread ON replies (thread_id, seen_at);
CREATE INDEX replies_sender ON replies (from_email, created_at DESC);
-- Finds the person's own mail, to learn how they write.
CREATE INDEX messages_from ON messages (from_email, date DESC);
