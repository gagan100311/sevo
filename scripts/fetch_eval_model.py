#!/usr/bin/env python3
"""Downloads one catalogue model for the eval runner (CI): every file from Hugging Face at the
pinned revision, checked against the catalogue's size and SHA-256, into
ROOT/gguf/<org>--<repo>/ (or ROOT/mlx/...) with the SOURCE.txt op-eval reads.
Usage: fetch_eval_model.py MODEL_ID ROOT. Skips files already in place and verified."""
import hashlib, json, os, sys, urllib.request

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def main(model_id, root):
    catalogue = json.load(open(os.path.join(REPO, "catalogue", "models.v0.json"), encoding="utf-8"))
    model = next((m for m in catalogue["models"] if m["id"] == model_id), None)
    if model is None:
        sys.exit(f"{model_id} is not in catalogue/models.v0.json")
    kind = "gguf" if model["runtime"] == "llama.cpp" else "mlx"
    folder = os.path.join(root, kind, model["repo"].replace("/", "--"))
    os.makedirs(folder, exist_ok=True)
    for file in model["files"]:
        dest = os.path.join(folder, file["path"])
        if os.path.exists(dest) and os.path.getsize(dest) == file["size"] and sha256(dest) == file["sha256"]:
            print(f"{file['path']}: already verified")
            continue
        url = f"https://huggingface.co/{model['repo']}/resolve/{model['revision']}/{file['path']}"
        print(f"downloading {url} ({file['size'] / 1e9:.2f} GB)")
        part = dest + ".part"
        with urllib.request.urlopen(url, timeout=600) as response, open(part, "wb") as out:
            while block := response.read(1 << 22):
                out.write(block)
        if os.path.getsize(part) != file["size"] or sha256(part) != file["sha256"]:
            os.remove(part)
            sys.exit(f"{file['path']}: size or SHA-256 does not match the catalogue")
        os.replace(part, dest)
    with open(os.path.join(folder, "SOURCE.txt"), "w") as f:
        f.write(f"{model['repo']}@{model['revision']}\n")
    print(f"{model['name']} in {folder}")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
