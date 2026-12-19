-- Three more facts about a message, added while there is no mail yet: with 400,000 messages the Inbox's index would have
-- to be made again.

-- 'gmail': fetched from there, so Google's findings about its sender are the ones to believe (JUNK-09). Else it came here.
ALTER TABLE messages ADD COLUMN via TEXT;
-- Sent by the owner and come back to them: in Sent and in the Inbox (RTE-12).
ALTER TABLE messages ADD COLUMN returned INTEGER NOT NULL DEFAULT 0;
-- Every address it reached is set aside in a box: in those boxes and not in the Inbox (BOX-01, BOX-02).
ALTER TABLE messages ADD COLUMN boxed INTEGER NOT NULL DEFAULT 0;

-- The Inbox, word for word as src/sync/lists.ts has it.
DROP INDEX messages_inbox;
CREATE INDEX messages_inbox ON messages (arrived_at, id)
  WHERE state = 'live' AND (folder = 'in' OR returned = 1) AND boxed = 0 AND done_at IS NULL AND junk IS NULL;

DROP TRIGGER messages_added;
CREATE TRIGGER messages_added AFTER INSERT ON messages WHEN NEW.state = 'live'
BEGIN
  UPDATE tallies SET
    every  = every  + 1,
    inbox  = inbox  + ((NEW.folder = 'in' OR NEW.returned = 1) AND NEW.boxed = 0 AND NEW.done_at IS NULL AND NEW.junk IS NULL),
    toread = toread + (NEW.toread_at IS NOT NULL),
    done   = done   + (NEW.done_at IS NOT NULL),
    sent   = sent   + (NEW.folder = 'sent'),
    junk   = junk   + (NEW.junk IS NOT NULL)
  WHERE one = 1;
END;

DROP TRIGGER messages_changed;
CREATE TRIGGER messages_changed AFTER UPDATE OF state, folder, done_at, toread_at, junk, returned, boxed ON messages
BEGIN
  UPDATE tallies SET
    every  = every  + (NEW.state = 'live') - (OLD.state = 'live'),
    inbox  = inbox  + (NEW.state = 'live' AND (coalesce(NEW.folder, '') = 'in' OR NEW.returned = 1) AND NEW.boxed = 0 AND NEW.done_at IS NULL AND NEW.junk IS NULL)
                    - (OLD.state = 'live' AND (coalesce(OLD.folder, '') = 'in' OR OLD.returned = 1) AND OLD.boxed = 0 AND OLD.done_at IS NULL AND OLD.junk IS NULL),
    toread = toread + (NEW.state = 'live' AND NEW.toread_at IS NOT NULL) - (OLD.state = 'live' AND OLD.toread_at IS NOT NULL),
    done   = done   + (NEW.state = 'live' AND NEW.done_at IS NOT NULL) - (OLD.state = 'live' AND OLD.done_at IS NOT NULL),
    sent   = sent   + (NEW.state = 'live' AND coalesce(NEW.folder, '') = 'sent') - (OLD.state = 'live' AND coalesce(OLD.folder, '') = 'sent'),
    junk   = junk   + (NEW.state = 'live' AND NEW.junk IS NOT NULL) - (OLD.state = 'live' AND OLD.junk IS NOT NULL)
  WHERE one = 1;
END;

-- Which messages are for a box's address, for that box's own list. Filled when an address is set aside, and by mail
-- that arrives afterwards.
CREATE TABLE in_box (
  address TEXT    NOT NULL,
  at      INTEGER NOT NULL,
  msg     TEXT    NOT NULL,
  PRIMARY KEY (address, at, msg)
) WITHOUT ROWID;
CREATE INDEX in_box_msg ON in_box (msg);
