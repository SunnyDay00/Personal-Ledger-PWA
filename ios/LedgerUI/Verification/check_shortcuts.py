"""S12 source comparisons and synthetic SQLite examples. These tests do not execute Swift."""
import json
import re
import sqlite3
import unittest
from pathlib import Path

package = Path(__file__).resolve().parents[1]
root = package.parents[1]
core = root / "ios/LedgerCore/Sources/LedgerCore"
ui = package / "Sources/LedgerUI"
old = (root / "components/SettingsView.tsx").read_text()
layout = (root / "components/Layout.tsx").read_text()
service = (root / "services/homeQuickActions.ts").read_text()
normalize = (root / "services/settingsUtils.ts").read_text().split("const normalizeHomeQuickActions =")[1].split("};\n\n")[0]
plugin = (root / "ios/App/App/HomeQuickActionsPlugin.swift").read_text()
delegate = (root / "ios/App/App/AppDelegate.swift").read_text()
store = (core / "LedgerShortcut.swift").read_text()
page = (ui / "Settings/SettingsView.swift").read_text()
controls = (ui / "Settings/ShortcutSettingsView.swift").read_text()
state = (ui / "Settings/ShortcutModel.swift").read_text()
home = (ui / "LedgerHomeModel.swift").read_text()
shell = (ui / "LedgerShell.swift").read_text()
system = (ui / "HomeQuickAction.swift").read_text()
review = (package / "Tests/LedgerUITests/HomeReview.swift").read_text()


