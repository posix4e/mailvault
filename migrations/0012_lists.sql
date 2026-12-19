-- Lists the owner gets mail from, and lists they left (UNS-05, UNS-07). docs/VAULT.md, "Lists".

-- Each sender whose mail carries list headers, by the scrambled mark of its address: how much came, how many in a row were
-- never opened, and its newest message, which a device opens to find the way off the list. The sender is sealed.
CREATE TABLE lists (
  mark        TEXT    PRIMARY KEY,
  came        INTEGER NOT NULL DEFAULT 0,
  unopened    INTEGER NOT NULL DEFAULT 0,
  last        INTEGER NOT NULL,
  last_msg    TEXT    NOT NULL,
  muted_until INTEGER,
  epoch       INTEGER NOT NULL,
  sealed      BLOB    NOT NULL
) WITHOUT ROWID;

-- Which list a message came from, so that opening it counts for that list.
CREATE TABLE list_of (
  msg  TEXT PRIMARY KEY,
  mark TEXT NOT NULL
) WITHOUT ROWID;

-- Lists the owner left: when, how, and whether the list took it. What it sends three days after is in Junk.
CREATE TABLE left_lists (
  mark   TEXT    PRIMARY KEY,
  at     INTEGER NOT NULL,
  how    TEXT    NOT NULL CHECK (how IN ('oneclick', 'page', 'mail')),
  result TEXT    CHECK (result IS NULL OR result IN ('accepted', 'refused', 'silent'))
) WITHOUT ROWID;
