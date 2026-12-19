-- The vault's tables. Everything here that is not a BLOB named `envelope` is one of the clear facts of docs/SPEC.md.
-- docs/VAULT.md says why each table is the way it is.

-- A key that mail is sealed to, from `started_at` on. The private half is never here, only locked copies of it (0002).
CREATE TABLE epochs (
  epoch      INTEGER PRIMARY KEY,
  public_key BLOB    NOT NULL,
  started_at INTEGER NOT NULL
);

-- One row for each message there has ever been. `id` is the message's mark: made from its content with a secret that
-- is not in the stored data, so the same message always has the same one. When a message is erased its row keeps
-- the id, and nothing else, so that it is known when it comes again.
CREATE TABLE messages (
  id           TEXT    PRIMARY KEY,
  state        TEXT    NOT NULL CHECK (state IN ('live', 'expired', 'erasing', 'gone')),
  folder       TEXT    CHECK (folder IN ('in', 'sent')),
  arrived_at   INTEGER,
  size         INTEGER,
  addresses    TEXT,             -- a JSON array: which of the owner's addresses it reached
  epoch        INTEGER,
  envelope     BLOB,             -- sealed
  usual_expiry INTEGER,          -- when it expires if nobody keeps it
  expires_at   INTEGER,          -- null: never
  left_at      INTEGER,          -- when it expired
  done_at      INTEGER,
  snooze_until INTEGER,
  toread_at    INTEGER,
  junk         TEXT,
  kept         INTEGER NOT NULL DEFAULT 0,
  kept_by      TEXT,
  CHECK (state = 'gone' OR (folder IS NOT NULL AND arrived_at IS NOT NULL AND envelope IS NOT NULL)),
  CHECK (state <> 'gone' OR (envelope IS NULL AND addresses IS NULL AND size IS NULL AND arrived_at IS NULL))
);
-- One index for each list, in the list's own order, with the id last so that a page can go on between two messages of
-- the same instant. src/sync/lists.ts has the lists; each condition here is the one there, word for word.
CREATE INDEX messages_newest ON messages (arrived_at, id) WHERE state = 'live';
CREATE INDEX messages_inbox ON messages (arrived_at, id)
  WHERE state = 'live' AND folder = 'in' AND done_at IS NULL AND junk IS NULL;
CREATE INDEX messages_toread ON messages (arrived_at, id) WHERE state = 'live' AND toread_at IS NOT NULL;
CREATE INDEX messages_done ON messages (arrived_at, id) WHERE state = 'live' AND done_at IS NOT NULL;
CREATE INDEX messages_sent ON messages (arrived_at, id) WHERE state = 'live' AND folder = 'sent';
CREATE INDEX messages_junk ON messages (arrived_at, id) WHERE state = 'live' AND junk IS NOT NULL;
CREATE INDEX messages_snoozed ON messages (snooze_until, id) WHERE state = 'live' AND snooze_until IS NOT NULL;
CREATE INDEX messages_due ON messages (expires_at, id) WHERE state = 'live' AND expires_at IS NOT NULL;
CREATE INDEX messages_left ON messages (left_at, id) WHERE state = 'expired';
CREATE INDEX messages_erasing ON messages (id) WHERE state = 'erasing';

-- How many messages each large list has, kept right by every change as it is made: counting them when asked would read
-- them all. The small lists (snoozed, expiring, recently expired) are counted from their index.
CREATE TABLE tallies (
  one    INTEGER PRIMARY KEY CHECK (one = 1),
  every  INTEGER NOT NULL,
  inbox  INTEGER NOT NULL,   -- with what is snoozed, which the clock takes out and puts back
  toread INTEGER NOT NULL,
  done   INTEGER NOT NULL,
  sent   INTEGER NOT NULL,
  junk   INTEGER NOT NULL
);
INSERT INTO tallies VALUES (1, 0, 0, 0, 0, 0, 0);

