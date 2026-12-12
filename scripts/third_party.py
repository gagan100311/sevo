#!/usr/bin/env python3
"""Third-party licence registry: check it and generate THIRD_PARTY_NOTICES.md.

  python3 -I scripts/third_party.py .           # regenerate THIRD_PARTY_NOTICES.md
  python3 -I scripts/third_party.py --check .   # CI: fail on unrecorded deps or stale notices

The registry is third_party/components.json. The check finds dependencies in:
  - every Package.resolved (SwiftPM pins) and every `.package(url:)` in Package.swift
  - `.binaryTarget(url:)` release downloads in Package.swift (e.g. llama.cpp)
  - `<PackageReference>` in every *.csproj and Directory.Packages.props
  - catalogue/models.v0.json (models the app offers to download)
Each must have a registry entry with the same version (models: same licence), an
allowed licence, and its licence/notice files present. Standard library only.
"""
import json
import os
import re
import sys

SKIP_DIRS = {".git", ".build", ".build-xcode", "build", "out", "bin", "obj", "node_modules", ".swiftpm"}
NOTICES = "THIRD_PARTY_NOTICES.md"
GROUPS = [
    ("mac-app", "Shipped in the Mac app"),
    ("windows-app", "Shipped in the Windows app"),
    ("model-download", "Models the app downloads on request (not shipped)"),
    ("build-only", "Build tools (not shipped)"),
]


def walk(root, names=None, suffix=None):
    for d, dirs, files in os.walk(root):
        dirs[:] = sorted(x for x in dirs if x not in SKIP_DIRS)
        for f in sorted(files):
            if (names and f in names) or (suffix and f.endswith(suffix)):
                yield os.path.join(d, f)


def rel(root, p):
    return os.path.relpath(p, root)


