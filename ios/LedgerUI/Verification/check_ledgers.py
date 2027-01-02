"""P18 source comparisons and independent fixture calculations. No iOS runtime or network."""
from collections import Counter
from decimal import Decimal
import json
from pathlib import Path
import re
import unittest

package = Path(__file__).resolve().parents[1]
root = package.parents[1]
ui = package / "Sources/LedgerUI"
core = root / "ios/LedgerCore/Sources/LedgerCore"
tests = package / "Tests/LedgerUITests"
reference = (root / "components/LedgerManageView.tsx").read_text()
context = (root / "contexts/AppContext.tsx").read_text()
constants = (root / "constants.ts").read_text()
view = (ui / "Ledgers/LedgerManagementView.swift").read_text()
card = (ui / "Ledgers/LedgerCardView.swift").read_text()
data = (ui / "Ledgers/LedgerList.swift").read_text()
model = (ui / "LedgerHomeModel.swift").read_text()
template = (core / "LedgerTemplates.swift").read_text()
storage = (core / "LedgerManagement.swift").read_text()
fixture = json.loads((tests / "Resources/HomeReview.json").read_text(), parse_float=Decimal)
icons = json.loads((ui / "Resources/Lucide.json").read_text())


class LedgerChecks(unittest.TestCase):
    def test_tab_header_and_inline_creation(self):
        self.assertIn("activeTab === 'ledgers' && <LedgerManageView", (root / "components/Layout.tsx").read_text())
        self.assertIn("case .ledgers: ledgerManagement(safe: safe)", (ui / "LedgerShell.swift").read_text())
        for original, native in [("3.5rem", "height: 56"), ("4.5rem", "safe.top + 72"),
                                 ("pb-32", ".bottom, 128"), ("space-y-4", "spacing: 16"),
                                 ('"X" : "Plus"', '"X" : "Plus"'), ("autoFocus", "focused = true"),
                                 ("!newLedgerName.trim()", "!model.ledgerDraft.canAdd")]:
            self.assertIn(original, reference)
            self.assertIn(native, view)
        labels = ["新建账本名称", "例如：家庭账本", "添加", "记账本", "买卖本", "显示货币"]
        for body in (reference.split("Search / Add Bar")[1], view.split("struct LedgerCreateForm")[1]):
            order = [body.index(item) for item in labels]
            self.assertEqual(order, sorted(order))
        self.assertLess(view.index("LedgerCreateForm("), view.index("ForEach(cards)"))
        for text in ["账本管理", "暂无账本", "BookOpen", "该操作不可恢复。"]:
            self.assertIn(text, reference)
            self.assertIn(text, view)
        self.assertNotRegex(view + card, r"\.sheet\(|CSV|ColorPicker|导出|导入")

    def test_supported_currencies_in_original_order(self):
        expected = re.findall(r"code: '([A-Z]{3})', name: '([^']+)'", constants)
        native = re.findall(r'"([A-Z]{3})": "([^"]+)"', (core / "LedgerCurrencies.swift").read_text())
        self.assertEqual(expected, native)
        self.assertEqual(len(dict(native)), 61)
        self.assertEqual(native[0], ("CNY", "人民币"))
        self.assertIn("SUPPORTED_CURRENCIES.map", reference)
        self.assertIn("ForEach(LedgerCurrencies.ordered", view)
        self.assertIn('currency = "CNY"', data)
        self.assertIn("LedgerMoney(book: display, rates: rates)", data)

    def test_category_templates_and_icons(self):
        source = constants.split("export const DEFAULT_CATEGORIES:")[1].split("export const THEME_PRESETS")[0]
        old = re.findall(r"name: '([^']+)', icon: '([^']+)', type: '([^']+)'", source)
        new = re.findall(r'\("([^"]+)", "([^"]+)", "([^"]+)"\)', template)
        self.assertEqual(old, new)
        self.assertEqual(Counter(row[2] for row in new), {"expense": 49, "income": 7, "trade": 3})
        self.assertEqual([row[0] for row in new[-3:]], ["商品", "原料", "其他"])
        missing = {row[1] for row in new} - icons.keys()
        self.assertEqual(missing, {"Cup", "Tool", "Package"})
        old_icons = (root / "components/ui/Icon.tsx").read_text()
        for name in missing:
            self.assertNotRegex(old_icons, r"\b" + name + r"\b")
        self.assertIn("if (!LucideIcon) return <HelpCircle", old_icons)
        self.assertIn('?? Self.icons["HelpCircle"]', (ui / "OriginalStyle.swift").read_text())
        self.assertFalse({"HelpCircle", "CheckCircle2", "BookOpen", "X", "Plus", "ChevronDown"} - icons.keys())

    def test_full_history_vs_trading_profit(self):
        self.assertIn("!t.isDeleted && stats[t.ledgerId]", reference)
        self.assertIn("stats.incomeTotal - stats.expenseTotal", reference)
        self.assertIn("for row in input.rows where row.isLive", data)
        self.assertIn("ids.contains(id)", data)
        self.assertIn("income - expense", data)
        self.assertNotRegex(data, r"HomeQuery|HomeProjection|\.period|\.profit")
        rows = fixture["transactions"]
        values = {}
        for book in fixture["ledgers"]:
            live = [r for r in rows if r["ledgerId"] == book["id"] and not r["isDeleted"]]
            income = [r["amount"] for r in live if r["type"] == "income"]
            expense = [r["amount"] for r in live if r["type"] == "expense"]
            values[book["id"]] = (len(income), len(expense), sum(income) - sum(expense))
            self.assertLessEqual(book["createdAt"], min(r["date"] for r in live))
        self.assertEqual(values, {"life": (1, 2, 70), "trade": (1, 1, Decimal("-74.60"))})
        for text in ["总收入", "总支出", "总卖出", "总买入", "买卖本", "记账本"]:
            self.assertIn(text, data)
        for text in ["创建于", "CheckCircle2", "共 ", " 笔", "删除账本"]:
            self.assertIn(text, reference)
            self.assertIn(text, card)

    def test_creation_and_remembering_current_ledger(self):
        original = context.split("const addLedger = async")[1].split("const resetApp")[0]
        for text in ["DEFAULT_TRADE_CATEGORIES", "DEFAULT_CATEGORIES", "db.categories.bulkPut",
                     "db.syncQueue.bulkPut", "type: 'SET_LEDGER'", "Created ledger:"]:
            self.assertIn(text, original)
        self.assertIn("themeColor: '#007AFF'", reference)
        self.assertIn('theme: "#007AFF"', storage.split("func createLedger")[1].split("private func insertLedger")[0])
        self.assertIn('"themeColor": .string(theme)', storage)
        for key in ["buyCurrency", "sellCurrency"]:
            self.assertIn('values["' + key + '"] = .string("CNY")', template)
        create = storage.split("func createLedger")[1].split("func deleteInactiveLedger")[0]
        self.assertLess(create.index("try storage.transaction"), create.index("try writeValidated"))
        self.assertLess(create.index("try writeValidated"), create.index("try remember(.ledger(id))"))
        self.assertIn("await preceding?.value", model)
        self.assertIn("newlyCreatedID ?? book?.id", model)
        self.assertIn("if tab == .ledgers, ledgerDraft != LedgerDraft() { ledgerDraft = LedgerDraft() }", model)

    def test_deletion_scope_and_protection(self):
        old = context.split("persistQueued('ledger delete'")[1].split("case 'ADD_CATEGORY'")[0]
        self.assertIn("db.transactions.where('ledgerId').equals(action.payload)", old)
        self.assertIn("t.isDeleted = true", old)
        self.assertIn("!isActive &&", reference)
        self.assertIn("e.stopPropagation()", reference)
        self.assertLess(card.index("if !active"), card.index("Button(action: remove)"))
        self.assertIn("至少保留一个账本", model)
        delete = storage.split("func deleteInactiveLedger")[1]
        for guard in ["books.count > 1", "request.id != currentID", "books.contains(request.ledger)",
                      "remembered != currentID", "request.matches(affected)"]:
            self.assertLess(delete.index(guard), delete.index("try writeValidated"))
        self.assertEqual(re.findall(r'LocalEdit\(\.(\w+)', delete), ["ledgers", "transactions"])
        self.assertIn('["isDeleted": .bool(true)]', delete)
        self.assertIn('["ledgerId"] == .string(request.id)', delete)
        self.assertIn("logOnly: .ledgers", delete)
        self.assertNotRegex(delete, r"\.remove\(|\.purge\(|DELETE FROM")
        self.assertNotRegex(view + data + card + storage + template, r"WKWebView|URLSession|https?://|CloudKit")


if __name__ == "__main__":
    unittest.main(verbosity=2)
