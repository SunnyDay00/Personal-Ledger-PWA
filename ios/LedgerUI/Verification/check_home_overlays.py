"""Offline reference, fixture and boundary checks. No Swift execution, network or browser."""
from decimal import Decimal
import json
from pathlib import Path
import re
import unittest

package = Path(__file__).resolve().parents[1]
root = package.parents[1]
ui = package / "Sources/LedgerUI"
core = root / "ios/LedgerCore/Sources/LedgerCore"
resources = package / "Tests/LedgerUITests/Resources"
sample = json.loads((resources / "HomeReview.json").read_text(), parse_float=Decimal)
budget = (ui / "BudgetView.swift").read_text()
search = (ui / "SearchView.swift").read_text()
controls = (ui / "SearchControls.swift").read_text()
query = (ui / "SearchQuery.swift").read_text()
native = (ui / "LedgerShell.swift").read_text()
settings = (core / "HomeSettings.swift").read_text()
original = (root / "components/SearchModal.tsx").read_text()


class HomeOverlayChecks(unittest.TestCase):
    def test_route_ownership(self):
        for destination in ("SearchView(", "BudgetView(", "AttachmentViewer("):
            self.assertEqual(native.count(destination), 1)
        self.assertIn("model.routes.searchCovered", native)
        self.assertIn("model.routes.hidesBar", native)
        self.assertIn("model.overlay = .edit(row)", search)
        self.assertIn("model.overlay = .images(keys)", search)
        self.assertNotIn("EmptyView(", native)

    def test_budget_labels_limits_and_close(self):
        original_budget = (root / "components/BudgetModal.tsx").read_text()
        for text in ("预算设置", "开启预算功能", "在首页显示预算进度", "首页显示", "支出预算", "收入目标", "预算剩余提醒"):
            self.assertIn(text, budget)
            self.assertIn(text, original_budget)
        self.assertIn('min="50"', original_budget)
        self.assertIn('max="100"', original_budget)
        self.assertIn('step="5"', original_budget)
        self.assertIn("in: 50...100, step: 5", budget)
        self.assertIn("isMultiple(of: 5)", settings)
        self.assertEqual(original_budget.count("onClick={onClose}"), 2)
        for name in ("取消", "完成"):
            self.assertIn(f'Button("{name}", action: close)', budget)
        self.assertIn("number / money.rate", budget)
        self.assertIn("amount * rate", budget)

    def test_filter_order_and_strict_comparisons(self):
        labels = ["日期范围", "金额筛选", "账本范围", "类型", "图片", "分类", "分类组"]
        for text, prefix in ((original, ">"), (controls, 'group("')):
            offsets = [text.index(prefix + label) for label in labels]
            self.assertEqual(offsets, sorted(offsets))
        for a, b in [("t.amount > amountNum", ".gt && amount <= number"),
                     ("t.amount < amountNum", ".lt && amount >= number"),
                     ("86399999", "86_399_999"),
                     ("b.date - a.date", '($0["date"]?.millis ?? 0) > ($1["date"]?.millis ?? 0)')]:
            self.assertIn(a, original)
            self.assertIn(b, query)

    def test_history_stays_on_device(self):
        self.assertIn("650", original)
        self.assertIn("milliseconds(650)", search)
        self.assertIn("markedTextRange", controls)
        reference = (root / "services/searchHistory.ts").read_text()
        self.assertIn(".slice(0, 10)", reference)
        history = settings.split("func updateSearchHistory")[1]
        self.assertIn("prefix(10)", history)
        self.assertIn("personal-ledger-search-history", history)
        self.assertIn("storage.save(dataset, .preferences", history)
        self.assertNotRegex(history, r"apply\(|\.syncQueue|\.settings")

    def test_image_contract(self):
        source = (core / "AttachmentReader.swift").read_text()
        endpoint = re.search("FIXED_SYNC_ENDPOINT = '([^']+)'", (root / "constants.ts").read_text())[1]
        self.assertIn(endpoint + "/image/", source)
        self.assertIn("url.pathname.startsWith('/image/') && request.method === 'GET'",
                      (root / "cloudflareworker/worker.js").read_text())
        self.assertIn("fetchImageBlob", (root / "services/imageService.ts").read_text())
        self.assertEqual(re.findall(r'httpMethod = "(\w+)"', source), ["GET"])
        self.assertIn("current == session", source)
        self.assertLess(source.index("try image(key: key)"), source.index("try await load(request)"))
        self.assertNotRegex(source, r"\.pendingUploads|\.syncQueue|/upload|POST|DELETE|PUT")
        self.assertIn("completionHandler(nil)", source)

    def test_no_synthetic_data_in_app(self):
        for folder in (ui, core):
            self.assertFalse((folder / "Resources/HomeReview.json").exists())
            for path in folder.glob("*.swift"):
                self.assertNotIn("review-icon", path.read_text())
        self.assertEqual((resources / "ReviewImage.png").read_bytes(), (root / "public/icon.png").read_bytes())
        self.assertEqual(sample["settings"][0]["value"]["authMode"], "guest")
        self.assertNotRegex(str(sample), r"token|authSession|password")
        icons = json.loads((ui / "Resources/Lucide.json").read_text())
        self.assertTrue(all(c["icon"] in icons for c in sample["categories"]))
        for icon in re.findall(r'LedgerIcon\("(\w+)"', budget + controls + search + (ui / "AttachmentViewer.swift").read_text()):
            self.assertIn(icon, icons)

    def test_review_fixture_expected_totals(self):
        entries = sample["transactions"]
        money = lambda kind: sum(r["amount"] for r in entries if r["ledgerId"] == "life" and r["type"] == kind)
        self.assertEqual((money("income"), money("expense")), (100, 30))
        config = sample["settings"][0]["value"]["budget"]
        self.assertEqual(config["targets"]["month"]["expense"] - money("expense"), 5)
        buy, sale = [r for r in entries if r["ledgerId"] == "trade"]
        used = sale["tradeAllocations"][0]
        self.assertEqual(used["buyTransactionId"], buy["id"])
        cost = Decimal(buy["amount"]) / buy["tradeQuantity"] * used["quantity"]
        self.assertEqual(sale["amount"] - cost, Decimal("26.4"))
        self.assertEqual(buy["tradeQuantity"] - used["quantity"], 1)


if __name__ == "__main__":
    unittest.main(verbosity=2)
