"""Read-only contract checks and in-memory SQLite tests. No iOS build, network or real data."""
from pathlib import Path
import re
import sqlite3
import unittest

package = Path(__file__).resolve().parents[1]
project = package.parents[1]
core = package / "Sources/LedgerCore"
codec = (core / "CloudFormat.swift").read_text()
old = (project / "contexts/AppContext.tsx").read_text()


class StorageTests(unittest.TestCase):
    def test_setting_allowlist(self):
        ts = (project / "services/settingsUtils.ts").read_text()
        expected = re.findall(r"'(\w+)'", ts.split("SYNCABLE_SETTINGS_KEYS:")[1].split("];")[0])
        native = re.findall(r'"(\w+)"', codec.split("static let settingsKeys")[1].split("]")[0])
        self.assertEqual(len(expected), 29)
        self.assertEqual(set(native), set(expected))
        self.assertFalse({"searchHistory", "authSession", "authMode", "cfConfig"} & set(native))

    def test_legacy_cloud_entity_names(self):
        fields = codec.split("static let fields:")[1].split("private static let lists")[0]
        for name, table in [("Ledger","ledgers"), ("Category","categories"), ("Group","categoryGroups"), ("Tx","transactions")]:
            body = old.split("const map" + name + " =")[1].split("});")[0]
            expected = re.findall(r"^\s+(\w+): ", body, flags=re.M)
            self.assertTrue(expected)
            native = re.findall(r'"(\w+)"', fields.split("." + table + ":")[1].split("]")[0])
            self.assertEqual(expected, native)

    def test_legacy_store_inventory(self):
        db = (project / "services/db.ts").read_text().split("constructor()")[1].split("aiMessages:")[0]
        names = set(re.findall(r"^\s*(\w+): '(?:id|key)",db,flags=re.M)) | {"aiMessages"}
        src = (core / "Resources/LegacyReader.js").read_text()
        self.assertEqual(len(names), 13)
        self.assertEqual(names,set(re.findall(r"'(\w+)'",src.split("const tables = [")[1].split("]")[0])))
        self.assertNotRegex(src, r'\b(?:fetch|XMLHttpRequest|WebSocket|sendBeacon|deleteDatabase|readwrite)\b')

    def setUp(self):
        self.db = sqlite3.connect(":memory:")
        self.db.execute("PRAGMA foreign_keys=ON")
        self.db.executescript((core/"Resources/Schema.sql").read_text())
        self.db.execute("INSERT INTO identity VALUES(1,'test-key',NULL,'batch')")
        self.db.commit()

    def tearDown(self):
        self.db.close()

    def test_atomic_activation(self):
        def state():
            return self.db.execute("SELECT active,staging FROM identity").fetchone()
        switch = "UPDATE identity SET active=staging,staging=NULL WHERE singleton=1 AND active IS NULL AND staging=?"
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute("UPDATE identity SET active='bad'")
        self.db.execute(switch,("batch",))
        self.db.rollback()
        self.assertEqual(state(),(None,"batch"))
        with self.db:
            self.assertEqual(self.db.execute(switch,("wrong",)).rowcount,0)
            self.assertEqual(self.db.execute(switch,("batch",)).rowcount,1)
        self.assertEqual(state(),("batch",None))
        self.assertEqual(self.db.execute(switch,("batch",)).rowcount,0)

    def test_cache_eviction_preserves_pending(self):
        for table in ["images","pending_uploads"]:
            self.db.execute("INSERT INTO records VALUES('batch',?,'img',X'11')",(table,))
            self.db.execute("INSERT INTO attachment_parts VALUES('batch',?,'img',0,X'12')",(table,))
        self.db.execute("DELETE FROM records WHERE collection='images'")
        self.assertEqual(self.db.execute("SELECT collection FROM attachment_parts").fetchall(),[("pending_uploads",)])
        self.assertEqual(self.db.execute("PRAGMA foreign_key_check").fetchall(),[])

    def test_no_orphan_blobs_or_partial_edits(self):
        with self.assertRaises(sqlite3.IntegrityError):
            with self.db:
                self.db.execute("INSERT INTO records VALUES('batch','transactions','tx',X'14')")
                self.db.execute("INSERT INTO attachment_parts VALUES('batch','images','x',0,X'01')")
        self.assertEqual(self.db.execute("SELECT count(*) FROM records").fetchone()[0],0)


if __name__ == "__main__":
    unittest.main()
