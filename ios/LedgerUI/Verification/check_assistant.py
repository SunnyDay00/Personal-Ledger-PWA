"""Offline P19 source comparisons and independent fixture calculations. No service or Swift execution."""
import json
import re
import unittest
from datetime import date, datetime, timedelta, timezone
from decimal import Decimal
from pathlib import Path
from zoneinfo import ZoneInfo

package = Path(__file__).resolve().parents[1]
root = package.parents[1]
ui = package / "Sources/LedgerUI"
core = root / "ios/LedgerCore/Sources/LedgerCore"
tests = package / "Tests/LedgerUITests"
reference = (root / "components/AIView.tsx").read_text()
analysis = (root / "services/aiAnalytics.ts").read_text()
assistant = (root / "services/aiAssistant.ts").read_text()
suggestions = (root / "services/aiSuggestions.ts").read_text()
view = "\n".join(p.read_text() for p in (ui / "Assistant").glob("*.swift"))
query = (core / "AssistantQuery.swift").read_text()
result = (core / "AssistantResults.swift").read_text()
answer = (core / "AssistantAnswer.swift").read_text()
client = (core / "AssistantService.swift").read_text()
context = (core / "AssistantContext.swift").read_text()
prompts = (core / "AssistantPrompts.swift").read_text()
fixture = json.loads((tests / "Resources/HomeReview.json").read_text(),parse_float=Decimal)


