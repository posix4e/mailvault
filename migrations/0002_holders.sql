-- Who can open the vault, and what checks each of them. docs/VAULT.md, "Keys".

-- A holder is a device, an assistant, the passphrase or the recovery kit. Each has a key pair whose private half only
-- it has (the passphrase's and the kit's are worked out from them), and something that checks it: the hash of a
-- credential, or of a proof made from the passphrase.
CREATE TABLE holders (
  id         TEXT    PRIMARY KEY,
  kind       TEXT    NOT NULL CHECK (kind IN ('device', 'assistant', 'passphrase', 'kit')),
  name       TEXT    NOT NULL,
  public_key BLOB    NOT NULL,
  check_hash TEXT    NOT NULL UNIQUE,
  salt       TEXT,                -- the passphrase's only: how it is worked into a key, the same on every device
  rounds     INTEGER,
  abilities  TEXT    NOT NULL DEFAULT '',  -- an assistant's: some of "read draft act"
  made_by    TEXT,                -- an assistant's: the device it was set up on
  made_at    INTEGER NOT NULL,
  seen_at    INTEGER,
  revoked_at INTEGER,
  CHECK (kind <> 'passphrase' OR (salt IS NOT NULL AND rounds >= 1))
);
CREATE UNIQUE INDEX holders_one_of_each ON holders (kind) WHERE kind IN ('passphrase', 'kit') AND revoked_at IS NULL;

-- The private half of each epoch's key, locked to each holder by the device that made it. The vault cannot open one.
CREATE TABLE epoch_keys (
  epoch  INTEGER NOT NULL REFERENCES epochs (epoch),
  holder TEXT    NOT NULL REFERENCES holders (id),
  sealed BLOB    NOT NULL,
  PRIMARY KEY (epoch, holder)
) WITHOUT ROWID;

-- Wrong passphrases and kits, from everywhere together.
CREATE TABLE tries (
  one     INTEGER PRIMARY KEY CHECK (one = 1),
  wrong   INTEGER NOT NULL,
  next_at INTEGER NOT NULL
);
INSERT INTO tries (one, wrong, next_at) VALUES (1, 0, 0);

-- `mvault` run by the owner: it keeps nothing on the Mac, so each run gives the passphrase or the kit and has the
-- owner's abilities for ten minutes (CLI-13).
CREATE TABLE sessions (
  check_hash TEXT    PRIMARY KEY,
  holder     TEXT    NOT NULL,   -- the passphrase or the kit that was given
  until      INTEGER NOT NULL
) WITHOUT ROWID;
