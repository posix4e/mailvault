-- Splits: searches the owner pinned beside the Inbox (SPL-01). What each searches for is sealed by the device that pinned
-- it, so all this says is how many there are and when each was made. A new table: nothing here reads or writes messages.
CREATE TABLE splits (
  id      TEXT    PRIMARY KEY,
  epoch   INTEGER NOT NULL,
  sealed  BLOB    NOT NULL,
  made_at INTEGER NOT NULL
) WITHOUT ROWID;
