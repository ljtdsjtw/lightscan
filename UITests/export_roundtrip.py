"""Exercise the shipping CSV/JSON encoders without launching a spreadsheet."""
import csv
import io
import json
import platform
import random
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SWIFT = r"""
import Foundation

let input = try JSONDecoder().decode([[String]].self, from: FileHandle.standardInput.readDataToEndOfFile())
var ledger = ScanLedger()
for (index, entry) in input.enumerated() {
    ledger.add(file:index+1,name:entry[0],page:index % 2 == 0 ? 12 : nil,report:.init(values:[entry[1]]))
}
ledger.add(file:input.count+1,name:"sheet.pdf",page:5,error:.empty)
ledger.add(file:input.count+2,name:"sheet.pdf",page:nil,error:.unreadable)
for (name, format) in [("rows.json",ScanLedger.Format.json), ("rows.csv",.csv)] {
    try ScanLedger.export(ledger.entries,as:format).write(to:URL(fileURLWithPath:name))
}
var program = ScanLedger()
for n in 1...24 {
    let values = n == 12 ? ["=12", "Map,\r\n\"12\""] : ["=12"]
    program.add(file:1,name:"A,\"B\".pdf",page:n,report:.init(values:values))
}
program.add(file:2,name:"test.png",page:nil,report:.init(values:["=12"],failedRegions:1,regionCount:2))
for (name, format) in [("groups.json",ScanLedger.Format.json), ("groups.csv",.csv)] {
    try ScanLedger.exportGroups(program.grouped(),as:format).write(to:URL(fileURLWithPath:name))
}
"""


def display(raw):
    raw = raw.replace("\0", "␀")
    first = raw.lstrip(" \t\r\n\xa0\u3000\ufeff")
    return "\t" + raw if first.startswith(tuple("=+-@＝＋－＠")) else raw


def main():
    names = ["同名.png", "同名.png", '纸箱, "A".png', "+1.jpg", " ＋2.jpg", "\t@team.pdf", "表\n格.png"]
    probes = ['1,"2",3', 'a\r\nb\rC\nD', '  ', '"', "0", "000102", "1e5", "2024-12-31",
              "A\0B", "🍐", "e\u0301", "é", "\n", "\t", "\ufeff=1", "x=7", "a,b,\n=x", "␀"]
    probes += [prefix + c + "12" for c in "=+-@＝＋－＠" for prefix in ["", " ", "\t", "\r\n", "\u3000"]]
    rng = random.Random(1732)
    probes.extend("".join(rng.choices('AB甲,!"\r \n\t🚀\x00', k=rng.randrange(1, 180))) for _ in range(512))
    inputs = [[names[i % len(names)], v] for i, v in enumerate(probes)]
    with tempfile.TemporaryDirectory() as d:
        tmp = Path(d)
        (tmp / "main.swift").write_text(SWIFT)
        sources = [ROOT / "Sources" / f for f in ("Scanner.swift", "FileBatch.swift")]
        subprocess.run(["xcrun", "swiftc", "-O", "-target", platform.machine()+"-apple-macosx13.0",
                        *sources, "main.swift", "-o", "emit"], cwd=d, check=True)
        subprocess.run(["./emit"], cwd=d, input=json.dumps(inputs).encode(), check=True)
        decoded = json.loads((tmp / "rows.json").read_bytes())
        encoded = (tmp / "rows.csv").read_bytes()
        groups = json.loads((tmp / "groups.json").read_bytes())
        with (tmp/"groups.csv").open(encoding="utf-8-sig", newline="") as f:
            summary = list(csv.reader(f, strict=True))
    assert [g["value"] for g in groups] == ["=12", 'Map,\r\n"12"']
    assert groups[0]["count"] == 25 and groups[0]["reviewCount"] == 1
    assert [s.get("page") for s in groups[0]["sources"]] == [*range(1, 25), None]
    assert groups[1]["sources"][0]["result"] == 13
    assert summary == [["来源", "次数", "待查次数", "内容"],
                       ['1 · A,"B".pdf · 第 1–24 页\n2 · test.png', "25", "1", "\t=12"],
                       ['1 · A,"B".pdf · 第 12 页', "1", "0", 'Map,\r\n"12"']]
    print("Grouped CSV and JSON verified for 26 occurrences, 2 values and one partial source.")
    assert encoded.startswith(b"\xef\xbb\xbf") and encoded.endswith(b"\r\n")
    assert b"\0" not in encoded
    parsed = list(csv.reader(io.StringIO(encoded.decode("utf-8-sig"), newline=""), strict=True))
    assert parsed.pop(0) == ["文件序号", "文件名", "页码", "状态", "未完成分区", "结果序号", "内容"]
    assert len(parsed) == len(decoded) == len(inputs)+2
    for i, (name, value) in enumerate(inputs, 1):
        page = 12 if i % 2 else None
        assert decoded[i-1] == dict(file=i, name=name, page=page, status="found",
                                    failedRegions=0, result=i, value=value), i
        assert parsed[i-1] == [str(i), display(name), str(page or ""), "已识别", "0", str(i), display(value)], i
    for k, (state, label, page) in enumerate([("empty", "未发现二维码", 5), ("unreadable", "无法读取", None)]):
        i = len(inputs)+k
        assert decoded[i] == dict(file=i+1, name="sheet.pdf", page=page, status=state,
                                  failedRegions=0, result=None, value=None)
        assert parsed[i] == [str(i+1), "sheet.pdf", str(page or ""), label, "0", "", ""]
    print(f"{len(parsed)} rows verified across CSV and JSON. {len(inputs)} payloads and 2 review rows.")
    print("PASS same names, page numbers, nulls, multiline quotes, formula prefixes, Unicode and NULs")


if __name__ == "__main__":
    main()