CREATE TRIGGER messages_added AFTER INSERT ON messages WHEN NEW.state = 'live'
BEGIN
  UPDATE tallies SET
    every  = every  + 1,
    inbox  = inbox  + (NEW.folder = 'in' AND NEW.done_at IS NULL AND NEW.junk IS NULL),
    toread = toread + (NEW.toread_at IS NOT NULL),
    done   = done   + (NEW.done_at IS NOT NULL),
    sent   = sent   + (NEW.folder = 'sent'),
    junk   = junk   + (NEW.junk IS NOT NULL)
  WHERE one = 1;
END;

CREATE TRIGGER messages_changed AFTER UPDATE OF state, folder, done_at, toread_at, junk ON messages
BEGIN
  UPDATE tallies SET
    every  = every  + (NEW.state = 'live') - (OLD.state = 'live'),
    inbox  = inbox  + (NEW.state = 'live' AND coalesce(NEW.folder, '') = 'in' AND NEW.done_at IS NULL AND NEW.junk IS NULL)
                    - (OLD.state = 'live' AND coalesce(OLD.folder, '') = 'in' AND OLD.done_at IS NULL AND OLD.junk IS NULL),
    toread = toread + (NEW.state = 'live' AND NEW.toread_at IS NOT NULL) - (OLD.state = 'live' AND OLD.toread_at IS NOT NULL),
    done   = done   + (NEW.state = 'live' AND NEW.done_at IS NOT NULL) - (OLD.state = 'live' AND OLD.done_at IS NOT NULL),
    sent   = sent   + (NEW.state = 'live' AND coalesce(NEW.folder, '') = 'sent') - (OLD.state = 'live' AND coalesce(OLD.folder, '') = 'sent'),
    junk   = junk   + (NEW.state = 'live' AND NEW.junk IS NOT NULL) - (OLD.state = 'live' AND OLD.junk IS NOT NULL)
  WHERE one = 1;
END;

-- The scrambled Message-ID of each message: several may claim the same one, and then all are kept.
CREATE TABLE claims (
  mark TEXT NOT NULL,
  msg  TEXT NOT NULL,
  PRIMARY KEY (mark, msg)
) WITHOUT ROWID;

-- The numbered log. An item is in it once: a change takes its row out and puts it back at the head, in the same batch
-- as the change itself. AUTOINCREMENT, so that a number is never used again.
CREATE TABLE changes (
  seq  INTEGER PRIMARY KEY AUTOINCREMENT,
  kind TEXT    NOT NULL,
  id   TEXT    NOT NULL,
  UNIQUE (kind, id)
);

-- What was asked, once for each operation id, and what it did to each message.
CREATE TABLE ops (
  id      TEXT    PRIMARY KEY,
  who     TEXT    NOT NULL,
  act     TEXT    NOT NULL,
  request TEXT    NOT NULL,      -- SHA-256 of the request, to tell a repeat from another use of the same id
  at      INTEGER NOT NULL
);
CREATE INDEX ops_at ON ops (at);

CREATE TABLE op_items (
  op        TEXT NOT NULL,
  msg       TEXT NOT NULL,
  b_state TEXT, b_done INTEGER, b_snooze INTEGER, b_toread INTEGER, b_kept INTEGER, b_kept_by TEXT, b_expires INTEGER,
  a_state TEXT, a_done INTEGER, a_snooze INTEGER, a_toread INTEGER, a_kept INTEGER, a_kept_by TEXT, a_expires INTEGER,
  PRIMARY KEY (op, msg)
) WITHOUT ROWID;

CREATE TABLE prefs (
  name  TEXT PRIMARY KEY,
  value TEXT NOT NULL
) WITHOUT ROWID;

-- The last run of each background job: times, counts and error codes only.
CREATE TABLE jobs (
  name     TEXT PRIMARY KEY,
  tried_at INTEGER NOT NULL,
  ok_at    INTEGER,
  did      INTEGER NOT NULL DEFAULT 0,
  error    TEXT,
  failures INTEGER NOT NULL DEFAULT 0
) WITHOUT ROWID;

-- Never has a row. Inserting a null here is how a batch refuses itself when what it left would be wrong.
CREATE TABLE refuse (because INTEGER NOT NULL);
