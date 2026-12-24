-- What each shipping email said about a package, read by Tern's own rules (src/worker/packages.ts).
-- The list of packages is put together from these each time it's shown.
CREATE TABLE package_notices (
  message_id TEXT NOT NULL REFERENCES messages (id) ON DELETE CASCADE,
  -- One email can tell of several packages.
  seq INTEGER NOT NULL,
  thread_id TEXT NOT NULL,
  date INTEGER NOT NULL,
  status TEXT NOT NULL,
  store TEXT NOT NULL,
  carrier TEXT,
  tracking TEXT,
  order_number TEXT,
  -- A day as the email put it: YYYY-MM-DD, +1 for tomorrow, or a weekday from 0 for Sunday.
  due TEXT,
  hours TEXT,
  -- Set, though it can be empty, when the building's front desk wrote: where the package is.
  place TEXT,
  PRIMARY KEY (message_id, seq)
);
CREATE INDEX package_notices_date ON package_notices (date);
