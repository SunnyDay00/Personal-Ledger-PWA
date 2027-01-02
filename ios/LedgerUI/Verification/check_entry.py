"""Offline checks against the 7.7.1 sources and the local SQLite schema. No Swift runtime."""
import json
from pathlib import Path
import re
import sqlite3
import unittest
from decimal import Decimal

package = Path(__file__).resolve().parents[1]
root = package.parents[1]
ui = package / "Sources/LedgerUI"
core = root / "ios/LedgerCore/Sources/LedgerCore"
entry = ui / "Entry"
old = (root / "components/AddView.tsx").read_text()
native = "\n".join(p.read_text() for p in entry.glob("*.swift"))
storage = (core / "EntryStorage.swift").read_text()
keypad = (entry / "EntryKeypad.swift").read_text()
constants = (root / "constants.ts").read_text()


class EntryChecks(unittest.TestCase):
    def test_routes_and_order(self):
        shell = (ui / "LedgerShell.swift").read_text()
        routes = (ui / "HomeRoutes.swift").read_text()
        self.assertIn("EntryView(", shell)
        self.assertIn("case .add(let type)", routes)
        self.assertIn("case .edit(let row)", routes)
        self.assertIn("searchCovered = searchVisible", routes)
        view = " ".join((entry / "EntryView.swift").read_text().split())
        sequence = ["if draft.selected != nil { bottom(", "if !draft.photos.isEmpty { thumbnails }",
                    "EntryNote(", "TradeSummary(", "EntryKeypad("]
        indices = [view.index(item) for item in sequence]
        self.assertEqual(indices, sorted(indices))
        self.assertIn('original?["ledgerId"]?.string ?? current', native)
        self.assertIn("categoryRows || 5", old)
        self.assertIn('settings["categoryRows"]?.millis ?? 5', native)
        self.assertIn("var expanded = Set<String>()", native)
        self.assertNotRegex(native, r"WKWebView|Capacitor|URLSession|https?://|CloudKit")

    def test_keypad(self):
        self.assertIn("grid-cols-4 grid-rows-4", old)
        for digits in ("123", "456", "789"):
            self.assertIn(str(list(digits)), old)
        for short, glyph, long in [("-", "÷", "/"), ("+", "×", "*")]:
            self.assertIn(f'label="{short}" secondaryLabel="{glyph}"', old)
            self.assertIn(f"onLongPress={{() => handleKeyPress('{long}')}}", old)
        grid = keypad.split("Grid(horizontalSpacing:")[1].split(".font(")[0]
        rows = [re.sub(r"\s+", "", r.split("}")[0]) for r in grid.split("GridRow {")[1:]]
        self.assertEqual(rows, [
            'digit("1")digit("2")digit("3")operation("-","÷","/")',
            'digit("4")digit("5")digit("6")operation("+","×","*")',
            'digit("7")digit("8")digit("9")backspace',
            'digit(".")digit("0")save.gridCellColumns(2)'])
        self.assertIn("LONG_PRESS_MS = 450", old)
        self.assertIn("longPressSeconds = 0.45", keypad)
        self.assertIn("minHeight: isKeypadHidden ? 0 : '250px'", old)
        self.assertIn("max(250,", native)
        self.assertIn("keypadHeight || 40", old)
        self.assertIn('settings["keypadHeight"]?.millis ?? 40', native)

    def test_labels_icons_and_currencies(self):
        for label in ["请选择分类，选择后输入金额", "其他分类", "今天", "昨天", "明天", "完成", "保存",
                      "点击粘贴图片或备注...", "选择卖出类目", "选择买入类目", "买入后增加库存",
                      "本次买入卡密", "粘贴全部", "复制全部", "按批次选择", "自动选择", "没有可卖卡密",
                      "没有可卖的买入批次", "预计利润", "最终金额", "入账汇率", "Rates By Exchange Rate API"]:
            self.assertIn(label, old)
            self.assertIn(label, native)
        icons = json.loads((ui / "Resources/Lucide.json").read_text())
        names = set(re.findall(r'LedgerIcon\("(\w+)"', native)) | {"Minus", "Plus", "ChevronDown", "ChevronUp"}
        self.assertFalse(names - icons.keys())
        expected = re.findall(r"code: '([A-Z]{3})', name: '([^']+)'", constants)
        actual = re.findall(r'"([A-Z]{3})": "([^"]+)"', (core / "LedgerCurrencies.swift").read_text())
        self.assertEqual(len(expected), 61)
        self.assertEqual(expected, actual)

    def test_trade_contract(self):
        currency = (root / "services/currency.ts").read_text()
        fx = (core / "EntryExchange.swift").read_text()
        endpoint = re.search("FIXED_SYNC_ENDPOINT = '([^']+)'", constants)[1]
        self.assertIn(endpoint + "/exchange-rates/latest?base=CNY", fx)
        self.assertIn("/exchange-rates/latest?base=", currency)
        self.assertIn('snapshot["stale"]?.flag != true', fx)
        self.assertIn('bookedRate ?? previewRates[currency]', native)
        tx = old.split("const txData =")[1].split("if (initialTransaction?.id)")[0]
        for field in ["tradeAction", "tradeQuantity", "tradeGrossAmount", "tradeFeeRate", "tradeFeeAmount",
                      "tradeAllocations", "tradeKeys", "tradeKeyAllocations", "originalAmount", "originalGrossAmount",
                      "currencyCode", "exchangeRateToCny", "exchangeRateUpdatedAt", "exchangeRateSource"]:
            self.assertIn(field, tx)
            self.assertIn(f'fields["{field}"] =', native)
        self.assertIn("已卖出的卡密不能删除或修改", storage)
        self.assertIn("已卖出的卡密不能删除或修改", (root / "contexts/AppContext.tsx").read_text())
        self.assertIn("counts == allocations", storage)
        self.assertIn("stock.missing.isEmpty", (core / "Operations.swift").read_text())

    def test_attachment_boundaries(self):
        self.assertIn("PhotosPicker(", native)
        self.assertIn("override func paste(", native)
        self.assertIn("old.subtracting(keys) == entry.confirmedRemovals", storage)
        self.assertIn("stored == entry.original", storage)
        self.assertLess(storage.index("try writeValidated("), storage.index("for key in orphaned"))
        self.assertIn("active == account", storage)
        self.assertIn("!entries.contains(where:", storage)
        self.assertEqual(re.findall(r'httpMethod = "(\w+)"', storage), ["DELETE"])
        self.assertIn("method: 'DELETE'", (root / "services/imageService.ts").read_text())
        self.assertNotRegex(native, r"\.httpMethod|\.saveEntry\(")

    def test_orphan_sql_and_rollback(self):
        sql = re.search(r"DELETE FROM records WHERE dataset=\? AND collection IN .*", storage)[0]
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.execute("PRAGMA foreign_keys = ON")
        db.executescript((core / "Resources/Schema.sql").read_text())
        for dataset in ("active", "other"):
            for key in ("remove", "keep"):
                for table in ("images", "pending_uploads"):
                    identity = (dataset, table, key)
                    db.execute("INSERT INTO records VALUES (?,?,?,?)", identity + (b"meta",))
                    db.execute("INSERT INTO attachment_parts VALUES (?,?,?,0,?)", identity + (b"part",))
            db.execute("INSERT INTO records VALUES (?,'transactions','remove',?)", (dataset, b"tx"))
        db.commit()
        def counts():
            return tuple(db.execute(f"SELECT count(*) FROM {table}").fetchone()[0]
                         for table in ("records", "attachment_parts"))
        self.assertEqual(counts(), (10, 8))
        db.execute(sql, ("active", "remove"))
        self.assertEqual(counts(), (8, 6))
        db.rollback()
        self.assertEqual(counts(), (10, 8))
        db.execute(sql, ("active", "remove"))
        db.commit()
        self.assertEqual(counts(), (8, 6))
        self.assertEqual(db.execute("SELECT count(*) FROM records WHERE dataset='other'").fetchone()[0], 5)
        self.assertEqual(db.execute("SELECT count(*) FROM records WHERE collection='transactions'").fetchone()[0], 2)

    def test_synthetic_entry_scenes(self):
        tests = package / "Tests/LedgerUITests"
        fixture = json.loads((tests / "Resources/HomeReview.json").read_text(), parse_float=Decimal)
        rows = {row["id"]: row for row in fixture["transactions"]}
        self.assertEqual(rows["coffee"]["attachments"], ["review-icon"])
        buy, sell = rows["buy"], rows["sale"]
        self.assertEqual(buy["amount"] / buy["tradeQuantity"], 101)
        self.assertEqual(sell["tradeAllocations"], [{"buyTransactionId": buy["id"], "quantity": 1}])
        self.assertEqual(sell["tradeGrossAmount"] - sell["tradeFeeAmount"] - 101, Decimal("26.4"))
        review = (tests / "HomeReview.swift").read_text()
        self.assertEqual(re.findall(r'try await (?:self\.)?record\("(\d+)-', review), [f"{i:02d}" for i in range(1, 98)])


if __name__ == "__main__":
    unittest.main(verbosity=2)
