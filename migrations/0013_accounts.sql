-- More than one Gmail account. Everything that was here belongs to account 1, the one that signs in to Tern.
CREATE TABLE account_new (
  -- Never used again once an account is removed, so an app that still has the old one can't reach a new one with it.
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  email TEXT NOT NULL UNIQUE,
  refresh_token TEXT,
  access_token TEXT,
  access_expires_at INTEGER,
  history_id TEXT,
  last_sync_at INTEGER,
  last_sync_error TEXT
);
INSERT INTO account_new SELECT id, email, refresh_token, access_token, access_expires_at, history_id, last_sync_at, last_sync_error FROM account;
DROP TABLE account;
ALTER TABLE account_new RENAME TO account;

-- Every Gmail account has an "INBOX" and a "Label_1", so a label's id only means something within its account.
CREATE TABLE labels_new (
  account_id INTEGER NOT NULL DEFAULT 1,
  id TEXT NOT NULL,
  name TEXT NOT NULL,
  type TEXT NOT NULL DEFAULT 'user',
  PRIMARY KEY (account_id, id)
);
INSERT INTO labels_new (id, name, type) SELECT id, name, type FROM labels;
DROP TABLE labels;
ALTER TABLE labels_new RENAME TO labels;

-- Gmail's ids for threads and emails are 64 bits long, made of the time and a random part, and stay unique across accounts.
ALTER TABLE threads ADD COLUMN account_id INTEGER NOT NULL DEFAULT 1;
ALTER TABLE messages ADD COLUMN account_id INTEGER NOT NULL DEFAULT 1;
ALTER TABLE actions ADD COLUMN account_id INTEGER NOT NULL DEFAULT 1;
ALTER TABLE drafts ADD COLUMN account_id INTEGER NOT NULL DEFAULT 1;
ALTER TABLE lessons ADD COLUMN account_id INTEGER NOT NULL DEFAULT 1;
ALTER TABLE replies ADD COLUMN account_id INTEGER NOT NULL DEFAULT 1;
ALTER TABLE package_notices ADD COLUMN account_id INTEGER NOT NULL DEFAULT 1;

-- The same indexes as before, by account first, so one account's lists don't read through another's mail.
DROP INDEX threads_inbox;
CREATE INDEX threads_inbox ON threads (account_id, in_inbox, last_message_at DESC);
DROP INDEX threads_recent;
CREATE INDEX threads_recent ON threads (account_id, last_message_at DESC);
DROP INDEX threads_starred;
CREATE INDEX threads_starred ON threads (account_id, last_message_at DESC) WHERE starred = 1;
DROP INDEX threads_unsorted;
CREATE INDEX threads_unsorted ON threads (account_id, last_message_at DESC) WHERE sorted_at IS NULL;
DROP INDEX actions_recent;
CREATE INDEX actions_recent ON actions (account_id, created_at DESC);
DROP INDEX messages_from;
CREATE INDEX messages_from ON messages (account_id, from_email, date DESC);
DROP INDEX package_notices_date;
CREATE INDEX package_notices_date ON package_notices (account_id, date);
-- How much unread mail each account has, which every open app asks for every few seconds.
CREATE INDEX threads_unread ON threads (account_id) WHERE unread = 1 AND in_inbox = 1;
