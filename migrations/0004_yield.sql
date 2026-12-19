-- What else a message yields when it is stored, besides its row and its object. docs/VAULT.md, "What a message yields".

-- What search looks through, until a device puts many of them together as one piece. Sealed.
CREATE TABLE cards (
  msg    TEXT    PRIMARY KEY,
  at     INTEGER NOT NULL,      -- when the message arrived: pieces are made by the month
  epoch  INTEGER NOT NULL,
  sealed BLOB    NOT NULL
) WITHOUT ROWID;
CREATE INDEX cards_at ON cards (at, msg);

-- Which messages are about the same event: its scrambled UID. A later version or a cancellation says the same one.
CREATE TABLE events (
  mark TEXT NOT NULL,
  msg  TEXT NOT NULL,
  PRIMARY KEY (mark, msg)
) WITHOUT ROWID;
CREATE INDEX events_msg ON events (msg);

-- The owner's own domains and addresses. Mail fetched from Gmail names the address it was for only in its headers, and
-- this says which of those names are the owner's.
CREATE TABLE owned (
  name TEXT PRIMARY KEY,
  kind TEXT NOT NULL CHECK (kind IN ('domain', 'address', 'gmail'))
) WITHOUT ROWID;

-- A message's id in each Gmail account it was seen in.
CREATE TABLE gmail_ids (
  account TEXT NOT NULL,
  gid     TEXT NOT NULL,
  msg     TEXT NOT NULL,
  PRIMARY KEY (account, gid)
) WITHOUT ROWID;
CREATE INDEX gmail_ids_msg ON gmail_ids (msg);
