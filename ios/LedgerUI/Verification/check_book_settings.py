"""Offline contract checks and independent examples. Does not run iOS code."""
import csv
import hashlib
import io
import json
import re
import sqlite3
import unittest
from datetime import datetime, timezone, timedelta
from pathlib import Path
from zoneinfo import ZoneInfo

package = Path(__file__).resolve().parents[1]
root = package.parents[1]
ui = package / "Sources/LedgerUI"
core = root / "ios/LedgerCore/Sources/LedgerCore"
ref = (root / "components/SettingsView.tsx").read_text()
context = (root / "contexts/AppContext.tsx").read_text()
legacy = ref.split("const renderLedgers =")[1]
page = (ui / "Settings/BookSettingsView.swift").read_text()
editor = (ui / "Settings/BookEditorView.swift").read_text()
picker = (ui / "Settings/SyncLogView.swift").read_text().split("struct DefaultLedgerPicker")[1]
model = (ui / "Settings/BookSettingsModel.swift").read_text()
store = (core / "LedgerManagement.swift").read_text()
export = (core / "LedgerExport.swift").read_text()
codec = (core / "BackupCSV.swift").read_text()
load = (core / "LedgerImport.swift").read_text()
fixture = json.loads((package / "Tests/LedgerUITests/Resources/HomeReview.json").read_text())


