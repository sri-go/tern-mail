-- Cleaning up after senders whose mail is never opened (src/worker/cleanup.ts).
-- How an email says to leave its list, as JSON; empty when it's from no list, and null for mail stored before this.
ALTER TABLE messages ADD COLUMN unsubscribe TEXT;
-- The newest email in the thread when cleanup archived it. Moved back to the inbox, it's left alone until another comes.
ALTER TABLE threads ADD COLUMN cleaned_at INTEGER;
CREATE TABLE senders (
  account_id INTEGER NOT NULL DEFAULT 1,
  email TEXT NOT NULL,
  name TEXT NOT NULL DEFAULT '',
  -- Whether they write to a list, which can be left.
  is_list INTEGER NOT NULL DEFAULT 0,
  -- Something says their mail matters, such as a star, a receipt or that the person has written to them.
  worth INTEGER NOT NULL DEFAULT 0,
  -- Threads from them in the last six months, and how many of those were never opened.
  received INTEGER NOT NULL DEFAULT 0,
  unopened INTEGER NOT NULL DEFAULT 0,
  counted_at INTEGER NOT NULL,
  -- When Tern first looked at them. By itself it only archives what came after.
  found_at INTEGER NOT NULL,
  -- What the person decided; null until they do.
  decision TEXT CHECK (decision IN ('keep', 'archive', 'unsubscribed')),
  decided_at INTEGER,
  -- How many threads cleanup has archived, and when it last did.
  archived INTEGER NOT NULL DEFAULT 0,
  archived_at INTEGER,
  PRIMARY KEY (account_id, email)
);
