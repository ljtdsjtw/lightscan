"""Build the real view hierarchy without launching the app, reading input, or registering shortcuts."""
import os
import platform
import subprocess
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
out = root.parent / "扫码批量预览"
out.mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(dir=out) as temp:
    work = Path(temp)
    env = dict(os.environ, HOME=temp, SWIFT_MODULECACHE_PATH=str(work/"cache"),
               CLANG_MODULE_CACHE_PATH=str(work/"cache"))
    subprocess.run(["xcrun", "swift", root/"UITests/Probe.swift", out], cwd=work, env=env, check=True)
    source = (root / "Sources/main.swift").read_text()
    scanner = work / "Scanner.swift"
    scanner.write_bytes((root / "Sources/Scanner.swift").read_bytes())
    main = work / "main.swift"
    main.write_text(source)
    cmd = ["xcrun", "swiftc", "-target", platform.machine() + "-apple-macosx13.0", scanner, main]
    subprocess.run(cmd + ["-typecheck"], cwd=work, env=env, check=True)
    # Same-file extension can inspect the production AppKit controls.
    main.write_text(source + "\n" + (root/"UITests/Render.swift").read_text())
    subprocess.run(cmd + ["-D", "OFFLINE_UI", "-o", work/"preview"], cwd=work, env=env, check=True)
    subprocess.run([work/"preview", out], cwd=work, env=env, check=True)
