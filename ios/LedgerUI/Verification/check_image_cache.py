"""S09 source parity plus synthetic SQLite checks using the native schema and delete statement."""
import re
import sqlite3
import unittest
from pathlib import Path

package = Path(__file__).resolve().parents[1]
root = package.parents[1]
ui = package / "Sources/LedgerUI"
core = root / "ios/LedgerCore/Sources/LedgerCore"
settings = ui / "Settings"
original = (root / "components/SettingsView.tsx").read_text()
storage = original.split("const renderStorage =")[1].split("const renderMainContent =")[0]
legacy = (root / "services/imageService.ts").read_text()
view = (settings / "ImageCacheView.swift").read_text()
model = (settings / "ImageCacheModel.swift").read_text()
events = (settings / "SettingsModel.swift").read_text()
routing = (settings / "SettingsView.swift").read_text()
cache = (core / "ImageCache.swift").read_text()
reader = (core / "AttachmentReader.swift").read_text()
schema = (core / "Resources/Schema.sql").read_text()
sql = re.findall(r'"(DELETE FROM records [^"]+)"', cache)
mb = 1024 ** 2


class CacheParity(unittest.TestCase):
    def test_route_layout_and_confirmation(self):
        for title in ["图片缓存", "存储空间"]:
            self.assertIn(title, original)
            self.assertIn(title, routing)
        self.assertIn("SettingsView(model: model, state: model.preferences", (ui / "LedgerShell.swift").read_text())
        self.assertIn(".storage", (ui / "Settings/SettingsView.swift").read_text().split("private var subpage:")[1].split("private func title(")[0])
        self.assertIn("ImageCacheView(state: page)", routing)
        labels = ["缓存管理", "已缓存图片", "缓存容量限制", "清空图片缓存"]
        for text in [storage, view]:
            indices = [text.index(s) for s in labels]
            self.assertEqual(indices, sorted(indices))
        self.assertIn(re.search(r"window.confirm\('([^']+)'\)", storage)[1], view)
        self.assertIn(".cancel(", view)
        self.assertLess(view.index(".destructive("), view.index(".clear(request)"))
        self.assertIn("guard let home, !closed, !saving", model)
        self.assertIn('home.play(.delete)', model)
        self.assertIn('.precision(.fractionLength(2))', model)
        self.assertIn('Decimal(bytes) / 1_048_576', model)

    def test_byte_limits_and_settings_contract(self):
        expected = [(int(n), label) for n, label in re.findall(r'<option value=\{(\d+)\}>([^<]+)', storage)]
        titles = dict(re.findall(r'case \.(\w+): "([^"]+)"', model))
        actual = [(int(n.replace("_", "")), titles[name])
                  for name, n in re.findall(r"case (\w+) = ([\d_]+)", cache)]
        self.assertEqual(expected, actual)
        self.assertEqual([n for n, _ in actual], [mb * n for n in [50, 100, 200, 500, 1024]])
        self.assertIn("imageCacheLimit || 209715200", storage)
        self.assertIn("?? .mb200", cache)
        self.assertIn('"imageCacheLimit"', (core / "CloudFormat.swift").read_text())
        change = cache.split("public func setImageCacheLimit")[1].split("public func clearImageCache")[0]
        self.assertRegex(change, r'LocalEdit\(\s*\.settings, id: "main"')
        self.assertIn('changes: ["imageCacheLimit": .number(Decimal(limit.rawValue))]', change)
        self.assertIn("dataset == snapshot.dataset", change)
        self.assertIn("== snapshot.owner", change)
        self.assertNotIn("token", cache)
        self.assertNotRegex(change, r"DELETE|reduceImageCache|enforceImageCacheLimit")

    def test_cache_is_separate_and_local(self):
        self.assertIn("db.images.clear()", legacy)
        self.assertIn("db.pending_uploads.put(", legacy)
        self.assertIn("LocalTable.pendingUploads, .images", (core / "LedgerDatabase.swift").read_text())
        self.assertIn("lastAccess", reader)
        self.assertLess(reader.index("let generation = imageCacheGeneration"), reader.index("try await load(request)"))
        self.assertIn("if generation == imageCacheGeneration", reader)
        self.assertIn("imageCacheGeneration = UUID()", cache)
        self.assertEqual(sql, ["DELETE FROM records WHERE dataset=? AND collection='images' AND record_id=?"])
        self.assertIn("storage.records(dataset, .images)", cache)
        self.assertIn("let bytes = record.bytes", cache)
        self.assertIn("!reserved.contains(image.key)", cache)
        self.assertIn("if let confirmed, confirmed != status", cache)
        self.assertNotRegex(cache + model + view, r'URLSession|accountRequest|/image/|/upload/|storage\.save\(|storage\.part\(')

    def test_delayed_lru(self):
        old = (root / "contexts/AppContext.tsx").read_text()
        self.assertRegex(old, r"imageService\.enforceCacheLimit\(\)[^\n]*\n\s*\}, 10000\)")
        self.assertIn("db.images.orderBy('lastAccess')", legacy)
        self.assertIn("cacheCleanupAt = now.addingTimeInterval(10)", events)
        self.assertIn("cacheCleanupAt = .distantFuture", events)
        tick = events.split("func tick(now: Date)")[1]
        self.assertLess(tick.index("await maintainImageCache"), tick.index("guard online"))
        self.assertIn("($0.accessed, $0.key) < ($1.accessed, $1.key)", cache)
        self.assertIn("remaining > target", cache)
        # Age order deliberately differs from primary key order. Stop at equality.
        items = [(3, "a", 30), (1, "z", 30), (2, "b", 20), (0, "p", 10)]
        remaining = sum(row[2] for row in items)
        removed = []
        for _, name, size in sorted(items):
            if remaining <= 50:
                break
            removed.append(name)
            remaining -= size
        self.assertEqual((removed, remaining), (["p", "z"], 50))


