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
security = (settings / "SecurityView.swift").read_text()
device = (core / "DeviceSettings.swift").read_text()
reset = (core / "AccountSession.swift").read_text()
shell = (ui / "LedgerShell.swift").read_text()
logs = json.loads((core / "Resources/UpdateLogs.json").read_text())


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

    def test_about_view(self):
        self.assertIn("SettingsView(model: model, state: model.preferences", shell)
        self.assertIn(".about", (ui / "Settings/SettingsView.swift").read_text().split("private var subpage:")[1].split("private func title(")[0])
        self.assertIn('case .about: "关于"', page)
        for label in ["个人记账本", "更新日志", "Wallet"]:
            self.assertIn(label, old.split("const renderAbout =")[1])
            self.assertIn(label, about)
        for value in ['LedgerIcon("Wallet", 40)', "width: 80, height: 80", "cornerRadius: 24",
                      "release.version", "release.date", "release.content[index]"]:
            self.assertIn(value, about)

    def test_only_about_remains_and_csv_and_restore_survive(self):
        self.assertIn('row("Info", "关于", "", .about)', page)
        for label in ["退出与重置", "退出并清空本地数据", "导出数据", "调试模式", "完整导出"]:
            self.assertNotIn(label, page + model)
        self.assertNotRegex(page + model + shell + device, r"debugMode|DiagnosticsOverlay|requestReset|fullExport|exportJSON")
        self.assertFalse((settings / "DeviceDiagnostics.swift").exists())
        self.assertFalse((core / "JSONExport.swift").exists())
        self.assertIn("导出 CSV", (settings / "BookSettingsView.swift").read_text())
        self.assertIn("Self.restoredPreferences(source", (core / "FirstRunBackup.swift").read_text())
        self.assertIn("await LedgerShareFile.cleanPreviousSession()", shell)

    def test_maintenance_cannot_toggle_buttons(self):
        self.assertIn("var busy: Bool { job != nil }", model)
        self.assertNotIn("validating", model + page + security)
        self.assertIn(".disabled(state.job != nil)", security)
        self.assertIn(".disabled(state.original == nil || state.job != nil)", security)
        self.assertIn("await preceding.value", model)
        self.assertIn("current == generation", model.split("await preceding.value")[1].split("switch action")[0])
        self.assertNotIn("job =", model.split("private func performMaintenance")[1])

    def test_account_logout_stays_scoped(self):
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
