"""Offline contract checks only. Never start the app, contact a service or use a user database."""
import csv
import io
import json
from pathlib import Path
import re
import sqlite3
import unittest

package = Path(__file__).resolve().parents[1]
root = package.parents[1]
ui = package / "Sources/LedgerUI"
core = root / "ios/LedgerCore/Sources/LedgerCore"
old = (root / "components/SettingsView.tsx").read_text()
settings = (ui / "Settings/SettingsView.swift").read_text()
security = (ui / "Settings/SecurityView.swift").read_text()
events = (ui / "Settings/SettingsModel.swift").read_text()
session = (core / "AccountSession.swift").read_text()
sync = (core / "AccountSync.swift").read_text()
backup = (core / "Backup.swift").read_text()
dav = (core / "DAVTransport.swift").read_text()
codec = (core / "BackupCSV.swift").read_text()
schema = (core / "Resources/Schema.sql").read_text()


class SettingsChecks(unittest.TestCase):
    def test_root_order(self):
        legacy = old.split("const renderMainContent")[1].split("showLedgerSelect &&")[0]
        native = settings.split("private var root:")[1]
        names = re.findall(r'<SettingsGroup title="([^"]+)"', legacy)
        names.remove("退出与重置")
        self.assertEqual(names, re.findall(r'group\("([^"]+)"', native))
        pairs = re.findall(r'<SettingsItem\s+icon="(\w+)"\s+label="([^"]+)"', legacy)
        pairs.remove(("Download", "导出数据 (JSON)"))
        self.assertGreater(len(pairs), 10)
        self.assertEqual(pairs, re.findall(r'row\(\s*"(\w+)",\s*"([^"]+)"', native))
        self.assertIn("safe.top + 72 + 16", settings)
        self.assertIn("safe.bottom + 96", settings)
        self.assertIn("SettingsView(model:", (ui / "LedgerShell.swift").read_text())

    def test_form_labels_and_order(self):
        legacy = old.split("const renderSecurity")[1]
        labels = ["自动同步延时（秒）", "前台版本探测（秒）", "后台版本探测（秒）",
                  "服务器地址 (URL)", "账号 (User)", "密码 / 应用密钥", "备份提醒天数（0 表示关闭提醒）",
                  "定期自动备份", "自动备份间隔（天）"]
        for body in [legacy, security]:
            # The subtitle also contains 定期自动备份. Match the standalone control.
            locations = [re.search(r'[>"]' + re.escape(label) + r'[<"]', body).start() for label in labels]
            self.assertEqual(locations, sorted(locations))
        panel = (root / "components/AuthPanel.tsx").read_text()
        for value in ["用户名", "至少 8 位", "由服务端管理员提供", "注册并登录"]:
            self.assertIn(value, panel)
            self.assertIn(value, security)
        self.assertIn("state.confirmation = .backup(action)", security)
        self.assertIn("state.confirmation = .period(period)", security)
        self.assertIn("state.confirmation = .logout", security)

    def test_original_api_and_acknowledgment(self):
        worker = (root / "cloudflareworker/worker.js").read_text()
        for path in ["/auth/login", "/auth/register", "/auth/logout", "/auth/me", "/auth/session",
                     "/sync/version", "/sync/push", "/sync/pull", "/upload/image"]:
            self.assertIn(path, session + sync)
            self.assertIn(path, worker)
        login = session.split("private func signIn(_ form: LoginForm, setup:")[1].split("public func setLogoutPeriod")[0]
        self.assertIn("try await signIn(form, setup: nil)", session)
        self.assertIn("try await signIn(form, setup: AccountSetup(", session)
        self.assertLess(login.index("try CloudPull(result)"), login.index("try putSettings"))
        self.assertIn("if pull.isEmpty", login)
        self.assertIn("CloudFormat.confirmed(sent[", sync)
        self.assertIn("first?.value == item", sync)
        self.assertIn("acknowledged.count != sent.count", sync)
        self.assertIn("report.verifiedConflicts(in: pull)", sync)
        self.assertIn("try notePull(dataset", sync)
        self.assertNotIn("authSession", (core / "CloudFormat.swift").read_text())
        self.assertNotIn("URLSession", events)

    def test_csv_contract_and_synthetic_values(self):
        original = (root / "utils.ts").read_text().split("function transactionsToCsv")[1]
        headers = re.findall(r"'(\w+)'", original.split("const headers = [")[1].split("];")[0])
        self.assertEqual(36, len(headers))
        header = re.search(r'static let header\s*=\s*"([^"]+)"', codec)[1]
        self.assertEqual(headers, header.split(","))
        buffer = io.StringIO(newline="")
        buffer.write("\ufeff")
        writer = csv.DictWriter(buffer, fieldnames=headers)
        writer.writeheader()
        sample = dict(id="x", note='咖啡, "双份"\n第二行', isDeleted="1", originalAmount="0",
                      tradeKeys=json.dumps(["a,b", 'c"d']), attachments='["a","b"]')
        sample["Note"] = sample.pop("note")
        writer.writerow(sample)
        reader = csv.DictReader(io.StringIO(buffer.getvalue().lstrip("\ufeff"), newline=""))
        item, = reader
        self.assertEqual(sample, {k: item[k] for k in sample})
        self.assertIn("ledger_\\(ledger)_\\(year).csv", backup)
        self.assertIn('"\\u{FEFF}" + header', codec)
        self.assertIn('modern ? "dateTs" : "date"', codec)

    def test_two_way_merge_and_conditional_upload(self):
        old_context = (root / "contexts/AppContext.tsx").read_text()
        for action in ["manualBackup", "restoreFromCloud"]:
            self.assertIn("await performUpload(false)", old_context.split(f"const {action} = async")[1].split("};")[0])
        self.assertLess(backup.index("client.download()"), backup.index("try mergeBackup"))
        self.assertLess(backup.index("try mergeBackup"), backup.index("client.upload("))
        for key in ["ledgers.json", "settings.json", "cfConfig", "categoryGroups", "operationLogs"]:
            self.assertIn(key, (root / "services/sync.ts").read_text())
            self.assertIn(key, backup)
        self.assertIn('!["authMode", "authSession", "searchHistory"]', backup)
        for key in ["If-Match", "If-None-Match", "PROPFIND", "Depth", "status == 412"]:
            self.assertIn(key, dav + backup)
        self.assertNotIn('"DELETE"', dav + backup)
        self.assertIn("shouldResolveExternalEntities = false", dav)

    def test_device_reset_in_memory_only(self):
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.execute("PRAGMA foreign_keys=ON")
        db.executescript(schema)
        db.execute("INSERT INTO identity VALUES(1,'key','old',null)")
        for dataset in ("old", "other"):
            db.execute("INSERT INTO records VALUES(?,'images','id',X'00')", (dataset,))
            db.execute("INSERT INTO attachment_parts VALUES(?,'images','id',0,X'00')", (dataset,))
        db.commit()
        switch = re.search(r'"(UPDATE identity SET active=\? WHERE singleton=1 AND active=\?)"', session)[1]
        delete = re.search(r'"(DELETE FROM records WHERE dataset=\?)"', session)[1]
        for commit in [False, True]:
            db.execute(switch, ("fresh", "old"))
            db.execute(delete, ("old",))
            db.commit() if commit else db.rollback()
            self.assertEqual(db.execute("SELECT active FROM identity").fetchone()[0], "fresh" if commit else "old")
            self.assertEqual(db.execute("SELECT COUNT(*) FROM attachment_parts").fetchone()[0], 1 if commit else 2)
            self.assertEqual(db.execute("SELECT COUNT(*) FROM records WHERE dataset='other'").fetchone()[0], 1)

    def test_sync_log_and_status(self):
        legacy = (root / "components/SyncLogModal.tsx").read_text()
        log = (ui / "Settings/SyncLogView.swift").read_text()
        for key, value in re.findall(r"case '(\w+)':\s+return '([^']+)'", legacy):
            self.assertIn(f'"{key}": "{value}"', log)
        self.assertIn("logs.slice(0, 50)", legacy)
        self.assertIn("items.prefix(50)", log)
        for key in ["云端同步日志", "暂无同步记录", "MM-dd HH:mm", "全量对账", "增量保存", "无详细信息"]:
            self.assertIn(key, log)
            self.assertIn(key, legacy)
        self.assertIn("SyncIndicator(input:", settings)
        self.assertIn("SyncLogView(model:", (ui / "LedgerShell.swift").read_text())


if __name__ == "__main__":
    unittest.main(verbosity=2)
