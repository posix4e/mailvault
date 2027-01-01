-- What an assistant with `ask` asks to read, and what became of it (CLI-19 to CLI-26). docs/VAULT.md, "Asking".

-- One request: a query, or a batch with its description. Its words are sealed to the epoch's key, so only the owner's
-- devices read them; the vault knows who asked, when, how many queries it says it has and whether it says why. Whether
-- it has run out is worked out from the times, never written.
CREATE TABLE asks (
  id          TEXT    PRIMARY KEY,        -- made by the assistant, so that asking twice is asking once
  who         TEXT    NOT NULL,           -- the assistant
  at          INTEGER NOT NULL,
  epoch       INTEGER NOT NULL,
  sealed      BLOB    NOT NULL,
  queries     INTEGER NOT NULL CHECK (queries BETWEEN 1 AND 20),
  described   INTEGER NOT NULL CHECK (described IN (0, 1)),
  state       TEXT    NOT NULL DEFAULT 'pending' CHECK (state IN ('pending', 'claimed', 'answered', 'denied')),
  by          TEXT,                       -- the device that allowed or denied it
  decided_at  INTEGER,
  verdict     TEXT    CHECK (verdict IN ('fits', 'differs', 'unsure', 'none')),  -- what a model made of it there
  answered_at INTEGER,
  size        INTEGER,                    -- the answer's, while it is kept at a/<id>
  shown_at    INTEGER,                    -- when a device in use first took it up
  pushed      INTEGER NOT NULL DEFAULT 0 CHECK (pushed IN (0, 1)),
  CHECK (queries = 1 OR described = 1)
) WITHOUT ROWID;
CREATE INDEX asks_who ON asks (who, at);
CREATE INDEX asks_open ON asks (at) WHERE state = 'pending';
CREATE INDEX asks_kept ON asks (answered_at) WHERE size IS NOT NULL;
CREATE INDEX asks_old ON asks (at);

-- The devices in use: each says so itself, every few seconds while its app is unlocked and in front (CLI-23).
CREATE TABLE fronts (
  holder TEXT    PRIMARY KEY,
  at     INTEGER NOT NULL
) WITHOUT ROWID;
