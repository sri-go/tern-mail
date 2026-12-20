-- One row per sent message that carries a read-status pixel. The token is the pixel's
-- unguessable address; opens are counted when a recipient's mail app loads it.
CREATE TABLE opens (
  token TEXT PRIMARY KEY,
  message_id TEXT,
  sent_at INTEGER NOT NULL,
  open_count INTEGER NOT NULL DEFAULT 0,
  first_opened_at INTEGER,
  last_opened_at INTEGER
);
CREATE INDEX opens_message ON opens (message_id);
