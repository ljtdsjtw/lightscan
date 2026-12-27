"""Reproduce the three-image paste on the original v1.5.0 commit in a full clone."""
import os
import platform
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PREVIOUS = "acdad77c52c3df6da706c5c77b76210868e2ba93"


def read(path):
    return subprocess.check_output(["git", "show", PREVIOUS + ":" + path], cwd=ROOT, text=True)


with tempfile.TemporaryDirectory() as d:
    work = Path(d)
    for path in ["Sources/Scanner.swift", "Tests/ImageFixtures.swift"]:
        (work / Path(path).name).write_text(read(path))
    source = read("Sources/main.swift")
    assert 'panel.allowsMultipleSelection = false' in source and 'let url = urls.first' in source
    # Redirect only the UI/pasteboard boundary. Keep the old decode path and URL handling.
    original = "        showWindow()\n        let board = NSPasteboard.general"
    assert source.count(original) == 1
    source = source.replace(original, "        let board = testBoard")
    (work / "main.swift").write_text(source + r"""
let testBoard = NSPasteboard.withUniqueName()
extension AppDelegate {
    func runTest() throws {
        makeWindow()
        let root = URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
        let urls = ["ONE","TWO","THREE"].map { value in
            let qr = ImageFixtures.symbol(value,scale:10)
            let page = ImageFixtures.canvas(512,512)
            page.draw(qr,in:CGRect(x:64,y:64,width:qr.width,height:qr.height))
            return ImageFixtures.file(page.makeImage()!,in:root,named:value,orientation:1,jpeg:false)
        }
        var copies = [String]()
        writeText = { copies.append($0); return true }
        scanImage = QRScanner.scan
        let all = try urls.map { try QRScanner.read(QRScanner.image(at:$0)) }
        precondition(all == [["ONE"],["TWO"],["THREE"]])
        precondition(testBoard.writeObjects(urls as [NSURL]))
        scanClipboard()
        let deadline = Date(timeIntervalSinceNow:10)
        while session.busy && Date()<deadline { RunLoop.main.run(until:Date(timeIntervalSinceNow:0.01)) }
        precondition(!session.busy && !window.isVisible)
        print("v1.5.0: private board, individually decoded",all.count,"batch result",session.results,"copies",copies)
        precondition(session.results == ["ONE"] && copies == ["ONE"])
    }
}
_ = NSApplication.shared
try AppDelegate().runTest()
testBoard.releaseGlobally()
""")
    env = dict(os.environ, HOME=d, CLANG_MODULE_CACHE_PATH=str(work / "cache"),
               SWIFT_MODULECACHE_PATH=str(work / "cache"))
    subprocess.run(["xcrun", "swiftc", "-D", "OFFLINE_UI", "-target", platform.machine()+"-apple-macosx13.0",
                    "Scanner.swift", "ImageFixtures.swift", "main.swift", "-o", "baseline"], cwd=d, env=env, check=True)
    subprocess.run(["./baseline"], cwd=d, env=env, check=True)