class ShortcutParity(unittest.TestCase):
    def test_original_entrances_and_list(self):
        self.assertIn("page === 'shortcuts' && homeQuickActions.length < 4", old)
        self.assertIn("SettingsView(model: model, state: model.preferences", shell)
        self.assertIn(".shortcuts", (ui / "Settings/SettingsView.swift").read_text().split("private var subpage:")[1].split("private func title(")[0])
        self.assertIn('row("Zap", "快捷方式"', page)
        self.assertIn("subpage == .shortcuts, let page = state.shortcuts, page.canCreate", page)
        self.assertIn("if state.canCreate", controls)
        for label in ["桌面快捷方式", "暂无快捷方式", "新建快捷方式", "账本已删除", "失效",
                      "上移快捷方式", "下移快捷方式", "删除快捷方式", "删除这个快捷方式？"]:
            self.assertIn(label, old)
            self.assertIn(label, controls + page)
        icons = re.findall(r'<Icon name="(\w+)"', old.split("const renderShortcuts =")[1].split("const renderAbout =")[0].split("\n  );")[0])
        self.assertEqual(icons, ["ChevronUp", "ChevronDown", "Trash2", "Plus"])
        for icon in icons:
            self.assertIn(f'"{icon}"', controls)
        self.assertIn("width: 32, height: 32", controls)
        self.assertIn("item.order == actions.count - 1", controls)

    def test_editor_autotitle_and_dimensions(self):
        self.assertEqual(old.count("prev.title === getQuickActionTitle"), 2)
        self.assertIn("isEmpty || title == automatic", state)
        self.assertIn("if replace { title = automatic }", state)
        self.assertIn('type = item?.type ?? "expense"', state)
        self.assertIn('book(home.currentLedgerID ?? "") ?? books.first', state)
        self.assertIn("max-w-md rounded-2xl", old)
        self.assertIn("maxWidth: 448", controls)
        self.assertIn("ZStack(alignment: .bottom)", controls)
        for text in ["编辑快捷方式", "取消", "保存", "名称", "账本", "动作", "买入", "卖出", "支出", "收入",
                     "最多只能添加 4 个快捷方式", "请先创建账本", "请选择账本"]:
            self.assertIn(text, old)
            self.assertIn(text, controls + store + state)

    def test_sort_and_cap_precede_filtering(self):
        for source in [service, normalize]:
            self.assertLess(source.index(".sort("), source.index(".slice(0, 4)"))
        self.assertIn("static let limit = 4", store)
        self.assertIn("rows.prefix(limit).enumerated()", store)
        self.assertIn("input.shortcuts.prefix(LedgerShortcut.limit).compactMap", system)
        self.assertIn("live.contains(action.ledgerID)", system)
        self.assertIn("getSortedHomeQuickActions(actions)\n    .filter", service)
        sample = [(5, "extra", "life"), (2, "a", "life"), (2, "b", "trade"), (-1, "c", "gone"), (0, "d", "life")]
        rows = sorted(sample, key=lambda r: r[0])[:4]
        self.assertEqual([r[1] for r in rows], ["c", "d", "a", "b"])
        self.assertEqual([r[1] for r in rows if r[2] in ("life", "trade")], ["d", "a", "b"])

    def test_cloud_data_fields_and_write_boundary(self):
        contract = (root / "types.ts").read_text().split("interface HomeQuickAction {")[1].split("}")[0]
        keys = re.findall(r"^\s+(\w+)\??:", contract, re.M)
        self.assertEqual(keys, ["id", "title", "ledgerId", "type", "order", "updatedAt"])
        for key in keys:
            self.assertIn(f'["{key}"] =', store)
        self.assertIn('"homeQuickActions"', (core / "CloudFormat.swift").read_text().split("private static let fields")[0])
        self.assertIn('LocalEdit(.settings, id: "main", changes: ["homeQuickActions": .records(rows)])', store)
        for token in ["try storage.transaction", "== expected", "pairs.count == values.count", "guard !book.deleted",
                      "delta == -1 || delta == 1", "rows.swapAt", "logOperations: false", "rows.count < LedgerShortcut.limit"]:
            self.assertIn(token, store)
        self.assertNotRegex(store + system, r"URLSession|UserDefaults|CREATE TABLE|WebKit|Capacitor")

    def test_original_menu_payload_and_cleanup(self):
        for token in ["home_quick_action:", "arrow.down.circle", "arrow.up.circle"]:
            self.assertIn(token, plugin)
            self.assertIn(token, system)
        for source in [plugin, system]:
            payload = source.split("shortcut.userInfo = [")[1].split("]")[0]
            self.assertEqual(re.findall(r'"(\w+)": \w+ as NSString', payload), ["id", "ledgerId", "type"])
        self.assertIn("记一笔", service)
        self.assertIn('action.title.isEmpty ? "记一笔"', system)
        self.assertIn("syncIosHomeQuickActions([], [])", (root / "contexts/AppContext.tsx").read_text())
        self.assertIn("homeMenu = []", home.split("func clearSession()")[1].split("private let feedback")[0])
        self.assertIn("homeMenu = HomeQuickAction.menu(next)", home)
        self.assertIn("UIApplication.shared.shortcutItems = menu.map", shell)
        self.assertIn("guard publishShortcuts, let menu else", shell)
        self.assertEqual(review.count("LedgerShell("), review.count("publishShortcuts: false"))

    def test_launch_and_running_callbacks(self):
        for token in ['"add_transaction"', '"home_quick_action:"', '["ledgerId"] as? String', '["type"] as? String']:
            self.assertIn(token, delegate)
            self.assertIn(token, system)
        self.assertIn("ledgerId || currentLedgerIdRef.current", layout)
        self.assertIn("pendingShortcut = request", home)
        pending = home.split("if let request = pendingShortcut")[1]
        self.assertLess(pending.index("pendingShortcut = nil"), pending.index("openShortcut(request)"))
        self.assertIn("routes.entry == nil", home)
        self.assertIn("beginEntry(request.type, ledgerID: request.ledgerID, clipboard: request.clipboard)", home)
        self.assertIn("model.entryTarget ?? current", shell)
        self.assertIn("model.handleShortcut(first.item)", review)

    def test_sqlite_reorder_and_rollback_example(self):
        # Use synthetic blobs, never application files or keys.
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.executescript((core / "Resources/Schema.sql").read_text())
        settings = {"themeMode": "auto", "homeQuickActions": [
            {"id": "a", "order": 0, "ledgerId": "life", "future": 1},
            {"id": "b", "order": 1, "ledgerId": "trade"}]}
        sql = "INSERT OR REPLACE INTO records VALUES ('test', ?, ?, ?)"
        with db:
            db.execute(sql, ("settings", "main", json.dumps(settings).encode()))
        rows = list(reversed(settings["homeQuickActions"]))
        result = dict(settings, homeQuickActions=[dict(row, order=i) for i, row in enumerate(rows)])
        with self.assertRaises(sqlite3.IntegrityError), db:
            db.execute(sql, ("settings", "main", json.dumps(result).encode()))
            db.execute(sql, ("syncQueue", "settings:main", None))
        self.assertEqual(json.loads(db.execute("SELECT sealed FROM records").fetchone()[0]), settings)
        with db:
            db.execute(sql, ("settings", "main", json.dumps(result).encode()))
            db.execute(sql, ("syncQueue", "settings:main", b"synthetic"))
        after = json.loads(db.execute("SELECT sealed FROM records WHERE collection='settings'").fetchone()[0])
        self.assertEqual(after["themeMode"], "auto")
        self.assertEqual(after["homeQuickActions"][1], dict(settings["homeQuickActions"][0], order=1))
        self.assertEqual(db.execute("SELECT count(*) FROM records").fetchone()[0], 2)


if __name__ == "__main__":
    unittest.main(verbosity=2)