def find_deps(root):
    """Returns a list of (kind, key, version, where)."""
    deps = []
    for p in walk(root, names={"Package.resolved"}):
        data = json.load(open(p))
        pins = data.get("pins") or data.get("object", {}).get("pins", [])
        for pin in pins:
            ident = (pin.get("identity") or pin.get("package", "")).lower()
            state = pin.get("state", {})
            deps.append(("spm", ident, state.get("version") or state.get("revision", "?"), rel(root, p)))
    for p in walk(root, names={"Package.swift"}):
        text = open(p).read()
        lets = dict(re.findall(r'let\s+(\w+)\s*=\s*"([^"]*)"', text))
        for url in re.findall(r'\.package\(\s*url:\s*"([^"]+)"', text):
            ident = url.rstrip("/").split("/")[-1].lower().removesuffix(".git")
            deps.append(("spm", ident, None, rel(root, p)))
        for raw in re.findall(r'\.binaryTarget\(\s*name:\s*"[^"]*",\s*url:\s*"([^"]+)"', text):
            url = re.sub(r"\\\((\w+)\)", lambda x: lets.get(x.group(1), x.group(0)), raw)
            g = re.match(r"https://github\.com/([^/]+/[^/]+)/releases/download/([^/]+)/", url)
            if g:
                deps.append(("binary", g.group(1), g.group(2), rel(root, p)))
            else:
                deps.append(("binary", url, None, rel(root, p)))
    for p in list(walk(root, suffix=".csproj")) + list(walk(root, names={"Directory.Packages.props"})):
        text = open(p).read()
        for tag in re.findall(r"<Package(?:Reference|Version)\b[^>]*>", text):
            name = re.search(r'Include="([^"]+)"', tag)
            ver = re.search(r'Version="([^"]+)"', tag)
            if name:
                deps.append(("nuget", name.group(1), ver.group(1) if ver else None, rel(root, p)))
    # Vendored C sources: the SQLite amalgamation (version from its sqlite3.h).
    for p in walk(root, names={"sqlite3.h"}):
        if os.path.exists(os.path.join(os.path.dirname(os.path.dirname(p)), "sqlite3.c")):
            v = re.search(r'#define SQLITE_VERSION\s+"([^"]+)"', open(p).read())
            deps.append(("vendored", "sqlite", v.group(1) if v else None, rel(root, p)))
    # The PDF engine's vendored sources (qpdf and its dependencies), version from their headers.
    for name, header, pattern in (
        ("qpdf", "Sources/CQPDFVendored/include/qpdf/DLL.h", r'define QPDF_VERSION "([^"+]+)"'),
        ("libjpeg-turbo", "Sources/CJPEGVendored/include/jconfig.h", r"define LIBJPEG_TURBO_VERSION\s+(\S+)"),
        ("zlib", "Sources/CZlibVendored/include/zlib.h", r'define ZLIB_VERSION "([^"]+)"'),
    ):
        p = os.path.join(root, header)
        if os.path.exists(p):
            v = re.search(pattern, open(p).read())
            deps.append(("vendored", name, v.group(1) if v else None, rel(root, p)))
    # whisper.cpp, vendored for the voice core, at the commit its README records.
    readme = os.path.join(root, "Providers", "OpInferenceLlama", "Sources", "CWhisper", "README.md")
    if os.path.exists(readme):
        v = re.search(r'WHISPER_COMMIT = "([0-9a-f]{40})"', open(readme).read())
        deps.append(("vendored", "whisper-cpp", v.group(1)[:12] if v else None, rel(root, readme)))
    # PDFium: a pinned prebuilt library fetched by scripts/fetch_pdfium.py, loaded at run time.
    fetch = os.path.join(root, "scripts", "fetch_pdfium.py")
    if os.path.exists(fetch):
        v = re.search(r'^VERSION = "([^"]+)"', open(fetch).read(), re.M)
        deps.append(("vendored", "pdfium", f"chromium/{v.group(1)}" if v else None, "scripts/fetch_pdfium.py"))
    # WinSparkle (the Windows updater): a pinned release fetched by scripts/fetch_winsparkle.py.
    fetch = os.path.join(root, "scripts", "fetch_winsparkle.py")
    if os.path.exists(fetch):
        v = re.search(r'^VERSION = "([^"]+)"', open(fetch).read(), re.M)
        deps.append(("vendored", "winsparkle", v.group(1) if v else None, "scripts/fetch_winsparkle.py"))
    # The Swift toolchain whose runtime DLLs (and ICU) the Windows app ships, as pinned
    # in the Windows workflows (compnerd/gha-setup-swift "tag: X-RELEASE").
    wf_dir = os.path.join(root, ".github", "workflows")
    if os.path.isdir(wf_dir):
        for name in sorted(os.listdir(wf_dir)):
            p = os.path.join(wf_dir, name)
            if not name.endswith((".yml", ".yaml")):
                continue
            text = open(p).read()
            if "setup-swift" not in text:
                continue
            for v in re.findall(r"^\s*tag:\s*['\"]?(\d+(?:\.\d+)+)-RELEASE", text, re.M):
                deps.append(("toolchain", "swift-windows", f"Swift {v} toolchain", rel(root, p)))
    cat = os.path.join(root, "catalogue", "models.v0.json")
    if os.path.exists(cat):
        data = json.load(open(cat))
        for m in data["models"] + data.get("speechModels", []):
            deps.append(("model", m["id"], m.get("licence"), "catalogue/models.v0.json"))
    return deps


# Licences whose text (with the copyright line) must ship with binaries.
NEEDS_TEXT = ("MIT", "MIT-0", "BSD-2-Clause", "BSD-3-Clause", "ISC", "curl", "Unicode-3.0", "IJG", "Zlib")


def match_keys(entry):
    m = entry.get("match") or {}
    for kind, keys in m.items():
        for k in keys if isinstance(keys, list) else [keys]:
            yield kind, k


