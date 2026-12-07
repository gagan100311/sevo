#!/usr/bin/env python3
"""Downloads the pinned PDFium build (pdfium-binaries project) into vendor/pdfium/<platform>,
checking its SHA-256. OpDocuments loads the library from there in tests; app builds copy it
into the bundle. Usage: fetch_pdfium.py [linux-x64|mac-arm64|win-x64 ...] (default: this machine)."""
import hashlib, io, os, platform, shutil, sys, tarfile, urllib.request

VERSION = "8193"  # chromium/8193, PDFium 160.0.8193.0
BASE = f"https://github.com/bblanchon/pdfium-binaries/releases/download/chromium/{VERSION}"
BUILDS = {
    "linux-x64": ("36c4e0662cd8189e43a67632dc39ed895ff80d68d51213058f17cc2d186845d3", "lib/libpdfium.so"),
    "mac-arm64": ("c300f2e27aa33b08d68ca0170491a0d99197eea932f63b817d57745d0ab22ca0", "lib/libpdfium.dylib"),
    "win-x64": ("7af887b8d1644395b5b2f536c67e58c8901e6cd5d3ae78b6d1aa94e6cb92017f", "bin/pdfium.dll"),
}
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))


def this_platform():
    system = platform.system()
    if system == "Darwin":
        return "mac-arm64"
    if system == "Windows":
        return "win-x64"
    return "linux-x64"


def fetch(name):
    sha, library = BUILDS[name]
    url = f"{BASE}/pdfium-{name}.tgz"
    data = urllib.request.urlopen(url, timeout=300).read()
    digest = hashlib.sha256(data).hexdigest()
    if digest != sha:
        sys.exit(f"{url}: sha256 {digest} differs from the pinned {sha}")
    out = os.path.join(ROOT, "vendor", "pdfium", name)
    shutil.rmtree(out, ignore_errors=True)
    os.makedirs(out)
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as tar:
        for member in tar.getmembers():
            wanted = member.name.lstrip("./")
            if member.isfile() and (wanted == library or wanted.startswith("licenses/") or wanted in ("LICENSE", "VERSION")):
                target = os.path.join(out, os.path.basename(wanted) if wanted == library else wanted)
                os.makedirs(os.path.dirname(target), exist_ok=True)
                with open(target, "wb") as f:
                    f.write(tar.extractfile(member).read())
    print(f"PDFium {VERSION} ({name}) in {os.path.relpath(out, ROOT)}")


if __name__ == "__main__":
    for name in sys.argv[1:] or [this_platform()]:
        fetch(name)
