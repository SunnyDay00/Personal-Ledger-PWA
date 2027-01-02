"""S11 parity against bundled 7.7.1 sources and synthetic SQLite cases. Does not run the Swift app."""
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
legacy = (root / "components/SettingsView.tsx").read_text()
theme = legacy.split("const renderTheme =")[1].split("const renderAbout =")[0]
layout = legacy.split("const renderLayout =")[1].split("const renderAutoRecords =")[0]
constants = (root / "constants.ts").read_text()
old_app = (root / "contexts/AppContext.tsx").read_text()
add = (root / "components/AddView.tsx").read_text()
page = (settings / "SettingsView.swift").read_text()
controls = (settings / "AppearanceSettingsView.swift").read_text()
appearance = (settings / "LedgerAppearance.swift").read_text()
model = (settings / "SettingsModel.swift").read_text()
home = (ui / "LedgerHomeModel.swift").read_text()
shell = (ui / "LedgerShell.swift").read_text()
entry = (ui / "Entry/EntryDraft.swift").read_text()
keys = {"themeMode", "customThemeColor", "keypadHeight", "categoryRows",
        "enableHaptics", "hapticStrength", "fontContrast", "enableSound"}


class AppearanceParity(unittest.TestCase):
    def test_two_original_routes_and_layout(self):
        for route, title in [("theme", "主题设置"), ("layout", "界面布局")]:
            self.assertIn(f"setPage('{route}')", legacy)
            self.assertIn("SettingsView(model: model, state: model.preferences", shell)
            self.assertIn(f".{route}", (ui / "Settings/SettingsView.swift").read_text().split("private var subpage:")[1].split("private func title(")[0])
            self.assertIn(f'case .{route}: "{title}"', page)
            self.assertIn(f"{route}Settings", controls)
        self.assertIn(".padding(.horizontal, 32)", page)
        for source in [theme, layout]:
            self.assertIn("px-4 pb-10", source)
            for title in re.findall(r'<SettingsGroup title="([^"]+)"', source):
                self.assertIn(f'group("{title}")', controls)
        self.assertIn("ForEach(LedgerAppearance.Mode.allCases", controls)
        self.assertIn("['auto', 'light', 'dark']", theme)
        self.assertIn("case auto, light, dark", appearance)
        self.assertIn("跟随系统", appearance)
        self.assertIn("state.settings.themeMode === mode", theme)
        for label in ["自动", "浅色", "深色"]:
            self.assertIn(label, theme)
            self.assertIn(label, appearance)

    def test_same_swatches_and_selection(self):
        expected = re.findall(r"#[A-F0-9]{6}", constants.split("const THEME_PRESETS = [")[1].split("];")[0])
        editor = (core / "LedgerManagement.swift").read_text().split("static let themes = [")[1].split("]")[0]
        self.assertEqual(expected, re.findall(r"#[A-F0-9]{6}", editor))
        self.assertEqual(len(set(expected)), 8)
        self.assertIn("grid-cols-6 gap-3", theme)
        self.assertIn("scale-110 ring-2 ring-offset-2", theme)
        self.assertIn("ForEach(LedgerEditor.themes", controls)
        self.assertIn("count: 6", controls)
        self.assertIn("selected ? 1.1 : 1", controls)
        self.assertIn('LedgerIcon("Check", 20)', controls)
        self.assertIn("Check", json.loads((ui / "Resources/Lucide.json").read_text()))
        self.assertIn("LedgerEditor.themes.contains(value)", appearance)

    def test_scheme_tint_and_book_fallback(self):
        self.assertIn("DEFAULT_THEME_COLOR = '#007AFF'", constants)
        self.assertIn("customThemeColor: DEFAULT_THEME_COLOR", constants)
        self.assertIn('settings["customThemeColor"] ?? .string("#007AFF")', appearance)
        self.assertIn("state.settings.customThemeColor || currentLedger.themeColor", old_app)
        self.assertIn('custom.isEmpty ? (book["themeColor"]', (ui / "HomeData.swift").read_text())
        self.assertIn('preferredColorScheme(model.themeMode == "dark"', shell)
        self.assertIn("themeMode: model.themeMode, tint: model.tint", shell)
        self.assertIn('pendingAppearance["customThemeColor"]', home)
        bar = (ui / "NativeBottomBar.swift").read_text()
        for style in [".unspecified", ".light", ".dark"]:
            self.assertIn("overrideUserInterfaceStyle = " + style, bar)
        self.assertIn("tintColor = options.tintColor", bar)
        self.assertNotIn('["themeColor":', appearance)

    def test_slider_ranges_and_entry_consumers(self):
        bounds = re.findall(r'min=\{(\d+)\}\s+max=\{(\d+)\}\s+value=\{state.settings.(\w+)\}', layout)
        self.assertEqual(bounds, [("20", "60", "keypadHeight"), ("4", "6", "categoryRows")])
        for lower, upper, key in bounds:
            self.assertIn(f"{lower}...{upper}", entry)
            self.assertIn(f'["{key}": .number(Decimal(value))]', appearance)
        for title in ["数字键盘高度", "分类每行数量"]:
            self.assertIn(title, layout)
            self.assertIn(title, controls)
        self.assertIn("step: 1", controls)
        self.assertIn("keypadHeight: 40", constants)
        self.assertIn("categoryRows: 5", constants)
        self.assertIn('minHeight: isKeypadHidden ? 0 : \'250px\'', add)
        self.assertIn("let height = max(250,", (ui / "Entry/EntryView.swift").read_text())
        self.assertIn("layout = EntryLayout(input.settings)", entry)
        self.assertIn("let input = model.entryInput", shell)
        grid = (ui / "Entry/EntryCategories.swift").read_text()
        self.assertIn("count: draft.columns", grid)
        self.assertIn("draft.highContrast", grid)
        self.assertIn("fontContrast === 'high'", add)
        self.assertEqual([max(250, 844 * pct / 100) for pct in [20, 40, 60]], [250, 337.6, 506.4])

    def test_main_preferences_and_feedback(self):
        block = page.split('group("个性化")')[1].split('group("其他")')[0]
        original = legacy.split('<SettingsGroup title="个性化">')[1].split("</SettingsGroup>")[0]
        titles = ["主题设置", "快捷方式", "震动反馈", "字体增强", "界面布局", "操作音效"]
        for text in [block, original]:
            self.assertEqual(sorted(titles, key=text.index), titles)
        self.assertIn('if enabled { hapticSlider }', block)
        self.assertIn('in: 1...3, step: 1', page)
        self.assertIn('value ? strength : 2', appearance)
        self.assertIn('guard haptics, (1...3).contains(value)', appearance)
        self.assertIn('case .sound(true): home.play(.click)', model)
        self.assertIn('HomeFeedback.vibrate', model)
        feedback = (ui / "HomeFeedback.swift").read_text()
        self.assertIn('guard appearance.haptics', feedback)
        self.assertIn('guard settings["enableSound"]?.flag != false', feedback)

    def test_setting_keys_and_serialization(self):
        patch = appearance.split("func patch(")[1]
        self.assertEqual(set(re.findall(r'"(\w+)": \.', patch)), keys)
        for key in keys:
            self.assertIn(f"'{key}'", (root / "services/settingsUtils.ts").read_text())
            self.assertIn(f'"{key}"', (core / "CloudFormat.swift").read_text())
            self.assertIn(f'"{key}"', (ui / "HomeData.swift").read_text())
        write = model.split("func changeAppearance(")[1].split("private func save(")[0]
        self.assertIn("pendingAppearance.merge(changes)", write)
        self.assertIn("queuedChanges.merge(changes)", write)
        self.assertIn("guard writing == nil", write)
        self.assertLess(write.index("self.database.apply("), write.index("await home.refresh()"))
        self.assertLess(write.index("await home.refresh()"), write.index("self.pendingAppearance = [:]"))
        self.assertNotRegex(write + controls + appearance, r'URLSession|\.ledgers|\.operationLogs|https?://')

    def test_synthetic_rapid_changes_and_rollback(self):
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.executescript((core / "Resources/Schema.sql").read_text())
        put = "INSERT OR REPLACE INTO records VALUES('local',?,?,?)"
        read = "SELECT collection,record_id,sealed FROM records ORDER BY 1,2"
        baseline = {"other": {"kept": True}, "themeMode": "auto", "defaultLedgerId": "a"}
        with db:
            db.execute(put, ("settings", "main", json.dumps(baseline).encode()))
            db.execute(put, ("ledgers", "a", b"book-color"))
        before = db.execute(read).fetchall()
        patches = [{"keypadHeight": h} for h in range(20, 61)]
        patches.extend([{"categoryRows": 4}, {"categoryRows": 6}, {"themeMode": "dark"}, {"customThemeColor": "#5856D6"}])
        final = baseline.copy()
        for change in patches:
            final.update(change)
        for stop in [0, 1, None]:
            try:
                with db:
                    writes = [("settings", "main", json.dumps(final).encode()), ("syncQueue", "settings:main", b"upsert")]
                    for i, row in enumerate(writes):
                        db.execute(put, row)
                        if i == stop:
                            raise InterruptedError
            except InterruptedError:
                self.assertEqual(db.execute(read).fetchall(), before)
        after = db.execute(read).fetchall()
        self.assertEqual(after[0], before[0])
        self.assertEqual(after[2:], [("syncQueue", "settings:main", b"upsert")])
        self.assertEqual(json.loads(after[1][2]), {**baseline, "keypadHeight": 60, "categoryRows": 6,
                                                   "themeMode": "dark", "customThemeColor": "#5856D6"})


if __name__ == "__main__":
    unittest.main(verbosity=2)
