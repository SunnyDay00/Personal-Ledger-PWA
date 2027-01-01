"""Source parity and independent calendar/SQLite examples. Does not run Swift or contact any service."""
import calendar
import json
import re
import sqlite3
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from zoneinfo import ZoneInfo

package = Path(__file__).resolve().parents[1]
root = package.parents[1]
ui = package / "Sources/LedgerUI"
core = root / "ios/LedgerCore/Sources/LedgerCore"
old = (root / "components/SettingsView.tsx").read_text()
service = (root / "services/autoRecords.ts").read_text()
original = (root / "contexts/AppContext.tsx").read_text()
normalizer = (root / "services/settingsUtils.ts").read_text()
rules = (core / "AutoRecord.swift").read_text()
store = (core / "AutoRecordStorage.swift").read_text()
ops = (core / "Operations.swift").read_text().split("public func runAutoRecords")[1]
settings = ui / "Settings"
state = (settings / "SettingsModel.swift").read_text()
model = (settings / "AutoRecordModel.swift").read_text()
page = (settings / "AutoRecordsView.swift").read_text()
editor = (settings / "AutoRecordEditor.swift").read_text()


def due(start, now, hour=8, minute=0, weekdays=None, month_day=None):
    """Reference by enumerating local dates in order, independent of month stepping."""
    cursor = start.date()
    found = []
    while cursor <= now.date() and len(found) < 366:
        candidate = datetime.combine(cursor, datetime.min.time(), start.tzinfo).replace(hour=hour, minute=minute)
        valid_month = not month_day or cursor.day == min(month_day, calendar.monthrange(cursor.year, cursor.month)[1])
        valid_week = not weekdays or cursor.isoweekday() % 7 in weekdays
        if valid_month and valid_week and start < candidate <= now:
            found.append((f"auto_r_{cursor:%Y%m%d}", candidate.timestamp()))
        cursor += timedelta(days=1)
    return found


