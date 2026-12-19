-- One verdict for each message, shared: what a device's judge made of it, so that every device shows the same label
-- (JUNK-01). The level and how it was reached are clear; the reasons in words are sealed by the device that judged it.
ALTER TABLE messages ADD COLUMN verdict TEXT CHECK (verdict IS NULL OR verdict IN ('clean', 'off', 'spam', 'phishing'));
ALTER TABLE messages ADD COLUMN verdict_how TEXT CHECK (verdict_how IS NULL OR verdict_how IN ('rules', 'model', 'pcc'));
ALTER TABLE messages ADD COLUMN verdict_sure INTEGER NOT NULL DEFAULT 0;
ALTER TABLE messages ADD COLUMN verdict_epoch INTEGER;
ALTER TABLE messages ADD COLUMN verdict_why BLOB;
