-- Marks what Tern's own sorter did in the log, so Review can leave its labels out. The mark is
-- its own column, not the reason, because an agent writes its own reasons.
ALTER TABLE actions ADD COLUMN by_sorter INTEGER NOT NULL DEFAULT 0;
UPDATE actions SET by_sorter = 1 WHERE actor = 'agent' AND kind IN ('label', 'archive') AND reason LIKE 'Sorter: %';
