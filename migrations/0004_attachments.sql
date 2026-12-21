-- What each email carries, as JSON. NULL means the email was stored before Tern kept this;
-- it's filled in from Gmail the next time the thread is opened.
ALTER TABLE messages ADD COLUMN attachments TEXT;

-- The email a draft forwards, if it is a forward. Its text is added when the draft is sent.
ALTER TABLE drafts ADD COLUMN forward_message_id TEXT;

-- Files waiting on a draft. They're kept in pieces, because a D1 row holds at most 2 MB,
-- and deleted once the draft is sent or discarded.
CREATE TABLE draft_attachments (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  draft_id INTEGER NOT NULL REFERENCES drafts (id) ON DELETE CASCADE,
  filename TEXT NOT NULL,
  mime_type TEXT NOT NULL,
  size INTEGER NOT NULL,
  -- Set on an image shown inside a forwarded email's body.
  content_id TEXT
);
CREATE INDEX draft_attachments_draft ON draft_attachments (draft_id);

-- Each piece is base64, already wrapped into lines the way email needs it.
CREATE TABLE draft_attachment_chunks (
  attachment_id INTEGER NOT NULL REFERENCES draft_attachments (id) ON DELETE CASCADE,
  seq INTEGER NOT NULL,
  bytes INTEGER NOT NULL,
  data TEXT NOT NULL,
  PRIMARY KEY (attachment_id, seq)
);
