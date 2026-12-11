#!/usr/bin/env python3
"""Fetches what the voice core spike needs into a work folder (default .work next to this file):

  whisper.cpp/  whisper.cpp at WHISPER_COMMIT, the first commit whose ggml (1.2.0) matches the
                llama.cpp release the app ships (b13024)
  llama.cpp/    llama.cpp at LLAMA_TAG, for the ggml and llama headers (and the Linux build)
  ggml-tiny.en-q5_1.bin  the smallest English Whisper model, pinned by revision and SHA-256
  ggml-silero-v5.1.2.bin the voice-activity model the app uses

Sources are checked by commit hash, the model by SHA-256. Usage: fetch.py [work-folder]"""
import hashlib, os, subprocess, sys, urllib.request

WHISPER_COMMIT = "45acbbae461c975622bdb6093176b6ddabd1b9ff"  # master, 2026-12-08, ggml 1.2.0
LLAMA_TAG = "b13024"  # keep in step with Providers/OpInferenceLlama/Package.swift
LLAMA_COMMIT = "2ed8d0971bdc7b488dd58d21fd6ce1a0dc2b5737"
MODEL = ("ggerganov/whisper.cpp", "f281eb45af861ab5e5297d23694b7d46e090c02c", "ggml-tiny.en-q5_1.bin",
         "c77c5766f1cef09b6b7d47f21b546cbddd4157886b3b5d6d4f709e91e66c7c2b")
# Same file and revision as the catalogue's silero-vad-v5.1.2.
VAD = ("ggml-org/whisper-vad", "9ffd54a1e1ee413ddf265af9913beaf518d1639b", "ggml-silero-v5.1.2.bin",
       "29940d98d42b91fbd05ce489f3ecf7c72f0a42f027e4875919a28fb4c04ea2cf")


def git_checkout(url, ref, commit, dest):
    if not os.path.isdir(os.path.join(dest, ".git")):
        subprocess.run(["git", "init", "-q", dest], check=True)
        subprocess.run(["git", "-C", dest, "remote", "add", "origin", url], check=True)
    subprocess.run(["git", "-C", dest, "fetch", "-q", "--depth", "1", "origin", ref], check=True)
    subprocess.run(["git", "-C", dest, "checkout", "-q", "--detach", "FETCH_HEAD"], check=True)
    head = subprocess.run(["git", "-C", dest, "rev-parse", "HEAD"], check=True, capture_output=True, text=True).stdout.strip()
    if head != commit:
        sys.exit(f"{url} at {ref} is {head}, expected {commit}")


def download_model(dest, pinned=MODEL):
    repo, revision, name, sha = pinned
    path = os.path.join(dest, name)
    if os.path.exists(path) and hashlib.sha256(open(path, "rb").read()).hexdigest() == sha:
        return
    data = urllib.request.urlopen(f"https://huggingface.co/{repo}/resolve/{revision}/{name}", timeout=600).read()
    digest = hashlib.sha256(data).hexdigest()
    if digest != sha:
        sys.exit(f"{name}: sha256 {digest} differs from the pinned {sha}")
    with open(path, "wb") as f:
        f.write(data)
    print(f"{name}: {len(data)} bytes, sha256 ok")


def main():
    work = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), ".work"))
    os.makedirs(work, exist_ok=True)
    git_checkout("https://github.com/ggml-org/whisper.cpp.git", WHISPER_COMMIT, WHISPER_COMMIT, os.path.join(work, "whisper.cpp"))
    git_checkout("https://github.com/ggml-org/llama.cpp.git", f"refs/tags/{LLAMA_TAG}", LLAMA_COMMIT, os.path.join(work, "llama.cpp"))
    download_model(work)
    download_model(work, VAD)


if __name__ == "__main__":
    main()
