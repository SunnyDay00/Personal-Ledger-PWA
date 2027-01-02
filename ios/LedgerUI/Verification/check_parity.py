"""Offline source comparisons with 7.7.1. Does not simulate or render SwiftUI."""
import json
import re
import unittest
from pathlib import Path

package = Path(__file__).resolve().parents[1]
root = package.parents[1]
ui = package / "Sources/LedgerUI"
legacy = (root / "components/HomeView.tsx").read_text()
home = (ui / "HomeView.swift").read_text()
header = (ui / "HomeHeader.swift").read_text()
bar = (ui / "NativeBottomBar.swift").read_text()
original = (root / "ios/App/App/NativeBottomBarPlugin.swift").read_text()
shell = (ui / "LedgerShell.swift").read_text()


class Parity(unittest.TestCase):
    def test_uikit_slots_actions_and_menus_match_original(self):
        # The native view adds a draggable indicator. Keep the original four
        # navigation destinations, primary add action and secondary menu intact.
        def compact(s):
            return re.sub(r",(?=[])}])", "", re.sub(r"\s+", "", s))
        for src in (original, bar):
            for item in ["UIGlassEffect(style: .regular)", "stack.distribution = .fillEqually",
                         "[homeButton, statsButton, addSlot, ledgersButton, settingsButton]",
                         "statsButton.showsMenuAsPrimaryAction = false", "addButton.showsMenuAsPrimaryAction = true",
                         '["type": "tab", "tab": tab]', "for: .touchUpInside"]:
                self.assertIn(compact(item), compact(src))
        def between(src, start, end):
            src, start, end = map(compact, (src, start, end))
            return src[src.index(start):src.index(end, src.index(start))]
        for start, end in [("let addSlot = UIView()", "button.addAction("),
                           ("statsButton.showsMenuAsPrimaryAction", "required init?"),
                           ("configureNavigationButton(homeButton", "private func configureNavigationButton")]:
            self.assertEqual(between(original, start, end), between(bar, start, end))

    def test_native_drag(self):
        for key in ["addGestureRecognizer(pan)", "pan.cancelsTouchesInView = true",
                    "isDescendant(of: addButton)", "lens.isUserInteractionEnabled = false",
                    "case .failed, .cancelled:", "UIAccessibility.isReduceMotionEnabled",
                    "UIAccessibility.isReduceTransparencyEnabled", "if !visible { bar.cancelTracking() }"]:
            self.assertIn(key, bar)
        tracking = bar.split("func track(_ phase:")[1].split("func cancelTracking()")[0]
        preview, release = tracking.split("case .ended:")
        self.assertNotIn('"type": "tab"', preview)
        self.assertNotIn('"type": "add"', tracking)
        self.assertIn("if let choice { commit(choice.rawValue) }", release)
        self.assertIn("self?.commit(tab)", bar)
        commit = bar.split("private func commit(")[1].split("func cancelTracking()")[0]
        self.assertLess(commit.index("update(options)"), commit.index('onAction(["type": "tab"'))
        self.assertIn("choice ?? selected", release)

    def test_bar_anchors(self):
        for source, target in [
            ("widthAnchor.constraint(equalToConstant: 440)", "min(440, max(0, width - 32))"),
            ("safeAreaLayoutGuide.widthAnchor, constant: -32", "width - 32"),
            ("heightAnchor.constraint(equalToConstant: 64)", "height: 64"),
            ("hostView.bottomAnchor, constant: -24", ".padding(.bottom, 24)"),
        ]:
            self.assertIn(source, original)
            self.assertIn(target, shell)
        self.assertIn(".ignoresSafeArea(.container, edges: .bottom)", shell)
        self.assertNotIn("TabView(", shell)

    def test_home_order_and_insets(self):
        for source, target in [
            ("+3.5rem", "height: 56"), ("max-w-[120px]", "min(120,"),
            ("w-48", "width: 192"), ("w-3 h-3", 'LedgerIcon("ChevronDown", 12)'),
            ("w-5 h-5", "LedgerIcon(icon, 20)"),
        ]:
            self.assertIn(source, legacy)
            self.assertIn(target, header)
        for rem, edge in [(4.5, "top"), (6, "bottom")]:
            self.assertIn(f"env(safe-area-inset-{edge})+{rem}rem", legacy)
            self.assertIn(f"safe.{edge} + {int(rem * 16)}", home)
        for source, order in [
            (legacy, ['name="ChevronLeft"', "['week', 'month', 'year']", "grid-cols-3 gap-3",
                      "预算 {", "key: 'all'", "transactionSections.map"]),
            (home, ["periodPicker.padding", "cards.modifier(PeriodSwipe(model: model)).padding", "budgetCard(budget)", "filters.padding",
                    "ForEach(timeline.sections)"]),
            (header, ['"ChevronDown"', '"完成"', 'disc("PieChart"', 'disc("Search"', "cloud\n"]),
        ]:
            positions = [source.index(key) for key in order]
            self.assertEqual(positions, sorted(positions))

    def test_labels_and_measurements(self):
        body = (ui / "HomeDay.swift").read_text()
        batch = (ui / "HomeBatchView.swift").read_text()
        native = "\n".join(p.read_text() for p in ui.glob("*.swift"))
        for term in ["收入", "支出", "结余", "卖出", "买入", "利润", "正序", "倒序", "金额↓", "金额↑",
                     "预算超支，请注意控制开销", "暂无账单", "批量编辑", "批量删除", "修改分类", "修改日期", "修改备注"]:
            self.assertIn(term, legacy)
            self.assertIn(term, native)
        for value in ["width: 36, height: 36", ".padding(14)", 'LedgerIcon("Image", 16, stroke: 2.5)',
                      'LedgerIcon("X", 16)', "cornerRadius: 16"]:
            self.assertIn(value, body)
        self.assertIn("height: 10", home)
        self.assertIn("categories.prefix(15)", batch)
        self.assertIn("count: 5", batch)
        self.assertIn("milliseconds(2200)", home)
        self.assertIn("seconds(4)", shell)

    def test_original_icon_registry(self):
        icons = json.loads((ui / "Resources/Lucide.json").read_text())
        registry = (root / "components/ui/Icon.tsx").read_text().split("const ICONS:")[1].split("};")[0]
        self.assertEqual(set(re.findall(r"^  (\w+)(?:: \w+)?,", registry, re.M)), set(icons))
        source = (root / "constants.ts").read_text().split("export const CATEGORY_ICON_GROUPS")[1].split("export const AVAILABLE_ICONS")[0]
        names = re.findall(r"\{ name: '(\w+)', label:", source)
        self.assertEqual(len(names), 176)
        self.assertEqual(len(re.findall(r"id: '\w+', label:", source)), 13)
        self.assertFalse(set(names) - set(icons))
        self.assertFalse(set(re.findall(r'<Icon name="(\w+)"', legacy)) - set(icons))
        self.assertIn("HelpCircle", icons)
        self.assertIn("Circle", icons)

    def test_local_scope(self):
        src = "\n".join(p.read_text() for p in ui.glob("*.swift"))
        self.assertNotRegex(src, r"URLSession|WKWebView|Capacitor|https?://|CloudKit")
        self.assertIn('.iOS("26.0")', (package / "Package.swift").read_text())
        edits = (root / "ios/LedgerCore/Sources/LedgerCore/HomeEdits.swift").read_text()
        preferences = edits.split("public func remember")[1].split("public func updateExisting")[0]
        self.assertIn("storage.save(dataset, .preferences", preferences)
        self.assertNotRegex(preferences, r"syncQueue|\.settings|apply\(")


if __name__ == "__main__":
    unittest.main(verbosity=2)
