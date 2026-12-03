CREATE TABLE IF NOT EXISTS devices (
    id TEXT PRIMARY KEY,
    token_hash TEXT NOT NULL UNIQUE,
    role TEXT NOT NULL DEFAULT 'visitor' CHECK (role IN ('visitor', 'preview')),
    save_json TEXT,
    appearance_mode TEXT NOT NULL DEFAULT 'auto'
        CHECK (appearance_mode IN ('auto', 'kitten', 'youth', 'adult')),
    appearance_version INTEGER NOT NULL DEFAULT 0,
    pending_restore_id TEXT,
    pending_restore_json TEXT,
    last_restore_id TEXT,
    CHECK ((pending_restore_id IS NULL) = (pending_restore_json IS NULL))
);

-- Swift sends score totals in the heartbeat. Events need only a receipt for retry.
CREATE TABLE IF NOT EXISTS event_receipts (
    device_id TEXT NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
    event_id TEXT NOT NULL,
    PRIMARY KEY (device_id, event_id)
) WITHOUT ROWID;

CREATE TABLE IF NOT EXISTS gifts (
    device_id TEXT NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
    gift_id TEXT NOT NULL,
    title TEXT NOT NULL,
    message TEXT NOT NULL,
    rewards_json TEXT NOT NULL,
    deliver_at INTEGER NOT NULL DEFAULT 0,
    claimed INTEGER NOT NULL DEFAULT 0 CHECK (claimed IN (0, 1)),
    PRIMARY KEY (device_id, gift_id)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS gift_mailbox ON gifts(device_id, claimed, deliver_at);

CREATE TABLE IF NOT EXISTS admin_audit (
    id INTEGER PRIMARY KEY,
    action TEXT NOT NULL,
    target_id TEXT NOT NULL REFERENCES devices(id),
    source_id TEXT REFERENCES devices(id),
    operation_id TEXT,
    detail TEXT NOT NULL,
    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    UNIQUE (action, target_id, operation_id)
);

CREATE TABLE IF NOT EXISTS cms_content (
    page_key TEXT NOT NULL,
    version INTEGER NOT NULL CHECK (version >= 1),
    status TEXT NOT NULL CHECK (status IN ('draft', 'published', 'archived')),
    content_json TEXT NOT NULL,
    PRIMARY KEY (page_key, version)
);
CREATE UNIQUE INDEX IF NOT EXISTS current_cms_version ON cms_content(page_key, status)
    WHERE status IN ('draft', 'published');
CREATE TABLE IF NOT EXISTS media (
    id TEXT PRIMARY KEY,
    storage_key TEXT NOT NULL UNIQUE,
    mime_type TEXT NOT NULL,
    byte_length INTEGER NOT NULL CHECK (byte_length >= 0),
    caption TEXT NOT NULL DEFAULT ''
);
