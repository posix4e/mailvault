-- Gmail: the accounts mail is fetched from, what is still to fetch, and what MailVault changed there. docs/VAULT.md,
-- "Gmail". Nothing here holds a word of mail; the credential is sealed under a Worker secret.

-- Each connected account. The address is the owner's own, as Google names it.
CREATE TABLE gmail_accounts (
  address      TEXT    PRIMARY KEY,
  client       TEXT    NOT NULL,            -- the OAuth client's id, which is not secret
  sealed       BLOB    NOT NULL,            -- the refresh token and the client's secret: AES-GCM under GMAIL_SECRET, bound to the address
  state        TEXT    NOT NULL CHECK (state IN ('on', 'reconnect')),
  cursor       TEXT    NOT NULL,            -- Gmail's history id: everything before it is fetched or in gmail_todo
  cursor_at    INTEGER NOT NULL,            -- when the history was last read to its end
  gap_from     INTEGER,                     -- a gap is being filled: mail since then is listed
  gap_page     TEXT,                        -- and the listing goes on from this page
  ok_at        INTEGER,
  error        TEXT,                        -- a code, never Google's words
  connected_at INTEGER NOT NULL
) WITHOUT ROWID;

-- Messages Gmail told of and not yet taken. A row with tries > 0 is a failure; past five days it waits for the owner.
CREATE TABLE gmail_todo (
  account  TEXT    NOT NULL,
  gid      TEXT    NOT NULL,
  tries    INTEGER NOT NULL DEFAULT 0,
  first_at INTEGER NOT NULL,
  next_at  INTEGER NOT NULL,
  code     TEXT,
  PRIMARY KEY (account, gid)
) WITHOUT ROWID;
CREATE INDEX gmail_todo_due ON gmail_todo (account, next_at);
CREATE INDEX gmail_todo_failed ON gmail_todo (first_at) WHERE tries > 0;

-- Gmail's copy of mail whose Message-ID belongs to mail that left the vault: it may be that message, so it is not
-- stored, and waits for the owner to take it in or not (LIFE-08).
CREATE TABLE gmail_doubts (
  account TEXT    NOT NULL,
  gid     TEXT    NOT NULL,
  at      INTEGER NOT NULL,                 -- when Gmail received it
  PRIMARY KEY (account, gid)
) WITHOUT ROWID;
CREATE INDEX gmail_doubts_at ON gmail_doubts (at);

-- A change to make in Gmail, written in the batch of the act that asks for it. `want` 1 makes it, 0 takes it back.
-- `ver` tells a row that was asked again while it was being done.
CREATE TABLE gmail_queue (
  msg     TEXT    NOT NULL,
  what    TEXT    NOT NULL CHECK (what IN ('archive', 'spam')),
  want    INTEGER NOT NULL CHECK (want IN (0, 1)),
  ver     INTEGER NOT NULL DEFAULT 1,
  tries   INTEGER NOT NULL DEFAULT 0,
  first_at INTEGER NOT NULL,
  next_at INTEGER NOT NULL,
  PRIMARY KEY (msg, what)
) WITHOUT ROWID;
CREATE INDEX gmail_queue_due ON gmail_queue (next_at);

-- What MailVault changed in Gmail, so that taking it back undoes that and nothing else. `sending` is written before
-- Google is asked: an answer that is lost still counts as done.
CREATE TABLE gmail_did (
  msg     TEXT    NOT NULL,
  what    TEXT    NOT NULL CHECK (what IN ('archive', 'spam')),
  account TEXT    NOT NULL,
  gid     TEXT    NOT NULL,
  state   TEXT    NOT NULL CHECK (state IN ('sending', 'done')),
  inbox   INTEGER NOT NULL,                 -- whether this took INBOX off
  at      INTEGER NOT NULL,
  PRIMARY KEY (msg, what)
) WITHOUT ROWID;

-- A reconnection begun from a device and not yet finished: the PKCE verifier waits here, sealed, for a few minutes.
CREATE TABLE gmail_starts (
  state    TEXT    PRIMARY KEY,             -- SHA-256 of the state given to Google
  address  TEXT    NOT NULL,
  redirect TEXT    NOT NULL,
  sealed   BLOB    NOT NULL,
  until    INTEGER NOT NULL
) WITHOUT ROWID;
