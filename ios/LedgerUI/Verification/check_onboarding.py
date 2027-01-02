"""P01/P02 original component comparison and synthetic SQLite checks. No Swift, device or network."""
import json
import re
import sqlite3
import unittest
from pathlib import Path

package = Path(__file__).resolve().parents[1]
root = package.parents[1]
core = root / "ios/LedgerCore/Sources/LedgerCore"
ui = package / "Sources/LedgerUI"
old = (root / "components/OnboardingView.tsx").read_text()
auth = (root / "components/AuthPanel.tsx").read_text()
welcome = (ui / "Onboarding/OnboardingView.swift").read_text()
account = (ui / "Onboarding/AccountAndRestoreView.swift").read_text()
model = (ui / "Onboarding/OnboardingModel.swift").read_text()
setup = (core / "Onboarding.swift").read_text()
restore = (core / "FirstRunBackup.swift").read_text()
session = (core / "AccountSession.swift").read_text()
database = (core / "LedgerDatabase.swift").read_text()
tests = (package / "Tests/LedgerUITests/OnboardingTests.swift").read_text()


def ordered(text, *parts):
    start = 0
    for part in parts:
        start = text.index(part, start) + len(part)


class OnboardingChecks(unittest.TestCase):
    def test_intro_order_and_geometry(self):
        labels = ["个人记账本", "轻量、安全、可云同步的个人记账。", "创建新账本", "登录", "注册", "恢复数据", "暂不登录，本地使用"]
        intro = old.split("const renderIntro")[1].split("const renderCreate")[0]
        ordered(intro, *labels)
        ordered(welcome, *labels)
        self.assertEqual(intro.count("setMode('create')"), 2)
        self.assertEqual(welcome.count("state.show(.create)"), 2)
        for design, swift in [("pt-20", "80 : 48"), ("max-w-sm", "maxWidth: 384"), ("p-6", ".horizontal, 24"),
                              ("w-24 h-24", "width: 96, height: 96"), ("rounded-[2rem]", "cornerRadius: 32"),
                              ("gap-3", "HStack(spacing: 12)"), ("space-y-4", "VStack(spacing: 16)")]:
            self.assertIn(design, intro)
            self.assertIn(swift, welcome)
        icons = json.loads((ui / "Resources/Lucide.json").read_text())
        for name in ("Wallet", "ChevronLeft", "FileJson", "Cloud"):
            self.assertIn(f'name="{name}"', old)
            self.assertIn(f'LedgerIcon("{name}"', welcome + account)
            self.assertIn(name, icons)

    def test_new_install_requires_empty_native_store(self):
        fresh = database.split("func openNativeStore")[1].split("func reconcile")[0]
        ordered(fresh, "if try isActive()", "try currentDataset()", "return", "storage.transaction", "!isActive()",
                "SELECT staging", "SELECT record_id FROM records LIMIT 1", "try putSettings", "SET active=")
        self.assertNotIn("stageLegacyUpgrade", database)
        shell = (ui / "LedgerShell.swift").read_text()
        self.assertNotIn("page(.onboarding)", shell)
        ordered(shell, "if let state = model.onboarding", "OnboardingView(", "else if model.book", "bottomBar(")
        self.assertIn("existingBooksNeverReenterOnboarding", tests)
        launch = (package / "Tests/LedgerUITests/LaunchTests.swift").read_text()
        self.assertIn("stagingOrOrphanRecordsPreventEmptyStoreCreation", launch)

    def test_first_ledger_is_atomic(self):
        for label in ("个人生活", "创建你的第一个账本", "账本名称", "如：日常开销", "请输入账本名称", "开始使用"):
            self.assertIn(label, old)
            self.assertIn(label, welcome + model)
        self.assertIn("autoFocus", old)
        self.assertIn(".focused($naming)", welcome)
        ordered(setup, "func createFirstLedger", "storage.transaction", "requireFirstRun(scope)", "writeNewLedger(",
                'name, kind: .accounting, currency: "CNY", theme: "#007AFF"', "try completeFirstRun(dataset)")
        writer = (core / "LedgerManagement.swift").read_text().split("func writeNewLedger(")[1].split("return id")[0]
        ordered(writer, "LedgerTemplates.categories", "writeValidated", "remember(.ledger(id))")
        templates = (core / "LedgerTemplates.swift").read_text()
        self.assertEqual(len(re.findall(r'"(?:expense|income)"\)', templates)), 56)
        self.assertIn("jobs.count == 57", tests)

    def test_login_registration_and_restore_routes(self):
        form = (core / "AccountSettings.swift").read_text()
        for label in ("用户名", "密码", "至少 8 位", "注册邀请码", "由服务端管理员提供", "注册并登录",
                      "请填写用户名和密码", "密码至少 8 位", "请填写注册邀请码"):
            self.assertIn(label, auth)
            self.assertIn(label, account + form)
        self.assertIn("password.length < 8", auth)
        self.assertIn("password.utf16.count >= 8", form)
        for label in ("账号同步", "选择 .json 备份文件", "选择文件", "账号云同步", "登录账号"):
            self.assertIn(label, old)
            self.assertIn(label, account)
        self.assertIn("正在从云端恢复账本…", account)
        self.assertNotIn("正在迁移本地与旧版云端数据", account)
        ordered(account, "var restore:", "state.picking = true", "账号云同步", "state.show(.auth)")
        ordered(model, "func show(", "form = LoginForm()", "backup = nil", "screen = next")

    def test_full_pull_before_creating_ledger(self):
        login = session.split("private func signIn(")[1].split("if pull.isEmpty")[0]
        ordered(login, "requireFirstRun(setup.scope)", '"/auth/register" : "/auth/login"', "setup.migrating()",
                '"/sync/pull?since=0"', "try CloudPull(result)", "storage.transaction",
                "requireFirstRun(setup.scope)", 'settings["authSession"]', "mergeCloud(", "finishAccountSetup(")
        self.assertNotIn("/sync/push", login)
        ordered(setup, "func finishAccountSetup", "if let book = books.first", "remember(", "else {",
                "rows(.transactions)", "writeNewLedger(", "reconcile(dataset)", "completeFirstRun(dataset)")
        self.assertIn("SetupServer.Reply.existing, .empty, .unavailable, .incomplete", tests)

    def test_optional_credentials_and_new_consent(self):
        for name in ("webDAV", "aiKey"):
            self.assertIn(f"@State private var {name} = false", account)
            self.assertIn("isOn: $" + name, account)
        self.assertIn("includeWebDAV: Bool = false, includeAIKey: Bool = false", restore)
        ordered(restore, "Self.restoredPreferences(source", 'settings["backupAutoEnabled"] = .bool(false)',
                'settings["enableCloudSync"] = .bool(false)', 'settings["lastSyncVersion"] = .number(0)',
                'settings["authMode"] = .string("guest")', 'settings["authSession"] = nil', 'settings["cfConfig"] = nil')
        ordered(restore, "if includeWebDAV", 'includeAIKey ? backup.aiKey : ""', 'ai["dataConsentAt"] = nil',
                "storage.save(dataset, .aiConfig", "putSettings(settings")
        editor = (ui / "Settings/AssistantSettingsModel.swift").read_text()
        self.assertIn("trimmed != original?.key || original?.consentAt == nil", editor)
        self.assertIn("[(false, false), (true, false), (false, true), (true, true)]", tests)
        self.assertNotRegex(restore, r"URLSession|accountRequest\(|\btransfer\(|\.upload\(")

    def test_import_normalizes_and_rechecks(self):
        ordered(welcome, ".fileImporter(", "allowedContentTypes: [.json]", "state.pick(result)", ".sheet(item:")
        ordered(model, "startAccessingSecurityScopedResource()", "stopAccessingSecurityScopedResource()",
                "Data(contentsOf: url)", "prepareFirstRunBackup", "value.hasWebDAV || value.hasAIKey",
                "backup?.id == value.id", "restoreFirstRunBackup")
        ordered(restore, "CloudFormat.local", "ids.insert(id).inserted", 'bookIDs.contains(row.text("ledgerId"))',
                "func restoreFirstRunBackup", "storage.transaction", "requireFirstRun(backup.scope)",
                "storage.save(dataset, table", "reconcile(dataset)", "remember(.ledger(backup.current))",
                "queueInitialUpload", "completeFirstRun")
        self.assertIn("dismissedAndStaleBackupsCannotReplaceANewerDataset", tests)
        self.assertIn("restoreRollsBackInvalidRecordsAndAllowsRetry", tests)

    def test_storage_rollback_and_replay(self):
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.executescript((core / "Resources/Schema.sql").read_text())
        insert = "INSERT INTO records VALUES ('guest', ?, ?, ?)"
        with db:
            db.execute("INSERT INTO identity VALUES (1, 'sample', 'guest', NULL)")
            db.execute(insert, ("settings", "main", b"first"))
        # Use the actual emptiness predicates with dummy blobs in the native schema.
        predicates = re.findall(r'"(SELECT record_id FROM records WHERE dataset=\? [^"]+)"',
                                setup + (core / "AccountSync.swift").read_text())
        guards = [s for s in predicates if "syncQueue" in s or "collection IN" in s]
        self.assertEqual(len(guards), 2)
        rows = [("ledgers", "book", b"book"), ("categories", "food", b"food"),
                ("transactions", "t", b"t"), ("syncQueue", "job", b"queued")]
        with self.assertRaises(sqlite3.IntegrityError), db:
            db.execute("UPDATE records SET sealed=? WHERE collection='settings'", (b"done",))
            db.executemany(insert, rows + [rows[0]])
        self.assertEqual(db.execute("SELECT sealed FROM records").fetchall(), [(b"first",)])
        self.assertTrue(all(db.execute(s, ("guest",)).fetchone() is None for s in guards))
        with db:
            db.executemany(insert, rows)
        self.assertTrue(all(db.execute(s, ("guest",)).fetchone() for s in guards))

    def test_file_fixture_and_review_order(self):
        payload = json.loads(tests.split('#"""')[1].split('"""#')[0])
        self.assertEqual(payload["currentLedgerId"], "life")
        self.assertIn("authSession", payload["settings"])
        self.assertEqual(payload["transactions"][0]["ledger_id"], "life")
        review = (package / "Tests/LedgerUITests/HomeReview.swift").read_text().split("func testOnboardingOnDevice")[1].split("func reviewDrag")[0]
        self.assertEqual(re.findall(r'record\("(\d+)-', review), [str(i) for i in range(86, 96)])
        self.assertIn("publishShortcuts: false", review)


if __name__ == "__main__":
    unittest.main(verbosity=2)
