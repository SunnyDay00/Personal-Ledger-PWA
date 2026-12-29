-- Application Support only. No SQL in this file is sent to any service.
CREATE TABLE IF NOT EXISTS identity (
    singleton INTEGER PRIMARY KEY CHECK (singleton=1),
    key_id TEXT NOT NULL,
    active TEXT,
    staging TEXT,
    CHECK (active IS NULL OR staging IS NULL)
);
CREATE TABLE IF NOT EXISTS records (
    dataset TEXT NOT NULL,
    collection TEXT NOT NULL,
    record_id TEXT NOT NULL,
    sealed BLOB NOT NULL,
    PRIMARY KEY (dataset, collection, record_id)
) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS attachment_parts (
    dataset TEXT NOT NULL,
    collection TEXT NOT NULL CHECK(collection IN ('images','pending_uploads')),
    record_id TEXT NOT NULL,
    part_offset INTEGER NOT NULL CHECK(part_offset>=0),
    sealed BLOB NOT NULL,
    PRIMARY KEY (dataset,collection,record_id,part_offset),
    FOREIGN KEY (dataset,collection,record_id)
      REFERENCES records(dataset,collection,record_id) ON DELETE CASCADE
) WITHOUT ROWID;
PRAGMA user_version=1;
