-- What the person taught the sorter by changing an email's category: one row for each thread they
-- changed. It keeps its own copy of who wrote and the subject, so it holds after the mail is gone.
CREATE TABLE lessons (
  thread_id TEXT PRIMARY KEY,
  created_at INTEGER NOT NULL,
  category TEXT NOT NULL,
  from_name TEXT NOT NULL,
  from_email TEXT NOT NULL,
  subject TEXT NOT NULL,
  -- The Gmail tab the mail was in, such as "promotions"; NULL for none.
  gmail_tab TEXT
);
