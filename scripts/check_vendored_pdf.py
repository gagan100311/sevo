#!/usr/bin/env python3
"""Checks that the PDF engine's vendored sources (Sources/CQPDFVendored, CJPEGVendored,
CZlibVendored) are byte for byte the upstream release files. The release tarballs are
downloaded from GitHub and verified against the SHA-256 recorded here. Files written by hand
for the SwiftPM build (config headers CMake would generate, module maps) are listed and
skipped; anything else that differs or has no upstream counterpart fails the check."""
import hashlib, io, os, sys, tarfile, urllib.request

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
RELEASES = [
    # (vendored dir, tarball url, sha256, top folder in tarball, {vendored prefix: upstream prefix})
    ("Sources/CQPDFVendored",
     "https://github.com/qpdf/qpdf/releases/download/v12.4.3/qpdf-12.4.3.tar.gz",
     "c65364f01a47bdbbe3347288fcb47974138192b780827ef815fc677429733563", "qpdf-12.4.3",
     {"": ""}),
    ("Sources/CJPEGVendored",
     "https://github.com/libjpeg-turbo/libjpeg-turbo/releases/download/3.2.1/libjpeg-turbo-3.2.1.tar.gz",
     "c27ad72a68da151177929aa969ae773a2da5ac2af9ce946079314fdac8cece7f", "libjpeg-turbo-3.2.1",
     {"include/": "src/", "": ""}),
    ("Sources/CZlibVendored",
     "https://github.com/madler/zlib/releases/download/v1.3.2/zlib-1.3.2.tar.gz",
     "bb329a0a2cd0274d05519d61c667c062e06990d72e125ee2dfa8de64f0119d16", "zlib-1.3.2",
     {"include/": "", "": ""}),
]
HAND_WRITTEN = {
    "Sources/CQPDFVendored/libqpdf/qpdf/qpdf-config.h",
    "Sources/CQPDFVendored/include/module.modulemap",
    "Sources/CJPEGVendored/include/jconfig.h",
    "Sources/CJPEGVendored/src/jconfigint.h",
    "Sources/CJPEGVendored/src/jversion.h",
    "Sources/CJPEGVendored/include/module.modulemap",
    "Sources/CZlibVendored/include/module.modulemap",
}


def main():
    failures = 0
    checked = 0
    for vendored, url, sha, top, prefixes in RELEASES:
        data = urllib.request.urlopen(url, timeout=120).read()
        digest = hashlib.sha256(data).hexdigest()
        if digest != sha:
            print(f"{url}: sha256 {digest} differs from the recorded {sha}")
            failures += 1
            continue
        upstream = {}
        with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as tar:
            for member in tar.getmembers():
                if member.isfile() and member.name.startswith(top + "/"):
                    upstream[member.name[len(top) + 1:]] = tar.extractfile(member).read()
        base = os.path.join(ROOT, vendored)
        for dirpath, _, files in os.walk(base):
            for name in files:
                full = os.path.join(dirpath, name)
                rel = os.path.relpath(full, base).replace(os.sep, "/")
                repo_rel = f"{vendored}/{rel}"
                if repo_rel in HAND_WRITTEN:
                    continue
                prefix = next(p for p in sorted(prefixes, key=len, reverse=True) if rel.startswith(p))
                source = prefixes[prefix] + rel[len(prefix):]
                if source not in upstream:
                    print(f"{repo_rel}: no file {source} in {url}")
                    failures += 1
                elif open(full, "rb").read() != upstream[source]:
                    print(f"{repo_rel}: differs from {source} in {url}")
                    failures += 1
                else:
                    checked += 1
        print(f"{vendored}: checked against {url}")
    print(f"{checked} vendored files match upstream, {len(HAND_WRITTEN)} hand-written files skipped, {failures} problems")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
