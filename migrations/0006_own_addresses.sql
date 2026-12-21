-- Network addresses the signed-in apps used lately. A read-status pixel loaded from one of
-- them is you viewing your own sent mail, so it isn't counted. Recipients' addresses are never stored.
CREATE TABLE own_addresses (
  address TEXT PRIMARY KEY,
  seen_at INTEGER NOT NULL
);
