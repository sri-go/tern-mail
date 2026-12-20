-- When Tern's sorter last looked at a thread. NULL means it hasn't yet.
ALTER TABLE threads ADD COLUMN sorted_at INTEGER;
