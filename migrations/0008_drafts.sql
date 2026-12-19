-- What the owner writes. docs/VAULT.md, "Drafts and sending".

-- One row for each draft. All it says is in `sealed`. `version` goes up at each change, and a change names the one it
-- was made from, so that two devices never write over each other (SEND-04).
CREATE TABLE drafts (
  id         TEXT    PRIMARY KEY,
  state      TEXT    NOT NULL CHECK (state IN ('draft', 'sending', 'gone')),
  version    INTEGER NOT NULL,
  changed_at INTEGER NOT NULL,
  epoch      INTEGER,
  sealed     BLOB,
  made_by    TEXT    NOT NULL,
  made_at    INTEGER NOT NULL,
  -- The owner changed it: an assistant that made it cannot any more (CLI-04).
  owners     INTEGER NOT NULL DEFAULT 0
) WITHOUT ROWID;
CREATE INDEX drafts_open ON drafts (changed_at) WHERE state <> 'gone';
CREATE INDEX drafts_made ON drafts (made_by, made_at);

-- So that a device following the log is told of a draft without reading all else that changed.
CREATE INDEX changes_drafts ON changes (seq) WHERE kind = 'draft';

-- The sealed pieces of its files, at f/<draft>/<file>/<piece>.
CREATE TABLE draft_files (
  draft  TEXT    NOT NULL,
  file   TEXT    NOT NULL,
  piece  INTEGER NOT NULL,
  bytes  INTEGER NOT NULL,
  PRIMARY KEY (draft, file, piece)
) WITHOUT ROWID;

-- Each time a draft was sent, and what came of it. The row is there before anything leaves (SEND-11).
CREATE TABLE sends (
  id    TEXT    PRIMARY KEY,
  draft TEXT    NOT NULL,
  state TEXT    NOT NULL CHECK (state IN ('sending', 'sent', 'refused', 'unknown')),
  code  TEXT,
  msg   TEXT,                 -- its copy in Sent
  at    INTEGER NOT NULL
) WITHOUT ROWID;
CREATE INDEX sends_draft ON sends (draft, at);
CREATE INDEX sends_at ON sends (at);
CREATE INDEX sends_open ON sends (at) WHERE state = 'sending';

-- Which of the owner's domains mail may be sent from: set with `mvault sending`, once Cloudflare keeps no text of it (SEAL-09).
ALTER TABLE owned ADD COLUMN sends INTEGER NOT NULL DEFAULT 0;

-- What a message sent from here looks like when it comes back (RTE-12): a scrambled mark of its id and all it says.
CREATE TABLE echoes (
  mark TEXT PRIMARY KEY,
  msg  TEXT NOT NULL
) WITHOUT ROWID;
CREATE INDEX echoes_msg ON echoes (msg);

-- What each assistant did (CLI-14).
CREATE INDEX ops_who ON ops (who, at);
