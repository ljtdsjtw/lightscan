"""Swift batch output read by independent JSON consumers. No system pasteboard access."""
import json
from pathlib import Path
import os
import random
import subprocess
from tempfile import TemporaryDirectory

def main():
    if not __debug__:
        raise SystemExit("Run without -O")
    text = (Path(__file__).resolve().parents[1] / "Sources/main.swift").read_text()
    start = text.index("enum BatchFormat {")
    swift = "import Foundation\n" + text[start:text.index("\n}",start)+2] + r"""
let cases = try JSONDecoder().decode([[String]].self, from: FileHandle.standardInput.readDataToEndOfFile())
let results = cases.map { [BatchFormat.lines.encode($0),BatchFormat.json.encode($0)] }
FileHandle.standardOutput.write(try JSONEncoder().encode(results))
"""
    rng = random.Random(20261226)
    special = ["\r\n","\n","\r","\t","\x00","\x0b","\x0c","\x85","\u2028","\u2029"]
    ordinary = ["e\u0301","é","小猫", " 001 ", "🌿","👩🏾‍💻", "【中文】",'"','\\',"/","https://example.invalid/路径?x=1&v=2",
                "🇨🇳", "0", "A", "A\u200d", "a\u200b", "ج", "  ", "\ufeff", ""]
    rows = [[],["only"],ordinary,[f"物品-{i:03}" for i in range(1,85)]]
    rows.extend([["start", "A"+s+"B","end"] for s in special])
    for i in range(512):
        alphabet = ordinary if i%2 == 0 else ordinary+special
        rows.append(["".join(rng.choices(alphabet,k=rng.randrange(1,12))) for _ in range(rng.randrange(2,26))])
    with TemporaryDirectory() as root:
        wd = Path(root)
        env = dict(os.environ,HOME=root,SWIFT_MODULECACHE_PATH=str(wd/"cache"),CLANG_MODULE_CACHE_PATH=str(wd/"cache"))
        env.pop("NODE_OPTIONS",None)
        (wd/"main.swift").write_text(swift)
        subprocess.run(["xcrun","swiftc","main.swift","-o","probe"],cwd=wd,env=env,check=True)
        def call(command, data):
            return json.loads(subprocess.run(command,cwd=wd,env=env,input=json.dumps(data).encode(),
                                             stdout=subprocess.PIPE,check=True).stdout)
        results=call([wd/"probe"],rows)
        assert results[:2]==[[None,None],[None,None]]
        raw = [b for a,b in results[2:]]
        assert [json.loads(x) for x in raw]==rows[2:]
        js = "const a=JSON.parse(require('fs').readFileSync(0,'utf8'));process.stdout.write(JSON.stringify(a.map(s=>JSON.parse(s))))"
        assert call(["node","-e",js],raw)==rows[2:]
        safe=0
        for values,(lines,_) in zip(rows[2:],results[2:],strict=True):
            if any(s in t for t in values for s in special):
                assert lines is None
            else:
                assert lines.split('\n')==values
                safe+=1
        print(f"{len(rows)-2} batches, {sum(map(len,rows[2:]))} values recovered in order via Python and Node JSON.")
        print(f"Plain lines allowed for {safe} batches, blocked for {len(rows)-2-safe}. Empty and single item skipped.")

if __name__=="__main__":
    main()
