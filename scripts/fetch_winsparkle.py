#!/usr/bin/env python3
"""Downloads the pinned WinSparkle release (the Windows updater, MIT) into vendor/winsparkle,
checking its SHA-256: <arch>/WinSparkle.dll for x64 and arm64, include/ and the licence files.
build.ps1 copies the DLL next to Sevo.exe. Usage: fetch_winsparkle.py"""
import hashlib, io, os, shutil, sys, urllib.request, zipfile

VERSION = "0.9.4"
SHA256 = "6037df37fc263bd1650a1c4949681a9d40ffe991d01f35892a406cb5d103c976"
URL = f"https://github.com/vslavik/winsparkle/releases/download/v{VERSION}/WinSparkle-{VERSION}.zip"
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
# Archive path (after the top folder) -> path under vendor/winsparkle.
WANTED = {
    "x64/Release/WinSparkle.dll": "x64/WinSparkle.dll",
    "ARM64/Release/WinSparkle.dll": "arm64/WinSparkle.dll",
    "include/winsparkle.h": "include/winsparkle.h",
    "include/winsparkle-version.h": "include/winsparkle-version.h",
    "COPYING": "COPYING",
    "COPYING.expat": "COPYING.expat",
}


def main():
    data = urllib.request.urlopen(URL, timeout=300).read()
    digest = hashlib.sha256(data).hexdigest()
    if digest != SHA256:
        sys.exit(f"{URL}: sha256 {digest} differs from the pinned {SHA256}")
    out = os.path.join(ROOT, "vendor", "winsparkle")
    shutil.rmtree(out, ignore_errors=True)
    found = set()
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        for info in archive.infolist():
            top, _, rest = info.filename.partition("/")
            if top != f"WinSparkle-{VERSION}" or rest not in WANTED:
                continue
            target = os.path.join(out, WANTED[rest])
            os.makedirs(os.path.dirname(target), exist_ok=True)
            with open(target, "wb") as f:
                f.write(archive.read(info))
            found.add(rest)
    missing = sorted(set(WANTED) - found)
    if missing:
        sys.exit(f"WinSparkle {VERSION}: archive lacks {', '.join(missing)}")
    with open(os.path.join(out, "VERSION"), "w") as f:
        f.write(VERSION + "\n")
    print(f"WinSparkle {VERSION} in {os.path.relpath(out, ROOT)}")


if __name__ == "__main__":
    main()
