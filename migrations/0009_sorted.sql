-- Junk, senders the owner has ruled on, and addresses set aside. docs/VAULT.md, "Junk, blocks and boxes".

-- "Not junk": never labelled again (JUNK-10).
ALTER TABLE messages ADD COLUMN cleared INTEGER NOT NULL DEFAULT 0;
ALTER TABLE op_items ADD COLUMN b_junk TEXT;
ALTER TABLE op_items ADD COLUMN a_junk TEXT;
ALTER TABLE op_items ADD COLUMN b_cleared INTEGER;
ALTER TABLE op_items ADD COLUMN a_cleared INTEGER;

-- What the owner said of a sender: 'block', its mail goes to Junk; 'known', it is in the contacts. The sender is a
-- scrambled mark, for the vault to know its mail by, and sealed, for the owner to read.
CREATE TABLE rulings (
  mark    TEXT    PRIMARY KEY,
  what    TEXT    NOT NULL CHECK (what IN ('block', 'known')),
  whole   INTEGER NOT NULL,            -- a whole domain, with what is under it
  epoch   INTEGER NOT NULL,
  sealed  BLOB    NOT NULL,
  made_at INTEGER NOT NULL
) WITHOUT ROWID;

-- The mail each block has caught.
CREATE TABLE caught (
  mark TEXT    NOT NULL,
  at   INTEGER NOT NULL,
  msg  TEXT    NOT NULL,
  PRIMARY KEY (mark, at, msg)
) WITHOUT ROWID;
CREATE INDEX caught_msg ON caught (msg);

-- Addresses set aside. `place`: how far its mail has been moved, newest first; null when all is. 'going': being released.
CREATE TABLE boxes (
  address TEXT    PRIMARY KEY,
  state   TEXT    NOT NULL CHECK (state IN ('on', 'going')),
  made_at INTEGER NOT NULL,
  place   TEXT
) WITHOUT ROWID;

-- in_box now says of every message which addresses it reached, so that an address can be set aside, or looked through,
-- without going through all mail.
INSERT OR IGNORE INTO in_box (address, at, msg)
  SELECT j.value, m.arrived_at, m.id FROM messages m, json_each(m.addresses) j WHERE m.state IN ('live', 'expired');
