-- What came, each day, by each way: for health (HLT-02, HLT-04). Numbers and times, and nothing of any message.
CREATE TABLE came (
  day  INTEGER NOT NULL,       -- days since 1970, UTC
  how  TEXT    NOT NULL,       -- 'direct', 'gmail', 'import'; 'again': a copy of what was here; 'failed': not taken
  n    INTEGER NOT NULL,
  last INTEGER NOT NULL,
  PRIMARY KEY (day, how)
) WITHOUT ROWID;

-- Problems the owner was told of, and when last: once, and then each day until it is put right (NTF-05).
CREATE TABLE told (
  what TEXT    PRIMARY KEY,
  at   INTEGER NOT NULL
) WITHOUT ROWID;

CREATE INDEX gmail_queue_failed ON gmail_queue (first_at) WHERE tries > 0;
CREATE INDEX sends_unknown ON sends (at) WHERE state = 'unknown';
