-- Telling the owner's devices that mail came (NTF). docs/VAULT.md, "Notices".

-- Where each device that asked for it is told. A token is one installed app's: if it comes under another device, the
-- one that had it was the same phone, and has it no more.
CREATE TABLE notified (
  holder  TEXT    PRIMARY KEY REFERENCES holders (id),
  token   TEXT    NOT NULL UNIQUE,   -- hexadecimal, as Apple gave it to the app
  gateway TEXT    NOT NULL CHECK (gateway IN ('development', 'production')),
  at      INTEGER NOT NULL
) WITHOUT ROWID;

-- What is still to be told to whom. Written in the batch that stores the message, gone once Apple has it. Never more
-- than the last hour's.
CREATE TABLE notices (
  msg    TEXT    NOT NULL,
  holder TEXT    NOT NULL,
  at     INTEGER NOT NULL,
  PRIMARY KEY (msg, holder)
) WITHOUT ROWID;