class CacheSQLite(unittest.TestCase):
    def setUp(self):
        db = self.db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.executescript("PRAGMA foreign_keys=ON;\n" + schema)
        with db:
            for scope in ["active", "other"]:
                for table, keys in [("images", ["a", "b", "local"]), ("pending_uploads", ["a", "only"]),
                                    ("settings", ["main"]), ("transactions", ["entry"]), ("syncQueue", ["queued"])]:
                    for key in keys:
                        values = (scope, table, key)
                        db.execute("INSERT INTO records VALUES(?,?,?,?)", values + (b"sample",))
                        if table in ["images", "pending_uploads"]:
                            for offset in [0, 196608]:
                                db.execute("INSERT INTO attachment_parts VALUES(?,?,?,?,?)",
                                           values + (offset, f"{table}-{key}-{offset}".encode()))

    def rows(self):
        return [self.db.execute(f"SELECT * FROM {table} ORDER BY 1,2,3,4").fetchall()
                for table in ["records", "attachment_parts"]]

    def test_cache_clear_retains_both_types_of_pending_and_other_dataset(self):
        before = self.rows()
        with self.db:
            for key in ["a", "b", "local"]:
                self.db.execute(sql[0], ("active", key))
        for old, new in zip(before, self.rows()):
            self.assertEqual(new, [r for r in old if r[:2] != ("active", "images")])
        self.assertFalse(self.db.execute("PRAGMA foreign_key_check").fetchall())

    def test_guest_only_copy_preserved(self):
        # 'a' has a pending original. 'local' is referenced without one. 'b' is disposable.
        pending = {row[2] for row in self.rows()[0] if row[:2] == ("active", "pending_uploads")}
        protected = {"a", "local"} - pending
        with self.db:
            for key in {"a", "b", "local"} - protected:
                self.db.execute(sql[0], ("active", key))
        records, parts = self.rows()
        self.assertEqual([r[2] for r in records if r[:2] == ("active", "images")], ["local"])
        self.assertEqual([r[3] for r in parts if r[:3] == ("active", "images", "local")], [0, 196608])

    def test_interrupted_eviction_rolls_back_parts_and_metadata(self):
        self.assertIn("storage.transaction", cache.split("private func reduceImageCache")[1])
        before = self.rows()
        self.db.execute("""CREATE TEMP TRIGGER stop BEFORE DELETE ON records
                           WHEN OLD.collection='images' AND OLD.record_id='b'
                           BEGIN SELECT RAISE(ABORT,'interrupted'); END""")
        with self.assertRaises(sqlite3.IntegrityError):
            with self.db:
                for key in ["a", "b"]:
                    self.db.execute(sql[0], ("active", key))
        self.assertEqual(self.rows(), before)


if __name__ == "__main__":
    unittest.main(verbosity=2)
