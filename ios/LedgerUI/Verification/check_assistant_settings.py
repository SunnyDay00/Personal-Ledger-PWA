"""S03 source and synthetic storage checks. No credentials, Swift execution or network."""
import json
from pathlib import Path
import re
import sqlite3
import unittest

package = Path(__file__).resolve().parents[1]
root = package.parents[1]
ui = package / "Sources/LedgerUI"
core = root / "ios/LedgerCore/Sources/LedgerCore"
settings = ui / "Settings"
old = (root / "components/AISettingsView.tsx").read_text()
old_config = (root / "services/aiConfig.ts").read_text()
view = (settings / "AssistantSettingsView.swift").read_text()
guide = (settings / "AssistantGuide.swift").read_text()
model = (settings / "AssistantSettingsModel.swift").read_text()
config = (core / "AssistantSettings.swift").read_text()
transport = (core / "AccountSettings.swift").read_text()


class AssistantSettingsChecks(unittest.TestCase):
    def test_route_and_order(self):
        parent = (settings / "SettingsView.swift").read_text()
        self.assertIn('row("Sparkles", "AI 助手", "DeepSeek", .ai)', parent)
        self.assertIn("SettingsView(model: model, state: model.preferences", (ui / "LedgerShell.swift").read_text())
        self.assertIn(".ai", (ui / "Settings/SettingsView.swift").read_text().split("private var subpage:")[1].split("private func title(")[0])
        self.assertIn("AssistantSettingsView(editor: editor", parent)
        self.assertIn("safe.top + 72)", parent)
        self.assertIn("safe.bottom + 96 + 32", parent)
        self.assertRegex(view, r"provider\s+models\s+credentials\s+boundaries\s+AssistantGuide")
        controls = ["当前可用服务商", "API 地址", "选择模型", "sk-...", "测试连接", "删除 API Key", "保存、同步与数据边界"]
        for source in [old, view]:
            order = [source.index(token) for token in controls]
            self.assertEqual(order, sorted(order))
        self.assertIn("SecureField(", view)
        self.assertIn(".privacySensitive()", view)
        self.assertIn("editor.revealing = false", view)
        self.assertIn("if editor.saved", view)
        self.assertIn("disabled(!editor.canSave)", view)
        self.assertIn("disabled(!editor.canTest)", view)
        self.assertNotIn("URLSession", view + model)
        self.assertEqual((ui / "Resources/deepseek-logo.png").read_bytes(),
                         (root / "public/deepseek-logo.png").read_bytes())

    def test_model_list_and_guide(self):
        choices = re.findall(r"id: '([^']+)',\s+name: '([^']+)',\s+description: '([^']+)'", old_config)
        self.assertEqual(len(choices), 2)
        ids = re.findall(r'case \w+ = "(deepseek-v4-[^"]+)"', config)
        self.assertEqual(ids, [item[0] for item in choices])
        for _, name, descr in choices:
            self.assertIn(name, config)
            self.assertIn(descr, config)
        chapters = re.findall(r'<GuideSection icon="(\w+)" title="([^"]+)"', old)
        self.assertEqual(len(chapters), 7)
        self.assertEqual([c[1] for c in chapters], re.findall(r'case \w+ = "([^"]+)"', guide))
        self.assertEqual([c[0] for c in chapters], re.findall(r'case \.\w+: "(\w+)"', guide))
        self.assertIn('title="AI 如何查询账本" defaultOpen', old)
        self.assertIn("Set<Chapter> = [.query]", guide)
        tools = json.loads((core / "Resources/AssistantTools.json").read_text())
        for tool in tools:
            name = tool["function"]["name"]
            self.assertIn(f'"{name}"', guide)
            self.assertIn(name, old)
        for bound in ["24 条", "40,000", "2,000", "5 轮", "8 次", "50,000", "50 条"]:
            self.assertIn(bound, old)
            self.assertIn(bound, guide)
        icons = json.loads((ui / "Resources/Lucide.json").read_text())
        for icon in re.findall(r'<(?:GuideSection icon|Icon name)="(\w+)"', old):
            self.assertIn(icon, icons)

    def test_probe_is_a_read_only_model_lookup(self):
        before = (root / "services/deepseek.ts").read_text().split("async testConnection(")[1].split("async streamCompletion")[0]
        method = config.split("public func testAssistantConnection")[1]
        self.assertIn("https://api.deepseek.com", old_config)
        self.assertIn('endpoint = "https://api.deepseek.com"', config)
        self.assertIn("20_000", before)
        self.assertIn("timeoutInterval: 20", method)
        self.assertIn('method: \'GET\'', before)
        self.assertIn('request.httpMethod = "GET"', method)
        self.assertIn('endpoint + "/models"', method)
        self.assertIn('forHTTPHeaderField: "Authorization"', method)
        self.assertIn("id == choice.rawValue", method)
        self.assertIn("try await transfer(request)", method)
        self.assertNotRegex(method, r"chat/completions|httpBody|storage\.|writeValidated|authSession|\.transactions|\.aiMessages")
        self.assertIn("config.httpShouldSetCookies = false", transport)
        self.assertIn("delegate: NoImageRedirect()", transport)
        self.assertIn("probe?.cancel()", model)
        self.assertIn("self.probeID == id", model)

    def test_model_change_consent_and_deletion(self):
        save = old.split("const save = async")[1].split("const selectModel")[0]
        self.assertIn("if (!consentAt)", save)
        self.assertIn("if original.consentAt == nil", model)
        self.assertIn("guard draftID == id", model)
        self.assertIn("guard accepted else", config)
        self.assertIn("confirmation = .consent", model)
        choose = model.split("func select(")[1].split("func save(")[0]
        self.assertIn("persist(.model(model))", choose)
        self.assertNotRegex(choose, r"draft|saveKey|trimmed")
        remove = config.split("case .removeKey:")[1].split("var config:")[0]
        self.assertIn('secret = ""', remove)
        self.assertIn("consent = nil", remove)
        self.assertIn("guard try assistantConfiguration() == original", config)
        self.assertIn("try writeValidated([edit]", config)
        self.assertIn("storage.save(original.dataset, .aiConfig", config)
        self.assertNotRegex(config, r"\.aiMessages|\.aiConversations|DELETE FROM")
        self.assertNotIn('"aiConfig"', (ui / "HomeData.swift").read_text())
        self.assertIn("assistantEditor?.close()", (settings / "SettingsModel.swift").read_text())
        close = model.split("func close()")[1]
        for statement in ["stopTest()", 'draft = ""', "original = nil", "revealing = false"]:
            self.assertIn(statement, close)

    def test_settings_shape_and_stale_backup_guard(self):
        old_keys = set(re.findall(r"^\s{4}(\w+)[,:]", old_config.split("export const normalizeAiConfig")[1], re.M))
        self.assertEqual(old_keys, {"id", "provider", "apiKey", "model", "updatedAt", "dataConsentAt"})
        change = config.split("var config: Fields")[1].split("return config")[0]
        fields = set(re.findall(r'"(\w+)"\s*:', change)) | set(re.findall(r'config\["(\w+)"\]', change))
        self.assertEqual(old_keys, fields)
        self.assertIn('localTime > remoteTime', config)
        self.assertIn('localTime == remoteTime && local["apiKey"] == .string("")', config)
        for name in ["Backup.swift", "AccountSync.swift"]:
            self.assertIn("try reconcileAssistantConfiguration(", (core / name).read_text())
        allow = (core / "CloudFormat.swift").read_text().split("static let settingsKeys")[1].split("]")[0]
        self.assertIn('"aiConfig"', allow)
        self.assertNotRegex(allow, r"aiMessages|aiConversations|contextSummary")

    def test_local_transaction_rollback_on_failed_mirror(self):
        # Simulate the two encrypted-record slots with opaque marker bytes.
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.executescript((core / "Resources/Schema.sql").read_text())
        db.executemany("INSERT INTO records VALUES('fixture',?,'main',X'01')",
                       [(table,) for table in ("settings", "aiConfig", "aiMessages", "aiConversations")])
        db.commit()
        def clear():
            with db:
                db.execute("UPDATE records SET sealed=X'00' WHERE collection='settings'")
                db.execute("INSERT INTO records VALUES('fixture','syncQueue','settings:main',X'02')")
                db.execute("UPDATE records SET sealed=X'00' WHERE collection='aiConfig'")
        db.execute("CREATE TRIGGER fail BEFORE UPDATE ON records WHEN NEW.collection='aiConfig' "
                   "BEGIN SELECT RAISE(ABORT,'test'); END")
        with self.assertRaises(sqlite3.IntegrityError):
            clear()
        self.assertEqual(db.execute("SELECT COUNT(*) FROM records WHERE sealed=X'01'").fetchone()[0], 4)
        self.assertEqual(db.execute("SELECT COUNT(*) FROM records WHERE collection='syncQueue'").fetchone()[0], 0)
        db.execute("DROP TRIGGER fail")
        clear()
        state = dict(db.execute("SELECT collection,hex(sealed) FROM records"))
        self.assertEqual(state, dict(settings="00", aiConfig="00", aiMessages="01",
                                     aiConversations="01", syncQueue="02"))


if __name__ == "__main__":
    unittest.main(verbosity=2)
