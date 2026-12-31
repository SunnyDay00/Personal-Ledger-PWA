"""Compare the native category sources to 7.7.1 and run independent, synthetic cases.
No iOS process, compiler, user database or network is involved.
"""
import itertools
import json
import re
import sqlite3
import unittest
from pathlib import Path

package = Path(__file__).resolve().parents[1]
root = package.parents[1]
ui = package / "Sources/LedgerUI"
core = root / "ios/LedgerCore/Sources/LedgerCore"
settings = ui / "Settings"
old = (root / "components/SettingsView.tsx").read_text()
legacy_groups = (root / "services/categoryGroups.ts").read_text()
legacy_transfer = (root / "services/categoryTransfer.ts").read_text()
catalog = (core / "CategoryCatalog.swift").read_text()
store = (core / "CategoryManagement.swift").read_text()
merge = (core / "CategoryTransfer.swift").read_text()
model = (settings / "CategorySettingsModel.swift").read_text()
page = (settings / "CategorySettingsView.swift").read_text()
grid = (settings / "CategoryGrid.swift").read_text()
panels = (settings / "CategoryPanels.swift").read_text()
editor = (settings / "CategoryEditorView.swift").read_text()
fixture = json.loads((package / "Tests/LedgerUITests/Resources/HomeReview.json").read_text())


