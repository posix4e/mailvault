-- One run at a time of a job that asks Google, held for a while and given back when it ends. A run that stops on the
-- way gives it back by its time running out. docs/VAULT.md, "Gmail".
CREATE TABLE leases (
  name   TEXT    PRIMARY KEY,
  holder TEXT    NOT NULL,
  until  INTEGER NOT NULL
) WITHOUT ROWID;

-- Contacts and blocks in pages, newest first (GET /api/rulings).
CREATE INDEX rulings_made ON rulings (made_at, mark);
