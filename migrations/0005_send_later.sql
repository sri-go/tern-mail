-- Mail the person has sent that is still held: for the few seconds of Undo Send, or until the time
-- picked in Send Later. Such a draft stays 'pending' with send_at set until the Worker sends it.
ALTER TABLE drafts ADD COLUMN send_at INTEGER;
-- The Worker's public address when it was scheduled, for the read-status pixel: the cron job has no request to take it from.
ALTER TABLE drafts ADD COLUMN send_origin TEXT;
-- Why the last attempt to send didn't work. Cleared by the next edit or attempt.
ALTER TABLE drafts ADD COLUMN send_error TEXT;
CREATE INDEX drafts_send_at ON drafts (send_at) WHERE send_at IS NOT NULL;