class AssistantChecks(unittest.TestCase):
    def test_tab_lifetime_and_page_order(self):
        shell = (ui / "LedgerShell.swift").read_text()
        model = (ui / "LedgerHomeModel.swift").read_text()
        self.assertIn("if model.assistantMounted", shell)
        self.assertIn("AssistantView(model: model, chat: model.chat", shell)
        self.assertIn(".allowsHitTesting(model.showingAssistant)", shell)
        self.assertIn('onOpenSettings={() => handleTabSelect(\'settings\')}', (root / "components/Layout.tsx").read_text())
        self.assertIn("model.select(.settings)", view)
        self.assertNotIn("chat.close()", model.split("public func select(")[1].split("func selectAssistant")[0])
        self.assertIn("if !enabled && assistantMounted { chat.close() }", model)
        for original, native in [("3.75rem","safe.top + 60"), ("w-[86%]","width * 0.86"),
                                 ("5.75rem","? 8 : 92"), ("<= 72","<= 72"), ("max-w-2xl","672")]:
            self.assertIn(original,reference)
            self.assertIn(native,view)
        positions = [view.index(text) for text in ["header(history)", "timeline(width: frame.size.width)", "if chat.ready { composer }"]]
        self.assertEqual(positions,sorted(positions))

    def test_original_labels_assets_and_prompts(self):
        for label in ["AI 数据助手","打开对话记录","新对话","先配置 DeepSeek","前往 AI 设置","问问你的账本",
                      "只读查询，按需发送聚合结果或匹配明细，不会上传附件。","试试这样问","换一批推荐问题",
                      "复制回复","重新生成","查询依据","回到对话底部","你有什么问题吗？","当前离线，只能查看历史",
                      "停止生成","关闭对话记录","删除对话","清空全部对话","API Key 会保留。"]:
            self.assertIn(label,reference)
            self.assertIn(label,view)
        self.assertEqual((root/"public/deepseek-logo.png").read_bytes(), (ui/"Resources/deepseek-logo.png").read_bytes())
        icons = json.loads((ui/"Resources/Lucide.json").read_text())
        self.assertFalse(set(re.findall(r'LedgerIcon\("(\w+)"',view)) - icons.keys())
        for array in ["DEFAULT_STARTER_QUESTIONS","STARTER_QUESTION_POOL","GENERATION_FOCUS"]:
            values = re.findall("'([^']+)'",suggestions.split(array+" = [")[1].split("] as const")[0])
            order = [prompts.index('"'+item+'"') for item in values]
            self.assertEqual(order, sorted(order))
        self.assertNotRegex(view, r"URLSession|WKWebView|https?://|\.apiKey\b")

    def test_original_read_only_tool_schemas(self):
        # Parse the literal objects, not any executable TypeScript.
        definitions = analysis.split("export const AI_TOOL_DEFINITIONS = ")[1].split(" as const;")[0]
        presets = analysis.split("export const AI_DATE_PRESETS = ")[1].split(" as const;")[0]
        body = re.sub(r"(\w+): ",r'"\1": ', definitions.replace("AI_DATE_PRESETS", presets)).replace("'",'"')
        expected = json.loads(re.sub(r",\s*([\]}])",r"\1",body))
        deployed = json.loads((core/"Resources/AssistantTools.json").read_text())
        self.assertEqual(expected,deployed)
        names = [tool["function"]["name"] for tool in deployed]
        self.assertEqual(names, ["get_ledger_catalog","find_transactions","aggregate_transactions","get_trading_summary"])
        for name in names:
            self.assertIn(f'case "{name}"', query)
        self.assertNotRegex(query+result,r"storage\.(?:run|save)|URLSession|\.settings|pendingUploads|\.images")
        for key in ["tradeKeys","tradeKeyAllocations","attachments","apiKey","authSession"]:
            self.assertNotIn(key,result)
        self.assertIn('args["include_notes"] == .bool(true)',result)
        self.assertIn('!args.text("note_keyword").isEmpty',result)

    def test_dates_and_daylight_saving(self):
        for name in ["last_15_days","last_6_months","last_12_months","this_week","this_month","this_year"]:
            self.assertIn(f"'{name}'",analysis)
            self.assertIn(f'case "{name}"',query)
        la = ZoneInfo("America/Los_Angeles")
        start = datetime(2024,3,10,tzinfo=la)-timedelta(days=14)
        end = datetime(2024,3,11,tzinfo=la)
        self.assertEqual(start.date(),date(2024,2,25))
        self.assertEqual(end.timestamp()-start.timestamp(),359*3600)
        self.assertIn("firstWeekday = 2",query)
        self.assertIn("value: -14",query)
        self.assertIn("开始日期不能晚于结束日期",query)

    def test_fixture_cashflow_and_prior_cost(self):
        rows = [r for r in fixture["transactions"] if not r["isDeleted"]]
        acct = [r for r in rows if r["ledgerId"]=="life"]
        expense = sum(r["amount"] for r in acct if r["type"]=="expense")
        income = sum(r["amount"] for r in acct if r["type"]=="income")
        self.assertEqual((income,expense,income-expense),(100,30,70))
        trades = [r for r in rows if r["ledgerId"]=="trade"]
        period = [r for r in trades if datetime.fromtimestamp(r["date"]/1000,timezone.utc).date()==date(2026,10,11)]
        self.assertEqual([r["id"] for r in period],["sale"])
        sale = period[0]
        buys = {r["id"]:r for r in trades if r["tradeAction"]=="buy"}
        lot = buys[sale["tradeAllocations"][0]["buyTransactionId"]]
        self.assertEqual(sale["amount"]-Decimal(lot["amount"])/lot["tradeQuantity"],Decimal("26.40"))
        self.assertEqual(lot["tradeQuantity"]-sale["tradeQuantity"],1)
        self.assertIn("mixed && hideMixed ? .null",result)
        self.assertIn("LedgerMath.inventory(",result)
        self.assertIn("ledgerRows, ledgerID: id, from: dates.lowerBound, through: dates.upperBound",result)

    def test_budgets_followups_and_factuality(self):
        for regex in ["LEDGER_INTENT","META_INTENT","CONTEXTUAL_FOLLOW_UP","CONFIRMATION_FOLLOW_UP"]:
            pattern = assistant.split("const "+regex+"_PATTERN = /")[1].split("/")[0]
            self.assertIn(pattern,prompts)
        for original, native in [("MAX_DETAIL_ROWS = 50","min(50,"), ("MAX_BUCKETS = 100","prefix(100)"),
                                 ("MAX_VISIBLE_MESSAGES = 24","recent.count >= 24"),("MAX_CONTEXT_CHARS = 40_000","chars > 40_000"),
                                 ("MAX_TOOL_ROUNDS = 5","0..<5"),("MAX_TOOL_CALLS = 8","totalCalls <= 8"),
                                 ("MAX_TOOL_RESULT_CHARS = 50_000","serialized.utf16.count <= 50_000")]:
            self.assertIn(original,assistant+analysis)
            self.assertIn(native,answer+context+result)
        self.assertIn("本轮尚未取得任何成功的本地查询结果",answer)
        self.assertIn("明细查询结果为 0",answer)
        self.assertIn("evidence.fallback()",answer)
        prompt = (core/"Resources/AssistantPrompt.txt").read_text()
        self.assertEqual(re.findall(r"^\d+\. .*",prompt,re.M),re.findall(r"^\d+\. .*",assistant.split(chr(96)+";")[0],re.M))

    def test_consent_offline_and_transport(self):
        self.assertIn("!config.consented && !confirmed",view)
        self.assertLess(view.index("database.acceptAssistantConsent"),view.index("database.beginAssistantTurn"))
        self.assertIn("guard online, ready",view)
        self.assertIn("!needsConsent || expected.consented",client)
        self.assertIn("config.httpShouldSetCookies = false",client)
        self.assertIn("delegate: NoImageRedirect()",client)
        self.assertEqual(re.findall(r'https://[^"]+',client),["https://api.deepseek.com/chat/completions"])
        self.assertNotIn("reasoning_content",client)
        self.assertNotIn("apiKey",answer)
        self.assertNotRegex(context,r"tradeKeys|authSession|attachments")
        self.assertNotIn("client.complete",view)
        review = (tests/"HomeReview.swift").read_text()
        self.assertIn("model.syncStatus.online = false",review)
        self.assertNotIn("chat.send(",review)


if __name__ == "__main__":
    unittest.main(verbosity=2)
