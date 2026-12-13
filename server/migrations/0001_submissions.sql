-- The one table. No IP address, no user agent, no time of day: the day it arrived,
-- the JSON as validated, and whether the daily Action has pulled it yet.
CREATE TABLE submissions (
  submission_id TEXT PRIMARY KEY CHECK (length(submission_id) = 32),
  received_day  TEXT NOT NULL,                 -- UTC date, YYYY-MM-DD
  status        TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'exported')),
  body          TEXT,                          -- share JSON; set to NULL once exported
  exported_day  TEXT
);
CREATE INDEX submissions_by_day ON submissions (received_day);
CREATE INDEX submissions_by_status ON submissions (status, received_day);
