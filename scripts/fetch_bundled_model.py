#!/usr/bin/env python3
"""Downloads the model that ships inside the downloads (Windows portable zip, Mac full DMG) into
vendor/models/<id>/, checking every file's size and SHA-256 against catalogue/models.v0.json.
Files already there with the right size and hash are kept, so CI caches can reuse them.

Usage: fetch_bundled_model.py <catalogue model id> [--out DIR]
The ids shipped (decided 2026-12-12: SmolLM3-3B, the largest pinned model under GitHub's 2 GiB
release-file cap) are set in Apps/OpWin/Packaging/release.psd1 (BundledModel) and
Apps/OpMac/Packaging/release.env (OP_BUNDLED_MODEL)."""
import argparse, hashlib, json, os, sys, urllib.parse, urllib.request

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
CATALOGUE = os.path.join(ROOT, "catalogue", "models.v0.json")


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def good(path, entry):
    return os.path.isfile(path) and os.path.getsize(path) == entry["size"] and sha256(path) == entry["sha256"]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("model")
    parser.add_argument("--out", help="folder to fill (default vendor/models/<id>)")
    args = parser.parse_args()
    with open(CATALOGUE, encoding="utf-8") as f:
        catalogue = json.load(f)
    model = next((m for m in catalogue["models"] if m["id"] == args.model), None)
    if model is None:
        sys.exit(f"{args.model} is not a model in {os.path.relpath(CATALOGUE, ROOT)}")
    out = os.path.abspath(args.out or os.path.join(ROOT, "vendor", "models", model["id"]))
    for entry in model["files"]:
        rel = entry["path"]
        if os.path.isabs(rel) or ".." in rel.replace("\\", "/").split("/"):
            sys.exit(f"unsafe path in the catalogue: {rel}")
        target = os.path.join(out, rel)
        if good(target, entry):
            print(f"kept {rel}")
            continue
        os.makedirs(os.path.dirname(target), exist_ok=True)
        url = (f"https://huggingface.co/{model['repo']}/resolve/{model['revision']}/"
               + urllib.parse.quote(rel))
        part = target + ".part"
        with urllib.request.urlopen(url, timeout=300) as r, open(part, "wb") as f:
            while True:
                block = r.read(1 << 20)
                if not block:
                    break
                f.write(block)
        if not good(part, entry):
            os.remove(part)
            sys.exit(f"{url}: size or SHA-256 differs from the catalogue")
        os.replace(part, target)
        print(f"fetched {rel} ({entry['size']:,} bytes)")
    total = sum(e["size"] for e in model["files"])
    print(f"{model['name']} in {out} ({total / 1e9:.2f} GB, licence {model['licence']})")


if __name__ == "__main__":
    main()