class CategoryChecks(unittest.TestCase):
    def test_scope_and_layout(self):
        original = old.split("const renderCategories =")[1].split("const renderHistory")[0]
        for label in ["分类管理仅作用于当前账本。如需管理其他账本，请先切换到对应账本。", "初始化默认分类",
                      "删除所有分类组", "检测到重复分类 - 点击清理", "暂无分组",
                      "只显示未归属分类组的分类", "当前类型的分类均已归属分类组",
                      "排序模式：按住分类卡片拖动排序", "删除模式：点击红色 × 删除，点击分类可编辑"]:
            self.assertIn(label, original)
            self.assertIn(label, page)
        self.assertIn("data.id == model.currentLedgerID", page)
        self.assertIn("var sorting = true", model)
        self.assertIn("grid-cols-4", original)
        self.assertIn("row * 4 + column - 1", grid)
        self.assertRegex(grid, r"if index < 0 \{\s*add\s*\}")
        self.assertIn("if !data.trading", page)
        self.assertIn("0.78, 680", original)
        self.assertIn("0.78, 680", panels)
        self.assertIn("state.openCategory(item)", grid)
        self.assertIn("state.ask(.remove(key))", grid)
        self.assertIn("state.submit(.move", grid)
        self.assertIn("home.preferences.start(.sync)", model)

    def test_original_icon_groups_and_resources(self):
        block = (root / "constants.ts").read_text().split("const CATEGORY_ICON_GROUPS = [")[1].split("];")[0]
        expected = []
        for key, label, body in re.findall(r"id: '([^']+)', label: '([^']+)',\s*icons: \[(.*?)\]", block, re.S):
            icons = [{"name": n, "label": l} for n, l in re.findall(r"name: '([^']+)', label: '([^']+)'", body)]
            expected.append({"id": key, "label": label, "icons": icons})
        native = json.loads((ui / "Resources/CategoryIcons.json").read_text())
        self.assertEqual(native, expected)
        ids = [icon["name"] for tab in native for icon in tab["icons"]]
        self.assertEqual((len(native), len(ids), len(set(ids))), (13, 176, 176))
        vectors = json.loads((ui / "Resources/Lucide.json").read_text())
        self.assertFalse(set(ids) - vectors.keys())
        self.assertIn('.copy("Resources/CategoryIcons.json")', (package / "Package.swift").read_text())
        self.assertIn('label: "全部"', editor)
        self.assertIn("count: 6", editor)
        self.assertIn("minHeight: 52", editor)

    def test_group_exclusivity_and_eye_toggle(self):
        self.assertIn("if (!owners.has(id))", legacy_groups)
        self.assertIn("assigned[id] == nil", catalog)
        self.assertIn("owner != state.group.id", panels)
        self.assertIn("CategoryIssue.taken", store)
        self.assertIn("categoryGroupVisibility", store)
        self.assertIn("current.hidden.contains(key)", store)
        self.assertIn("visible[group.id] != .bool(false)", (ui / "Entry/EntryDraft.swift").read_text())
        self.assertIn("owners[$0.text", catalog)
        self.assertIn("keys.map { LocalEdit(.categoryGroups", store)
        self.assertIn("分类和账目会保留", panels)
        available = {row["id"] for row in fixture["categories"] if row["ledgerId"] == "life"}
        assigned = {}
        for key, ids in [("daily", ["food", "bus", "food", "missing"]), ("after", ["bus", "goods", "work"])]:
            for category in ids:
                if category in available:
                    assigned.setdefault(category, key)
        self.assertEqual(assigned, {"food":"daily", "bus":"daily", "work":"after"})

    def test_filtered_sort_preserves_other_slots(self):
        self.assertIn("ids.has(category.id) ? reordered[index++] : category", legacy_groups)
        self.assertIn("visible.remove(at: start)", catalog)
        self.assertIn("visible.insert(moved, at: end)", catalog)
        self.assertIn('owners[item.text("id")] != nil', catalog)
        self.assertIn("return next.next() ?? item", catalog)
        for size in range(2, 8):
            entries = list(range(size))
            for flags in itertools.product((False, True), repeat=size):
                visible = [key for key in entries if flags[key]]
                for start, end in itertools.permutations(range(len(visible)), 2):
                    moved = visible.copy()
                    moved.insert(end, moved.pop(start))
                    it = iter(moved)
                    result = [next(it) if flags[i] else i for i in entries]
                    self.assertEqual(sorted(result), entries)
                    self.assertTrue(all(result[i] == i for i in entries if not flags[i]))
                    self.assertEqual(result[visible[end]], visible[start])

    def test_trade_fields_and_transfer_guards(self):
        for label in ["物品类型","普通物品","卡密","已有交易后不可切换","买入手续费 %","卖出手续费 %","买入货币","卖出货币"]:
            self.assertIn(label, old)
            self.assertIn(label, editor)
        self.assertIn("LedgerCurrencies.ordered", editor)
        self.assertIn("CategoryIssue.locked", store)
        self.assertIn("CategoryIssue.inUse", store)
        self.assertIn("source.type === target.type", legacy_transfer)
        self.assertIn("source.tradeItemType", legacy_transfer)
        self.assertIn('from.text("tradeItemType", "normal")', catalog)
        self.assertIn("targets(for: source)", merge)
        self.assertIn("CategoryIssue.duplicateKey", merge)
        self.assertIn("当前账本没有其他可转移的同类型分类，请取消后先添加目标分类。", panels)
        self.assertIn("catalog.requiresTransfer(key)", model)
        self.assertIn("current == expected", store)
        self.assertNotRegex(store + catalog + merge, r"URLSession|https?://|CREATE TABLE|ALTER TABLE")

    def test_merge_policy_and_unrelated_ledgers(self):
        self.assertIn("aValid !== bValid", old)
        self.assertIn("if localA != localB", merge)
        self.assertIn("return a.updated > b.updated", merge)
        self.assertIn("!foreign.contains", merge)
        self.assertIn("existing + incoming", merge)
        self.assertIn("combined.prefix(10)", merge)
        self.assertIn('rules[index].text("ledgerId") == id', merge)
        self.assertIn('transactions where row.text("ledgerId") == id', merge)
        self.assertIn('assigned[target]', merge)
        self.assertNotRegex(merge, r'"(?:amount|date|attachments|tradeAllocations)"\s*:')
        self.assertLess(store.index("try storage.transaction"), store.index("try writeValidated"))
        self.assertLess(store.index("try writeValidated"), store.index("try recordCategoryChange"))

    def test_transfer_and_sqlite_failure_at_each_write(self):
        # Use the project's actual table definitions, with synthetic JSON as opaque test payloads.
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.executescript((core / "Resources/Schema.sql").read_text())
        def put(table, key, value):
            db.execute("INSERT OR REPLACE INTO records VALUES('test',?,?,?)",
                       (table,key,json.dumps(value,sort_keys=True).encode()))
        def snapshot():
            return {(table,key): json.loads(blob) for table,key,blob in
                    db.execute("SELECT collection,record_id,sealed FROM records")}
        with db:
            for table in ["ledgers","categories","categoryGroups","transactions"]:
                for row in fixture[table]:
                    put(table,row["id"],row)
            put("settings","main",{"autoRecords":[{"categoryId":"food","ledgerId":"life"}],
                                   "categoryNotes":{"bus":["通勤"],"food":["咖啡","通勤"]}})
            put("images","review-icon",{"blob":"unchanged"})
        old_rows = snapshot()
        updated = [
            ("transactions","coffee",dict(old_rows["transactions","coffee"],categoryId="bus")),
            ("categoryGroups","daily",dict(old_rows["categoryGroups","daily"],categoryIds=["bus"])),
            ("settings","main",{"autoRecords":[{"categoryId":"bus","ledgerId":"life"}],
                               "categoryNotes":{"bus":["通勤","咖啡"]}}),
            ("categories","food",dict(old_rows["categories","food"],isDeleted=True))]
        operations = updated + [("syncQueue",key,{"operation":"delete" if row.get("isDeleted") else "upsert"})
                                for _,key,row in updated] + [("operationLogs","transfer",{"count":1})]
        for stop in range(len(operations)):
            with self.assertRaises(sqlite3.IntegrityError), db:
                for index, change in enumerate(operations):
                    put(*change)
                    if index == stop:
                        db.execute("INSERT INTO records VALUES('test','categories','food',X'00')")
            self.assertEqual(snapshot(), old_rows)
        with db:
            for change in operations:
                put(*change)
        saved = snapshot()
        self.assertEqual(saved["syncQueue","food"]["operation"],"delete")
        for key in ("amount","date","attachments","note"):
            self.assertEqual(saved["transactions","coffee"][key],old_rows["transactions","coffee"][key])
        for key in [("images","review-icon"),("transactions","sale"),("transactions","buy")]:
            self.assertEqual(saved[key], old_rows[key])


if __name__ == "__main__":
    unittest.main(verbosity=2)
