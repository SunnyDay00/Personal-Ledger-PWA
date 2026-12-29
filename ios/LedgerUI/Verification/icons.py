"""Read the pinned Lucide vectors from the original project, without running its app.
Requires fontTools and node_modules in the reference checkout. No app runtime dependency.
"""
import json
import re
import subprocess
import sys
from pathlib import Path
from fontTools.pens.recordingPen import RecordingPen
from fontTools.svgLib.path import parse_path

package = Path(__file__).resolve().parents[1]
repo = package.parents[1]
resources = package / "Sources/LedgerUI/Resources"
registry = (repo / "components/ui/Icon.tsx").read_text().split("const ICONS:")[1].split("};")[0]
names = dict((key, alias or key) for key, alias in re.findall(r"^  (\w+)(?:: (\w+))?,", registry, re.M))
source = subprocess.check_output(["node", "-e", """
const icons = require('lucide-react')
const nodes = Object.entries(JSON.parse(process.argv[1])).map(([key, name]) =>
  [key, icons[name].render({}, null).props.children.filter(Boolean).map(x => [x.type, x.props])])
process.stdout.write(JSON.stringify(Object.fromEntries(nodes)))
""", json.dumps(names)], cwd=repo)
icons = json.loads(source)

def commands(tag, attrs):
    def n(key, default=0):
        return float(attrs.get(key, default))
    if tag == "path":
        return attrs["d"]
    if tag == "line":
        return f"M{n('x1')} {n('y1')} L{n('x2')} {n('y2')}"
    if tag in ("polygon", "polyline"):
        return "M" + attrs["points"] + ("Z" if tag == "polygon" else "")
    if tag in ("circle", "ellipse"):
        x, y = n("cx"), n("cy")
        a, b = n("rx", n("r")), n("ry", n("r"))
        return f"M{x-a} {y}a{a} {b} 0 1 0 {2*a} 0a{a} {b} 0 1 0 {-2*a} 0Z"
    assert tag == "rect"
    x, y, w, h = n("x"), n("y"), n("width"), n("height")
    a, b = min(w/2, n("rx", n("ry"))), min(h/2, n("ry", n("rx")))
    if not a or not b:
        return f"M{x} {y}h{w}v{h}h{-w}Z"
    return (f"M{x+a} {y}h{w-2*a}a{a} {b} 0 0 1 {a} {b}v{h-2*b}a{a} {b} 0 0 1 {-a} {b}"
            f"h{2*a-w}a{a} {b} 0 0 1 {-a} {-b}v{2*b-h}a{a} {b} 0 0 1 {a} {-b}Z")

def convert(tag, attrs):
    pen = RecordingPen()
    parse_path(commands(tag, attrs), pen)
    ops = {"moveTo": 0, "lineTo": 1, "qCurveTo": 2, "curveTo": 3, "closePath": 4}
    path = [[ops[op], *(round(v, 5) for pair in coords for v in pair)]
            for op, coords in pen.value if op != "endPath"]
    assert path and all(len(c) == (3, 3, 5, 7, 1)[c[0]] for c in path)
    assert attrs.get("fill") in (None, "none", "currentColor")
    return {"filled": attrs.get("fill") == "currentColor", "commands": path}

data = {name: [convert(*item) for item in items] for name, items in icons.items()}
assert len(names) == 246 and all(data.values())
result = "{\n" + ",\n".join(f'"{k}":' + json.dumps(v, separators=(",", ":")) for k, v in sorted(data.items())) + "\n}\n"
license_text = (repo / "node_modules/lucide-react/LICENSE").read_text()
for filename, value in (("Lucide.json", result), ("Lucide-LICENSE.txt", license_text)):
    if "--write" in sys.argv:
        resources.mkdir(parents=True, exist_ok=True)
        (resources / filename).write_text(value)
    else:
        assert (resources / filename).read_text() == value, filename
print(f"Lucide: {len(data)} original names and aliases, all vector commands and license checked")
