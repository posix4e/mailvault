-- Rules for future mail: a sender's or a domain's new mail goes straight to Done, or to Expiring for 30 days, instead
-- of the Inbox (RULE-01). docs/VAULT.md, "Rules". New tables and one column on a small table: nothing here reads or
-- writes messages, so it takes no time however much mail there is, and builds made before it go on as they were.

-- What the owner ruled, by the scrambled mark of the sender or of `@domain`, as rulings are. The sender is sealed.
-- ('then' is a word SQLite keeps for itself, hence goes_to.)
CREATE TABLE rules (
  mark    TEXT    PRIMARY KEY,
  goes_to TEXT    NOT NULL CHECK (goes_to IN ('done', 'expire30')),
  whole   INTEGER NOT NULL,            -- a whole domain, with what is under it
  epoch   INTEGER NOT NULL,
  sealed  BLOB    NOT NULL,
  made_at INTEGER NOT NULL
) WITHOUT ROWID;
-- The Rules page, newest first (GET /api/rules).
CREATE INDEX rules_made ON rules (made_at, mark);

-- The mail each rule caught as it arrived, newest first, and by message for erasing it.
CREATE TABLE ruled (
  mark TEXT    NOT NULL,
  at   INTEGER NOT NULL,
  msg  TEXT    NOT NULL,
  PRIMARY KEY (mark, at, msg)
) WITHOUT ROWID;
CREATE INDEX ruled_msg ON ruled (msg);

-- Where a left list's later mail goes (UNS-05): Junk, as before, unless the owner chose Done or Expiring.
ALTER TABLE left_lists ADD COLUMN goes_to TEXT NOT NULL DEFAULT 'junk' CHECK (goes_to IN ('junk', 'done', 'expire30'));