class AutomaticRecords(unittest.TestCase):
    def test_list_and_actions(self):
        self.assertIn("AutoRecordsView(state: page", (settings / "SettingsView.swift").read_text())
        self.assertIn("AutoRecordEditor(state: state", (ui / "LedgerShell.swift").read_text())
        for label in ["全部", "开启", "支出", "收入", "全部开启", "全部关闭", "暂无自动记录",
                      "新建自动记录", "已开启", "已关闭", "失效", "删除这个自动记录？"]:
            self.assertIn(label, old)
            self.assertIn(label, page)
        self.assertEqual(re.findall(r'metric\("(\w+)"', page), ["全部", "开启", "支出", "收入"])
        self.assertIn("autoRecords.filter(rule => rule.enabled)", old)
        for kind in ["income", "expense"]:
            self.assertIn('rules.filter { $0.type == "' + kind + '" }.reduce', model)
        self.assertIn('ledger?["ledgerType"] == .string("trading")', model)
        self.assertIn("!ledger || !category || isTradingLedger(ledger)", old)
        for op in ["toggle", "all", "delete"]:
            self.assertIn(f"state.submit(.{op}(", page)

    def test_two_steps_and_icons(self):
        for label in ["基本信息", "记录规则", "上一步", "下一步", "取消", "保存", "名称", "账本", "图标",
                      "类型", "分类", "金额", "每日", "每周", "每月", "时间", "创建后默认开启", "启用"]:
            self.assertIn(label, old)
            self.assertIn(label, editor)
        choices = old.split("const WEEKDAY_OPTIONS = [")[1].split("]")[0]
        order = [int(i) for i in re.findall(r"value: (\d)", choices)]
        self.assertIn(f"ForEach({order}", editor)
        self.assertIn("ForEach(1...31", editor)
        self.assertIn("AVAILABLE_ICONS.map", old)
        self.assertIn("CATEGORY_ICON_GROUPS.flatMap", (root / "constants.ts").read_text())
        self.assertIn("CategoryIconTab.tabs.first?.icons", editor)
        self.assertIn("count: 6", editor)
        tabs = json.loads((ui / "Resources/CategoryIcons.json").read_text())
        names = [icon["name"] for tab in tabs for icon in tab["icons"]]
        self.assertEqual(len(set(names)), 176)
        vectors = json.loads((ui / "Resources/Lucide.json").read_text())
        self.assertFalse((set(names) | {"XCircle", "CheckCircle2", "Trash2", "Clock", "ChevronDown"}) - vectors.keys())

    def test_validation_and_edits(self):
        for label in ["请输入记录名称", "请选择普通记账本", "请选择分类", "请输入大于 0 的金额",
                      "请选择有效时间", "每周自动记录至少选择一天"]:
            self.assertIn(label, old)
            self.assertIn(label, rules)
        self.assertIn("raw.enabled !== false", normalizer)
        self.assertIn('fields["enabled"] != .bool(false)', rules)
        self.assertIn("lastRunAt: existing?.lastRunAt", old)
        self.assertIn("var result = existing ?? [:]", rules)
        self.assertNotIn('result["lastRunAt"] =', rules)
        self.assertIn("!book.tradeBook", store)
        self.assertIn('cat.text("ledgerId") == ledger, cat.text("type") == type', store)
        self.assertIn("existing.count == expected.count", store)
        self.assertIn("matches(expected)", store)
        self.assertIn("!duplicates.contains(rule.id)", rules)

    def test_foreground_and_original_fields(self):
        self.assertIn("60 * 1000", original.split("const runAutoRecords =")[1])
        self.assertIn("guard active, !runningAutomatic", state)
        self.assertIn("now.addingTimeInterval(60)", state)
        tick = state.split("func tick(now: Date)")[1]
        self.assertLess(tick.index("runAutomaticIfNeeded"), tick.index("guard online"))
        self.assertIn("!account.needsSetup", ops)
        self.assertIn("!transferring", ops)
        for key in ["ledgerId", "amount", "type", "categoryId", "date", "note", "attachments", "isDeleted"]:
            self.assertIn(key + ":", service.split("export const createAutoRecordTransaction =")[1])
            self.assertIn('"' + key + '":', ops)
        self.assertIn("existsInState || existsInDb", original)
        self.assertLess(ops.index("id: entry.id).isEmpty"), ops.index("try persist(edit"))
        self.assertLess(ops.index("try persist(edit"), ops.index('rule["lastRunAt"] ='))
        self.assertIn('LocalEdit(.settings, id: "main"', ops)
        self.assertIn('changes["categoryNotes"]', ops)
        self.assertIn("try persist(edit, dataset: dataset, now: now)", ops)
        self.assertIn("try recordEdit(edit,", (core / "Operations.swift").read_text())
        self.assertIn(r'Add \(label) \(amount)', (core / "OperationHistory.swift").read_text())
        self.assertIn("getTransactionTypeLabel(ledger, saved.type)", original)

    def test_month_end_and_limit(self):
        self.assertIn("AUTO_RECORD_CATCH_UP_LIMIT = 366", service)
        self.assertIn("output.count == 366", ops)
        self.assertIn("min(schedule.dayOfMonth, days.count)", ops)
        self.assertIn("max(item.createdAt, item.lastRunAt)", ops)
        for year, end in [(2023, 28), (2024, 29)]:
            start = datetime(year, 1, 31, 8, tzinfo=timezone.utc)
            rows = due(start, start.replace(month=3), month_day=31)
            self.assertEqual([k for k, _ in rows], [f"auto_r_{year}02{end}", f"auto_r_{year}0331"])
            self.assertEqual(len(due(start, start + timedelta(days=500))), 366)

    def test_local_day_week_and_dst(self):
        self.assertIn(r'auto_\(ruleID)_\(suffix)', ops)
        self.assertIn("calendar.timeZone = zone", ops)
        self.assertIn("calendar.component(.weekday, from: date) - 1", ops)
        start = datetime(2024, 1, 1, 8, tzinfo=timezone.utc)
        local = start.astimezone(ZoneInfo("Asia/Shanghai"))
        key, stamp = due(local, local + timedelta(days=1), 0, 30)[0]
        self.assertEqual((key, stamp), ("auto_r_20240102", start.timestamp() + 30600))
        rows = due(start, start + timedelta(days=7), weekdays={0, 1, 5})
        self.assertEqual([key for key, _ in rows], ["auto_r_20240105", "auto_r_20240107", "auto_r_20240108"])
        for month, day, hours in [(3, 9, 23), (11, 2, 25)]:
            start = datetime(2024, month, day, 7, tzinfo=ZoneInfo("America/New_York"))
            pair = due(start, start + timedelta(days=2))
            self.assertEqual(pair[1][1] - pair[0][1], hours * 3600)

    def test_replayed_dates_and_atomicity(self):
        self.assertIn("storage.transaction", ops)
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.executescript((core / "Resources/Schema.sql").read_text())
        put = "INSERT OR REPLACE INTO records VALUES ('test',?,?,?)"
        read = "SELECT collection,record_id,sealed FROM records ORDER BY 1,2"
        with db:
            db.executemany(put, [("settings", "main", b"old"), ("transactions", "auto_r_20240102", b"deleted"),
                                 ("transactions", "auto_r_20240103", b"edited")])
        original_rows = db.execute(read).fetchall()
        start = datetime(2024, 1, 1, 8, tzinfo=timezone.utc)
        keys = [k for k, _ in due(start, start + timedelta(days=3))]
        for fail_at in range(5):
            try:
                with db:
                    for key in keys:
                        if db.execute("SELECT 1 FROM records WHERE dataset='test' AND collection='transactions' "
                                      "AND record_id=?", (key,)).fetchone():
                            continue
                        writes = [("transactions", key, b"added"), ("syncQueue", "transaction:" + key, b"upsert"),
                                  ("settings", "main", b"advanced"), ("syncQueue", "settings:main", b"upsert")]
                        for i, row in enumerate(writes):
                            db.execute(put, row)
                            if i == fail_at:
                                raise InterruptedError
            except InterruptedError:
                self.assertEqual(db.execute(read).fetchall(), original_rows)
        rows = db.execute(read).fetchall()
        self.assertEqual([data for table, _, data in rows if table == "transactions"], [b"deleted", b"edited", b"added"])
        self.assertIn(("settings", "main", b"advanced"), rows)


if __name__ == "__main__":
    unittest.main(verbosity=2)
