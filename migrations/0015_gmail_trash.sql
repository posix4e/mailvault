-- "Move to Gmail's Trash what I expire" (GML-16): a third kind of change MailVault makes in Gmail, `trash`, beside
-- `archive` and `spam`. SQLite cannot change a CHECK, so the two small tables are made again with their rows, under the
-- same names and with the same indexes. A build from before this one never writes `trash`, and nothing writes it
-- until the owner turns the switch on (the pref `gmail_trash`, which no earlier build knows of). docs/VAULT.md, "Gmail".

CREATE TABLE gmail_queue_next (
  msg     TEXT    NOT NULL,
  what    TEXT    NOT NULL CHECK (what IN ('archive', 'spam', 'trash')),
  want    INTEGER NOT NULL CHECK (want IN (0, 1)),
  ver     INTEGER NOT NULL DEFAULT 1,
  tries   INTEGER NOT NULL DEFAULT 0,
  first_at INTEGER NOT NULL,
  next_at INTEGER NOT NULL,
  PRIMARY KEY (msg, what)
) WITHOUT ROWID;
INSERT INTO gmail_queue_next (msg, what, want, ver, tries, first_at, next_at)
  SELECT msg, what, want, ver, tries, first_at, next_at FROM gmail_queue;
DROP TABLE gmail_queue;
ALTER TABLE gmail_queue_next RENAME TO gmail_queue;
CREATE INDEX gmail_queue_due ON gmail_queue (next_at);
CREATE INDEX gmail_queue_failed ON gmail_queue (first_at) WHERE tries > 0;

-- `inbox`, for `trash`: whether the message was in Gmail's inbox, so that coming out of the Trash puts it back there.
CREATE TABLE gmail_did_next (
  msg     TEXT    NOT NULL,
  what    TEXT    NOT NULL CHECK (what IN ('archive', 'spam', 'trash')),
  account TEXT    NOT NULL,
  gid     TEXT    NOT NULL,
  state   TEXT    NOT NULL CHECK (state IN ('sending', 'done')),
  inbox   INTEGER NOT NULL,
  at      INTEGER NOT NULL,
  PRIMARY KEY (msg, what)
) WITHOUT ROWID;
INSERT INTO gmail_did_next (msg, what, account, gid, state, inbox, at)
  SELECT msg, what, account, gid, state, inbox, at FROM gmail_did;
DROP TABLE gmail_did;
ALTER TABLE gmail_did_next RENAME TO gmail_did;
