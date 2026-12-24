-- What each email said about a flight, stay or ride, read by Tern's own rules (src/worker/trip-reader.ts).
-- The bookings are put together from these each time they're shown.
CREATE TABLE trip_notices (
  message_id TEXT PRIMARY KEY REFERENCES messages (id) ON DELETE CASCADE,
  account_id INTEGER NOT NULL,
  thread_id TEXT NOT NULL,
  date INTEGER NOT NULL,
  -- A TripNotice, as JSON.
  notice TEXT NOT NULL
);
CREATE INDEX trip_notices_date ON trip_notices (account_id, date);
