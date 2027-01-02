"""Compare S10 source to 7.7.1, then exercise synthetic local records. No Swift runtime or real data."""
import json
import re
import sqlite3
import unittest
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

package = Path(__file__).resolve().parents[1]
root = package.parents[1]
ui = package / "Sources/LedgerUI"
core = root / "ios/LedgerCore/Sources/LedgerCore"
settings = ui / "Settings"
original = (root / "components/SettingsView.tsx").read_text()
old_card = original.split("const renderHistory =")[1].split("const renderLayout =")[0]
old_app = (root / "contexts/AppContext.tsx").read_text()
screen = (settings / "OperationHistoryView.swift").read_text()
history = (core / "OperationHistory.swift").read_text()
ops = (core / "Operations.swift").read_text()
batch = (core / "HomeEdits.swift").read_text()
schema = (core / "Resources/Schema.sql").read_text()


class HistoryParity(unittest.TestCase):
    def test_original_mapping_and_colors(self):
        old = re.findall(r"(\w+): \{ label: '([^']+)', icon: '(\w+)', color: 'text-(\w+)-500'", old_card)
        native = re.findall(r'case "(\w+)": .*? = \("([^"]+)", "(\w+)", (.+)\)', screen)
        colors = {"green": ".positive", "blue": "Color(0x3b82f6)", "red": ".negative",
                  "amber": "Color(0xf59e0b)", "purple": "Color(0xa855f7)", "emerald": "Color(0x10b981)"}
        self.assertEqual(len(old), 6)
        self.assertEqual([(k, label, icon, colors[c]) for k, label, icon, c in old], native)
        icons = json.loads((ui / "Resources/Lucide.json").read_text())
        self.assertTrue({icon for _, _, icon, _ in old} | {"Info"} <= icons.keys())
        self.assertIn('(type, "Info", .secondaryInk)', screen)
        self.assertIn('log.details || log.targetId', old_card)
        self.assertIn('details.isEmpty ? row.value.text("targetId") : details', history)

    def test_layout_and_route(self):
        routing = (settings / "SettingsView.swift").read_text()
        self.assertIn('row("ClipboardList", "操作历史", "", .history)', routing)
        self.assertIn('case .history: "操作历史"', routing)
        self.assertIn("SettingsView(model: model, state: model.preferences", (ui / "LedgerShell.swift").read_text())
        self.assertIn(".history", (ui / "Settings/SettingsView.swift").read_text().split("private var subpage:")[1].split("private func title(")[0])
        self.assertIn("OperationHistoryView(state:", routing)
        for old, new in [("暂无操作记录", "暂无操作记录"), ("items-start gap-3", "alignment: .top, spacing: 12"),
                         ("w-8 h-8 rounded-full", "width: 32, height: 32"), ("w-4 h-4", "LedgerIcon(meta.icon, 16)"),
                         ("text-[10px]", "size: 10"), ("text-xs", "size: 12"), ("text-sm font-medium", "size: 14"),
                         ("yyyy/MM/dd HH:mm", "yyyy/MM/dd HH:mm")]:
            self.assertIn(old, old_card)
            self.assertIn(new, screen)
        self.assertIn("clock.timeZone = zone", screen)
        stamp = datetime.fromtimestamp(1704067200, ZoneInfo("Asia/Shanghai"))
        self.assertEqual(stamp.strftime("%Y/%m/%d %H:%M"), "2024/01/01 08:00")

    def test_read_only_history_not_sync_log(self):
        self.assertIn("db.operationLogs.orderBy('timestamp').reverse().toArray()", (root / "services/db.ts").read_text())
        read = history.split("public func operationHistory")[1].split("func recordOperation")[0]
        self.assertIn("storage.records(activeID(), .operationLogs)", read)
        self.assertIn("b.id.utf16.lexicographicallyPrecedes(a.id.utf16)", read)
        self.assertNotRegex(read + screen, r"\.prefix\(|\.filter\(|backupLogs|syncLogs|URLSession|storage\.save|storage\.run")
        self.assertNotIn("operationLogs", (core / "CloudFormat.swift").read_text())
        self.assertIn('guard edit.table != .settings', history)
        self.assertNotRegex(history, r'"(?:note|tradeKeys|apiKey|authSession|webdavPass)"')

    def test_single_batch_and_undo(self):
        for text in ["撤回删除", "撤回批量删除", "批量删除 ", "Batch update ", "Delete ", "Update amount ", "Add "]:
            self.assertIn(text, old_app)
            self.assertIn(text, history)
        self.assertIn('type = "restore"', history)
        self.assertIn('target: "batch"', history)
        self.assertIn("batch: true", (ui / "HomeBatchView.swift").read_text())
        self.assertIn("undoWasBatch", (ui / "LedgerHomeModel.swift").read_text())
        self.assertIn("batch || edits.count > 1", batch)
        self.assertLess(batch.index("storage.transaction"), batch.index("logOperations: !grouped"))
        self.assertLess(batch.index("logOperations: !grouped"), batch.index("try recordBatch"))
        self.assertIn("try recordEdit(edit, old: oldValue, new: value", ops)
        self.assertIn("try recordOperation(", (core / "CategoryManagement.swift").read_text())

    def test_csv_dispatch_does_not_invent_history(self):
        self.assertIn("await addTransaction(normalized)", old_app.split("const smartImportCsv =")[1])
        self.assertNotRegex(old_app, r"logOperation\('(import|export)'")
        self.assertIn("try writeValidated(edits,", (core / "LedgerImport.swift").read_text())
        self.assertNotIn(".operationLogs", (core / "LedgerExport.swift").read_text())
        self.assertIn("Add ", history)
        self.assertIn("卖出", history)
        self.assertIn("买入", history)

    def test_synthetic_cross_book_order_and_equal_time(self):
        # Model the original reverse composite index, including more than 50 rows and a deleted book.
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.execute("CREATE TABLE history (id TEXT PRIMARY KEY, stamp INTEGER, ledger TEXT, details TEXT, target TEXT)")
        db.executemany("INSERT INTO history VALUES(?,?,?,?,?)",
                       [(f"id-{i:02d}", 10, "life", "first", "other") for i in range(65)]
                       + [("new", 11, "archived", "", "target"), ("old", 9, "trade", None, "fallback")])
        result = db.execute("SELECT id, COALESCE(NULLIF(details,''),target) FROM history ORDER BY stamp DESC, id DESC").fetchall()
        self.assertEqual(len(result), 67)
        self.assertEqual(result[:2], [("new", "target"), ("id-64", "first")])
        self.assertEqual(result[-2:], [("id-00", "first"), ("old", "fallback")])

    def test_simulated_batch_is_atomic_with_local_history(self):
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.executescript(schema)
        write = "INSERT OR REPLACE INTO records VALUES('active',?,?,?)"
        read = "SELECT collection,record_id,sealed FROM records ORDER BY 1,2"
        before = [("backupLogs", "remote", b"unchanged"), ("transactions", "a", b"live"), ("transactions", "b", b"live")]
        with db:
            db.executemany(write, before)
        writes = [(table, key, b"delete") for key in ["a", "b"] for table in ["transactions", "syncQueue"]]
        writes.append(("operationLogs", "batch-log", b"batch"))
        for stop in range(len(writes)):
            with self.assertRaises(InterruptedError):
                with db:
                    for index, row in enumerate(writes):
                        db.execute(write, row)
                        if index == stop:
                            raise InterruptedError
            self.assertEqual(db.execute(read).fetchall(), before)
        with db:
            db.executemany(write, writes)
        after = db.execute(read).fetchall()
        self.assertEqual([v for t, _, v in after if t == "operationLogs"], [b"batch"])
        self.assertEqual([k for t, k, _ in after if t == "syncQueue"], ["a", "b"])
        self.assertIn(before[0], after)


if __name__ == "__main__":
    unittest.main(verbosity=2)
