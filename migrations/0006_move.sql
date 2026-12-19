-- The move from v1, and the pieces that search looks through. docs/VAULT.md, "The move" and "Search".

-- What became of each of v1's messages: every one is here in the end (MIG-01). `msg` null: not taken, and `why`.
CREATE TABLE moved (
  old   TEXT    PRIMARY KEY,   -- its id in v1
  msg   TEXT,
  why   TEXT,                  -- 'headers-only' (taken so), or why it was not taken
  seen  INTEGER NOT NULL,      -- when v1 last changed it, as of the last look
  marks TEXT,                  -- as they were brought here: an answer to "has the owner changed them since?"
  piece TEXT                   -- the piece its search words are in; null: they are in none yet
) WITHOUT ROWID;

-- Many messages' search cards in one sealed object, at i/<id>.
CREATE TABLE pieces (
  id    TEXT    PRIMARY KEY,
  low   INTEGER NOT NULL,      -- the oldest and the newest arrival in it
  high  INTEGER NOT NULL,
  count INTEGER NOT NULL,
  bytes INTEGER NOT NULL,
  epoch INTEGER NOT NULL,
  made  INTEGER NOT NULL
) WITHOUT ROWID;
