"""Check the actual Xcode result, including screenshot coverage. No mock image generation."""
import json
from pathlib import Path
import re
import sys


def expected_cases(root):
    tests = sorted(root.glob('Ledger*/Tests/*/*.swift'))
    swift = sum(len(re.findall(r'^\s*@Test\b', p.read_text(), re.M)) for p in tests)
    source = (root / "LedgerUI/Tests/LedgerUITests/HomeReview.swift").read_text()
    hosted = len(re.findall(r'@MainActor func test\w+\(', source))
    labels = re.findall(r'try await (?:self\.)?record\("(\d+-[^"]+)"', source)
    if [int(s.split("-")[0]) for s in labels] != list(range(1, 98)):
        raise ValueError("验收场景编号不连续")
    gestures = (root / "Verification/UITests/BottomBarUITests.swift").read_text()
    ui = len(re.findall(r'@MainActor func test\w+\(', gestures))
    if ui == 0:
        raise ValueError("缺少底栏手势测试")
    return swift + hosted + ui, labels


def validate(out):
    minimum, labels = expected_cases(Path(__file__).resolve().parents[1])
    summary = json.loads((out / "summary.json").read_text())
    passed = summary.get("passedTests", 0)
    if (summary.get("result") != "Passed" or passed < minimum or
            any(summary.get(k, 0) for k in ("failedTests", "skippedTests", "expectedFailures"))):
        raise ValueError(f"测试未通过或有项目被跳过，成功 {passed}，要求至少 {minimum}")
    folder = out / "attachments"
    manifest = json.loads((folder / "manifest.json").read_text())
    entries = [entry for case in manifest for entry in case.get("attachments", [])]
    images = {}
    for entry in entries:
        title = entry.get("suggestedHumanReadableName", "")
        match = re.match(r"(\d\d)-", title)
        if not match:
            continue
        number = int(match.group(1))
        if number in images:
            raise ValueError(f"场景重复 {number}")
        file = folder / entry["exportedFileName"]
        if file.resolve().parent != folder.resolve():
            raise ValueError("附件不在结果目录内")
        with file.open("rb") as stream:
            if stream.read(8) != b"\x89PNG\r\n\x1a\n":
                raise ValueError(f"不是原始 PNG 截图 {title}")
        images[number] = file
    missing = [label for i, label in enumerate(labels, 1) if i not in images]
    if missing:
        raise ValueError(f"缺少截图 {missing}")
    print(f"Xcode 通过 {passed} 项测试，取得 {len(labels)} 张系统渲染截图")


if __name__ == "__main__":
    validate(Path(sys.argv[1]))