class BookSettingsChecks(unittest.TestCase):
    def test_settings_order_entry_points_and_removal(self):
        for source in [legacy, page]:
            labels = ["导出开始日期（可选）", "导出结束日期（可选）", "清空筛选", "导入数据",
                      "支持导入 CSV 账单数据到当前账本。", "选择 CSV 文件"]
            positions = [source.index(label) for label in labels]
            self.assertEqual(positions, sorted(positions))
            self.assertIn("创建于", source)
            self.assertIn("当前", source)
        self.assertLess(page.index("清空筛选"), page.index("ForEach(books"))
        self.assertLess(page.index("ForEach(books"), page.index("导入数据"))
        self.assertEqual(re.findall(r'action\("(\w+)"', page), ["Download", "Edit2", "Trash2"])
        self.assertIn("books.count > 1", page)
        self.assertIn("fromSettings: true", page)
        self.assertIn("request.id == currentID ? firstRemainingID : currentID", store)
        self.assertIn("request.matches(affected)", store)
        self.assertIn('first(where: { $0.recordID != removal.id })', (ui / "LedgerHomeModel.swift").read_text())
        self.assertIn("state.form.original == nil ? .move(edge: .bottom) : .opacity", (ui / "LedgerShell.swift").read_text())

    def test_edit_and_create_protect_existing_type(self):
        colors = (root / "constants.ts").read_text().split("const THEME_PRESETS = [")[1].split("];")[0]
        expected = re.findall(r"#[A-F0-9]{6}", colors)
        self.assertEqual(len(expected), 8)
        self.assertEqual(expected, re.findall(r"#[A-F0-9]{6}", store.split("static let themes")[1].split("]")[0]))
        for label in ["新建账本", "编辑账本", "主题颜色", "显示货币", "账本类型",
                      "已有记录后不能修改账本类型", "选择后会生成对应的分类和录入方式。"]:
            self.assertIn(label, legacy)
            self.assertIn(label, editor)
        self.assertIn("LedgerCurrencies.ordered", editor)
        self.assertIn(".disabled(state.locked)", editor)
        self.assertIn("$0.isLive", model)
        edit = store.split("func saveLedgerFromSettings")[1].split("func deleteInactiveLedger")[0]
        self.assertLess(edit.index("LedgerManagementError.lockedType"), edit.index("try writeValidated"))
        self.assertIn("CloudFormat.local(stored.value, table: .ledgers) == expected", edit)

    def test_illustrations_are_the_original_bytes_and_copy(self):
        images = re.findall(r"'/([\w-]+\.webp)'", ref)
        images = [name for name in images if name.startswith("ledger-type-")]
        self.assertEqual(len(set(images)), 4)
        for name in images:
            source = (root / "public" / name).read_bytes()
            self.assertEqual(source, (ui / "Resources/LedgerTypes" / name).read_bytes())
        self.assertIn('.copy("Resources/LedgerTypes")', (package / "Package.swift").read_text())
        intro = ref.split("const LEDGER_TYPE_INTRO")[1].split("const getSystemPrefersDark")[0]
        lines = re.findall(r"(?:description|detail|scenario): '([^']+)'", intro)
        self.assertEqual(len(lines), 6)
        for line in lines:
            self.assertIn(line, editor)

    def test_date_boundaries_and_share(self):
        for label in ["new Date(exportStart).setHours(0, 0, 0, 0)",
                      "new Date(exportEnd).setHours(23, 59, 59, 999)", "yyyyMMdd_HHmm", "暂无可导出的记录"]:
            self.assertIn(label, ref)
        for label in ["formatter.timeZone = .gmt", "calendar.dateInterval(of: .day",
                      "lower..<upper", "span.contains(stamp)", "yyyyMMdd_HHmm", "暂无可导出的记录"]:
            self.assertIn(label, export)
        self.assertLess(export.index("guard !records.isEmpty"), export.index("try apply("))
        for day, zone, hours in [("2026-03-09", "America/New_York", 23),
                                 ("2026-11-02", "America/New_York", 25),
                                 ("2026-10-11", "Asia/Shanghai", 24)]:
            utc = datetime.fromisoformat(day).replace(tzinfo=timezone.utc)
            start = utc.astimezone(ZoneInfo(zone)).replace(hour=0)
            end = start + timedelta(days=1)
            self.assertEqual(end.timestamp() - start.timestamp(), hours * 3600)
        self.assertIn("UIActivityViewController", page)
        self.assertIn("startAccessingSecurityScopedResource()", model)
        self.assertIn("stopAccessingSecurityScopedResource()", model)
        self.assertNotIn("removeItem(at: url)", model)
        self.assertIn(".completeFileProtection", model)

    def test_import_columns_and_encodings(self):
        headers = re.findall(r"'(\w+)'", (root / "utils.ts").read_text().split("const headers = [")[1].split("];")[0])
        self.assertEqual(len(headers), 36)
        self.assertEqual(headers, re.search(r'static let header\s*=\s*"([^"]+)"', codec)[1].split(","))
        for encoding in ["utf16LittleEndian", "utf16BigEndian", "utf8"]:
            self.assertIn("encoding = ." + encoding, codec)
        for delimiter in ",;\t":
            output = io.StringIO()
            writer = csv.DictWriter(output, fieldnames=headers, delimiter=delimiter)
            writer.writeheader()
            note = '茶,"咖啡"\n第二行'
            writer.writerow({"Note": note, "id": "tea", "rawType": "expense", "dateTs": 123, "Amount": 1})
            for encoding in ("utf-8", "utf-16-le", "utf-16-be"):
                data = ("\ufeff" + output.getvalue()).encode(encoding)
                decoded = data.decode(encoding).lstrip("\ufeff")
                rows = list(csv.DictReader(io.StringIO(decoded), delimiter=delimiter))
                self.assertEqual([row["Note"] for row in rows], [note])
        self.assertIn("home.currentLedgerID == book.recordID", model)
        self.assertIn('importTarget != nil || (headers.contains("id") && headers.contains("ledgerId"))', codec)
        self.assertIn('for row in records where !row.transaction.deleted', load)

    def test_lot_mapping_and_rollback_example(self):
        for rule in ["ids.destination", "ids.owners[id] != nil", "try ids.allocation",
                     "tradeKeyAllocations", "validateTrade", "EntryFailure.missingKeys"]:
            self.assertIn(rule, load)
        self.assertLess(load.index("try storage.transaction"), load.index("try writeValidated"))
        self.assertLess(load.index("try writeValidated"), load.index("try validateTrade"))
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.executescript("CREATE TABLE tx (id TEXT PRIMARY KEY, book TEXT, lot TEXT);"
                         "CREATE TABLE queue (id TEXT PRIMARY KEY);")
        original = [tx for tx in fixture["transactions"] if tx["ledgerId"] == "trade"]
        with db:
            db.executemany("INSERT INTO tx VALUES (?, 'trade', ?)",
                           [(row["id"], row.get("tradeAllocations", [{}])[0].get("buyTransactionId")) for row in original])
        def destination(source):
            key = json.dumps(["csv", "copy", source], separators=(",", ":")).encode()
            return hashlib.sha256(key).hexdigest()[:32]
        def copy(rows):
            with db:
                for key, ref in rows:
                    db.execute("INSERT OR IGNORE INTO tx VALUES (?, 'copy', ?)", (destination(key), destination(ref) if ref else None))
                    db.execute("INSERT OR IGNORE INTO queue VALUES (?)", (destination(key),))
                if db.execute("SELECT 1 FROM tx WHERE book='copy' AND lot NOT IN (SELECT id FROM tx WHERE book='copy')").fetchone():
                    raise ValueError("unknown lot")
        with self.assertRaises(ValueError):
            copy([("sale", "buy")])
        self.assertEqual(db.execute("SELECT count(*) FROM queue").fetchone()[0], 0)
        for _ in range(2):
            copy([("sale", "buy"), ("buy", None)])
        self.assertEqual(db.execute("SELECT count(*) FROM tx").fetchone()[0], 4)
        self.assertEqual(db.execute("SELECT lot FROM tx WHERE id='sale'").fetchone()[0], "buy")
        self.assertEqual(db.execute("SELECT lot FROM tx WHERE id=?", (destination("sale"),)).fetchone()[0], destination("buy"))

    def test_default_book_and_last_selection_are_separate(self):
        for text in ["选择默认账本", "上次使用 (自动)", "Clock", "themeColor", "Check", "defaultLedgerId"]:
            self.assertIn(text, ref)
            self.assertIn(text, picker)
        self.assertIn("width: 12, height: 12", picker)
        self.assertIn("geometry.size.height * 0.6", picker)
        self.assertNotIn("switchBook(", picker)
        self.assertIn("lastLedgerId && ledgers.some", context)
        home = (ui / "HomeData.swift").read_text().split("var selectedBook:")[1].split("var rates:")[0]
        self.assertIn('preferences["lastLedgerId"]', home)
        self.assertIn("?? books.first", home)
        self.assertNotIn("defaultLedgerId", home)


if __name__ == "__main__":
    unittest.main(verbosity=2)
