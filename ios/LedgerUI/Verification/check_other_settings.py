"""S13 source contracts, bundled history, synthetic settings and SQLite examples. Does not run Swift."""
import ast
import json
import re
import sqlite3
import unittest
from pathlib import Path

package = Path(__file__).resolve().parents[1]
root = package.parents[1]
core = root / "ios/LedgerCore/Sources/LedgerCore"
ui = package / "Sources/LedgerUI"
settings = ui / "Settings"
old = (root / "components/SettingsView.tsx").read_text()
page = (settings / "SettingsView.swift").read_text()
model = (settings / "SettingsModel.swift").read_text()
about = (settings / "AboutView.swift").read_text()
panel = (settings / "DeviceDiagnostics.swift").read_text()
device = (core / "DeviceSettings.swift").read_text()
export = (core / "JSONExport.swift").read_text()
reset = (core / "AccountSession.swift").read_text()
shell = (ui / "LedgerShell.swift").read_text()
logs = json.loads((core / "Resources/UpdateLogs.json").read_text())


def strings(text):
    return set(re.findall(r'"(\w+)"', text))


class OtherSettingsChecks(unittest.TestCase):
    def test_release_resource_matches_every_original_entry(self):
        raw = (root / "changelog.ts").read_text().split(" = ", 1)[1].strip().rstrip(";")
        quoted = re.sub(r"^(\s*)(version|date|content):", r'\1"\2":', raw, flags=re.M)
        self.assertEqual(logs, ast.literal_eval(quoted))
        self.assertEqual((len(logs), sum(len(log["content"]) for log in logs)), (42, 162))
        self.assertEqual(len({log["version"] for log in logs}), len(logs))
        self.assertIn('.copy("Resources/UpdateLogs.json")', (core.parents[1] / "Package.swift").read_text())
        self.assertIn('Bundle.module.url(forResource: "UpdateLogs"', device)
        self.assertIn("LedgerRelease.history", about)
        self.assertIn("LedgerRelease.history.map", export)

    def test_about_view_and_reset_position(self):
        self.assertIn("SettingsView(model: model, state: model.preferences", shell)
        self.assertIn(".about", (ui / "Settings/SettingsView.swift").read_text().split("private var subpage:")[1].split("private func title(")[0])
        self.assertIn('case .about: "关于"', page)
        for label in ["个人记账本", "更新日志", "Wallet"]:
            self.assertIn(label, old.split("const renderAbout =")[1])
            self.assertIn(label, about)
        for value in ['LedgerIcon("Wallet", 40)', "width: 80, height: 80", "cornerRadius: 24",
                      "release.version", "release.date", "release.content[index]"]:
            self.assertIn(value, about)
        self.assertIn("bg-red-500 text-white text-sm font-semibold", old)
        self.assertIn('Text("退出并清空本地数据").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)', page)

    def test_appstate_and_local_share(self):
        contract = (root / "types.ts").read_text().split("interface AppState {")[1].split("}")[0]
        keys = set(re.findall(r"^\s+(\w+)\??:", contract, flags=re.M))
        source = export.split("var state: Fields = [")[1].split("let encoder =")[0]
        actual = set(re.findall(r'"(\w+)": \.(?:records|object|number|string|count|bool)', source.split("if mode ==")[0]))
        actual.update(re.findall(r'state\["(\w+)"\]', source))
        self.assertEqual(actual, keys)
        self.assertIn("exportToJson(state,", old)
        self.assertIn("ledger_backup_", old)
        self.assertIn('filename("ledger_backup"', export)
        self.assertIn('suffix: "json"', export)
        for value in ["rows(.ledgers)", "rows(.transactions)", "ordered(.categoryGroups)",
                      "ordered(.categories)", "rows(.operationLogs)", "rows(.backupLogs)", "rows(.syncQueue).count",
                      "claimed.insert", "try settingsScope() == context.scope", "account.expiry"]:
            self.assertIn(value, export)
        self.assertNotRegex(export, r"\.aiMessages|\.aiConversations|\.images|\.pendingUploads|URLSession|putSettings|storage.save")
        self.assertIn("LedgerActivitySheet(file: file)", page)
        file = (settings / "BookSettingsModel.swift").read_text()
        self.assertIn(".completeFileProtection", file)
        self.assertIn("deinit { try? FileManager.default.removeItem(at: folder)", file)
        self.assertIn("await LedgerShareFile.cleanPreviousSession()", shell)

    def test_default_and_explicit_export_are_separate(self):
        self.assertIn("mode: JSONExportMode = .standard", export)
        self.assertLess(page.index("移除凭据后导出"), page.index("完整导出（含凭据）"))
        self.assertIn("state.start(.export(.standard, scope))", page)
        self.assertIn("state.confirmation = .fullExport(scope)", page)
        self.assertNotIn(".export(.complete", page)
        self.assertIn("case .fullExport(let scope): start(.export(.complete, scope))", model)
        self.assertIn("文件未加密", model)
        self.assertIn("已有商品卡密", page)
        self.assertIn("if mode == .complete, let error", export)
        self.assertIn('log.filter { ["id", "timestamp", "type", "action", "status"]', export)
        self.assertIn('if mode == .complete { ai["apiKey"]', export)
        self.assertNotIn("JSONExportMode", (core / "Backup.swift").read_text() + (core / "CloudFormat.swift").read_text())

    def test_synthetic_credentials_against_swift_settings_keys(self):
        # Apply the field sets declared by the Swift source to a synthetic snapshot.
        body = export.split("static func initialSettings(version: String) -> Fields {")[1]
        self.assertIn("var values = initialSettings(version: version)", body)
        self.assertIn('values["authMode"] = .string("guest")', body)
        defaults = set(re.findall(r'"(\w+)": \.', body.split("let extra:")[0]))
        extra = strings(body.split("let extra: Set<String> = [")[1].split("]")[0])
        private = strings(body.split("let privateKeys: Set<String> = [")[1].split("]")[0])
        allowed = (defaults | extra) - private
        ai_keys = strings(body.split("ai = ai.filter { [")[1].split("]")[0])
        fixture = {"themeMode": "dark", "categoryRows": 6, "budget": {"enabled": True},
                   "authSession": {"token": "fake-session"}, "webdavPass": "fake-password",
                   "webdavUrl": "https://example.invalid/fake-path", "webdavUser": "fake-user",
                   "cfConfig": {"apiToken": "fake-cloud"}, "unknown": "fake-secret",
                   "aiConfig": {"model": "deepseek-v4-pro", "apiKey": "fake-key", "private": "fake-private"}}
        original = json.dumps(fixture)
        projected = {k: v for k, v in fixture.items() if k in allowed}
        projected["aiConfig"] = {k: v for k, v in fixture["aiConfig"].items() if k in ai_keys}
        self.assertNotIn("fake-", json.dumps(projected))
        self.assertEqual(projected["aiConfig"], {"model": "deepseek-v4-pro"})
        self.assertEqual(projected["budget"], {"enabled": True})
        self.assertEqual(projected["categoryRows"], 6)
        self.assertEqual(json.dumps(fixture), original)
        self.assertIn("values.merge(saved)", body.split("if mode == .complete")[1])

    def test_local_debug_and_memory_only_events(self):
        self.assertIn('toggle("Terminal", "调试模式"', page)
        self.assertNotIn("vConsole", page + panel)
        self.assertIn("开启调试模式需要刷新页面生效。立即刷新？", model)
        self.assertIn('SourceRecord(id: "debugMode"', device)
        self.assertIn('settings["debugMode"] = .bool(enabled)', device)
        self.assertIn("storage.transaction", device)
        self.assertNotRegex(device, r"writeValidated|syncQueue|settingsUpdatedAt")
        self.assertIn("records.count > 100", panel)
        self.assertIn("func append(_ event: Event)", panel)
        self.assertNotRegex(panel, r"WebKit|UserDefaults|URLSession|print\(|apiKey|\.username|\.transactions|\.note|\.errorMessage")
        self.assertIn("diagnostics.stop()", model)
        self.assertIn("DiagnosticsOverlay(model:", shell)

    def test_reset_confirmation_and_scope(self):
        self.assertIn("确认要退出并清空本地数据吗？", (root / "contexts/AppContext.tsx").read_text())
        self.assertIn("state.requestReset()", page)
        self.assertIn("confirmation = .reset(scope)", model)
        self.assertIn("云端数据保留，未同步数据会丢失", model)
        self.assertIn("scope == home.input?.settingsScope", model)
        self.assertIn("logoutAndReset(matching: scope)", model)
        self.assertIn("expected != SettingsScope(identity)", reset)
        self.assertIn("DELETE FROM records WHERE dataset=?", reset)
        self.assertLess(reset.index("DELETE FROM records"), reset.index("/auth/logout"))
        self.assertIn("home.clearSession()", model)
        self.assertIn("state.confirmation = .logout", (settings / "SecurityView.swift").read_text())

    def test_sqlite_reset_interruption_and_reentry(self):
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.execute("PRAGMA foreign_keys=ON")
        db.executescript((core / "Resources/Schema.sql").read_text())
        with db:
            db.execute("INSERT INTO identity VALUES (1,'test','old',NULL)")
            for name in ["ledgers", "settings", "aiMessages", "images", "pending_uploads", "syncQueue"]:
                db.execute("INSERT INTO records VALUES ('old',?,'main',X'01')", (name,))
            db.execute("INSERT INTO attachment_parts VALUES ('old','pending_uploads','main',0,X'01')")
        switch = re.search(r'"(UPDATE identity SET active=\?.*?)"', reset).group(1)
        delete = re.search(r'"(DELETE FROM records WHERE dataset=\?)"', reset).group(1)

        def replace(fail):
            with db:
                db.execute("INSERT INTO records VALUES ('fresh','settings','main',X'02')")
                db.execute(switch, ("fresh", "old"))
                db.execute(delete, ("old",))
                if fail:
                    raise RuntimeError("simulated interruption")

        with self.assertRaises(RuntimeError):
            replace(True)
        self.assertEqual(db.execute("SELECT active FROM identity").fetchone(), ("old",))
        self.assertEqual(db.execute("SELECT count(*) FROM records").fetchone(), (6,))
        self.assertEqual(db.execute("SELECT count(*) FROM attachment_parts").fetchone(), (1,))
        replace(False)
        self.assertEqual(db.execute("SELECT active,staging FROM identity").fetchone(), ("fresh", None))
        self.assertEqual(db.execute("SELECT dataset,collection FROM records").fetchall(), [("fresh", "settings")])
        self.assertEqual(db.execute("SELECT count(*) FROM attachment_parts").fetchone(), (0,))


if __name__ == "__main__":
    unittest.main(verbosity=2)