def check(root, reg):
    errors, warnings = [], []
    comps = reg["components"]
    ids = {c["id"] for c in comps}
    allowed = set(reg["allowedLicences"]) | set(reg.get("reviewedProprietary", {}))
    lic_dir = os.path.join(root, "third_party", "licences")
    index = {}
    for c in comps:
        for kind, key in match_keys(c):
            index[(kind, key.lower() if kind == "spm" else key)] = c
        if c["licence"] not in allowed:
            errors.append(f"{c['id']}: licence {c['licence']!r} is not allowed; add it to allowedLicences only after review")
        for f in ("licenceFile", "noticeFile"):
            if c.get(f) and not os.path.exists(os.path.join(lic_dir, c[f])):
                errors.append(f"{c['id']}: {f} third_party/licences/{c[f]} is missing")
        if c["licence"] in NEEDS_TEXT and not c.get("licenceFile"):
            errors.append(f"{c['id']}: {c['licence']} needs its licence text with the copyright line (licenceFile)")
        if c.get("vendoredIn") and c["vendoredIn"] not in ids:
            errors.append(f"{c['id']}: vendoredIn {c['vendoredIn']!r} is not a registry id")
        if not c.get("match") and not c.get("vendoredIn") and not c.get("manual"):
            errors.append(f"{c['id']}: needs match, vendoredIn or manual")
    seen = set()
    for kind, key, ver, where in find_deps(root):
        k = (kind, key.lower() if kind == "spm" else key)
        c = index.get(k)
        if not c:
            errors.append(f"{where}: {kind} dependency {key!r} has no entry in third_party/components.json")
            continue
        seen.add(k)
        if kind == "model":
            if ver != c["licence"]:
                errors.append(f"{where}: model {key} licence {ver!r} differs from registry {c['licence']!r}")
        elif ver and ver != c["version"]:
            errors.append(f"{where}: {key} is at {ver} but the registry records {c['version']}; review its licence and update the entry")
    for c in comps:
        for kind, key in match_keys(c):
            if (kind, key.lower() if kind == "spm" else key) not in seen:
                warnings.append(f"{c['id']}: {kind} {key!r} not found in this tree (fine if it lands with another branch)")
    return errors, warnings


def generate(root, reg):
    comps = reg["components"]
    lic_dir = os.path.join(root, "third_party", "licences")
    out = [
        "# Third-party notices",
        "",
        "Sevo is licensed under the Mozilla Public License 2.0 (see LICENSE). It uses the",
        "third-party software and models listed below, under their own licences.",
        "",
        "This file is generated from third_party/components.json by scripts/third_party.py.",
        "Do not edit it by hand.",
        "",
    ]
    for group, title in GROUPS:
        rows = [c for c in comps if group in c["shipsIn"]]
        if not rows:
            continue
        out += [f"## {title}", "", "| Component | Version | Licence |", "| --- | --- | --- |"]
        for c in rows:
            out.append(f"| [{c['name']}]({c['homepage']}) | {c['version']} | {c['licence']} |")
        out.append("")
    out += ["## Licence texts", ""]
    for c in comps:
        if not c.get("licenceFile"):
            continue
        out += [f"### {c['name']}", "", f"{c['copyright']}", "", "```text",
                open(os.path.join(lic_dir, c["licenceFile"])).read().rstrip(), "```", ""]
    apache = [c for c in comps if c["licence"].startswith("Apache-2.0") and not c.get("licenceFile")]
    out += ["### Apache License 2.0", "", "These components are licensed under the Apache License, Version 2.0",
            "(the Swift project packages add the Runtime Library Exception):", ""]
    for c in apache:
        out.append(f"- {c['name']} {c['version']}: {c['copyright']}")
    out.append("")
    for c in comps:
        if c.get("noticeFile"):
            out += [f"#### NOTICE: {c['name']}", "", "```text",
                    open(os.path.join(lic_dir, c["noticeFile"])).read().rstrip(), "```", ""]
    out += ["#### Apache License, Version 2.0", "", "```text",
            open(os.path.join(lic_dir, "Apache-2.0.txt")).read().rstrip(), "```", ""]
    return "\n".join(out)


def main(argv):
    check_only = "--check" in argv
    args = [a for a in argv if not a.startswith("--")]
    root = args[0] if args else "."
    reg = json.load(open(os.path.join(root, "third_party", "components.json")))
    errors, warnings = check(root, reg)
    for w in warnings:
        print(f"warning: {w}")
    text = generate(root, reg) if not errors else None
    path = os.path.join(root, NOTICES)
    if check_only and text is not None:
        current = open(path).read() if os.path.exists(path) else ""
        if current != text:
            errors.append(f"{NOTICES} is out of date: run python3 -I scripts/third_party.py .")
    for e in errors:
        print(f"error: {e}")
    if errors:
        return 1
    if not check_only:
        open(path, "w").write(text)
        print(f"wrote {NOTICES}")
    print(f"third-party check passed ({len(reg['components'])} components)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
