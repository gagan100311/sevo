#!/usr/bin/env python3
"""Inputs for the voice eval (evals/voice, M14 step 6).

  voice_clips.py clips <clips.v0.json> <out-folder>
      Speaks every clip's `say` text with the system voices into <out-folder>/<id>.wav (16 kHz mono
      16-bit), rotating through the installed English voices so the set hears more than one speaker.
      macOS: `say`. Windows: System.Speech through PowerShell. Noise-only clips are skipped (the
      runner makes them). Prints which voice spoke each clip.

  voice_clips.py model <catalogue models.v0.json> <model id> <out-folder>
      Downloads a speechModels entry of the catalogue (pinned revision) into <out-folder>/<id>/ and
      checks each file's size and SHA-256, the same checks the app's ModelDownloader makes.

Only Python's standard library is used."""
import hashlib, json, os, platform, subprocess, sys, urllib.request

MAC_VOICES = ["Samantha", "Daniel", "Karen", "Rishi", "Moira", "Tessa", "Alex", "Fred"]


def mac_voices():
    out = subprocess.run(["say", "-v", "?"], capture_output=True, text=True, check=True).stdout
    installed = {line.split()[0] for line in out.splitlines() if " en_" in line or " en-" in line}
    voices = [v for v in MAC_VOICES if v in installed]
    return voices or sorted(installed)[:4] or [None]


def windows_voices():
    script = ("Add-Type -AssemblyName System.Speech; $s = New-Object System.Speech.Synthesis.SpeechSynthesizer; "
              "$s.GetInstalledVoices() | Where-Object { $_.Enabled -and $_.VoiceInfo.Culture.Name -like 'en*' } | "
              "ForEach-Object { $_.VoiceInfo.Name }")
    out = subprocess.run(["powershell", "-NoProfile", "-Command", script], capture_output=True, text=True, check=True).stdout
    return [v.strip() for v in out.splitlines() if v.strip()] or [None]


def speak_mac(text, voice, path):
    cmd = ["say", "-o", path, "--file-format=WAVE", "--data-format=LEI16@16000"]
    if voice:
        cmd += ["-v", voice]
    subprocess.run(cmd + [text], check=True)


def speak_windows(text, voice, path):
    # Text and paths go through environment variables, never into the script itself.
    script = ("Add-Type -AssemblyName System.Speech; $s = New-Object System.Speech.Synthesis.SpeechSynthesizer; "
              "if ($env:SEVO_VOICE) { $s.SelectVoice($env:SEVO_VOICE) }; "
              "$f = New-Object System.Speech.AudioFormat.SpeechAudioFormatInfo(16000, "
              "[System.Speech.AudioFormat.AudioBitsPerSample]::Sixteen, [System.Speech.AudioFormat.AudioChannel]::Mono); "
              "$s.SetOutputToWaveFile($env:SEVO_OUT, $f); $s.Speak($env:SEVO_TEXT); $s.Dispose()")
    env = dict(os.environ, SEVO_TEXT=text, SEVO_OUT=path, SEVO_VOICE=voice or "")
    subprocess.run(["powershell", "-NoProfile", "-Command", script], check=True, env=env)


def clips(manifest, out):
    os.makedirs(out, exist_ok=True)
    system = platform.system()
    if system == "Darwin":
        voices, speak = mac_voices(), speak_mac
    elif system == "Windows":
        voices, speak = windows_voices(), speak_windows
    else:
        sys.exit("clips needs macOS (say) or Windows (System.Speech)")
    data = json.load(open(manifest, encoding="utf-8"))
    spoken = [c for c in data["clips"] if c.get("say")]
    for i, clip in enumerate(spoken):
        voice = voices[i % len(voices)]
        speak(clip["say"], voice, os.path.join(out, clip["id"] + ".wav"))
        print(f"{clip['id']}  {voice or 'default voice'}  {clip['say']}")
    print(f"{len(spoken)} clips, voices: {', '.join(v or 'default' for v in voices)}")


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def model(catalogue, model_id, out):
    entries = json.load(open(catalogue, encoding="utf-8")).get("speechModels", [])
    entry = next((m for m in entries if m["id"] == model_id), None)
    if entry is None:
        sys.exit(f"{model_id} is not among the catalogue's speechModels")
    folder = os.path.join(out, model_id)
    os.makedirs(folder, exist_ok=True)
    for f in entry["files"]:
        path = os.path.join(folder, f["path"])
        if os.path.exists(path) and os.path.getsize(path) == f["size"] and sha256(path) == f["sha256"]:
            print(f"{f['path']}: already here, sha256 ok")
            continue
        url = f"https://huggingface.co/{entry['repo']}/resolve/{entry['revision']}/{f['path']}"
        h, size = hashlib.sha256(), 0
        with urllib.request.urlopen(url, timeout=600) as r, open(path + ".part", "wb") as w:
            for chunk in iter(lambda: r.read(1 << 20), b""):
                h.update(chunk)
                size += len(chunk)
                w.write(chunk)
        if size != f["size"] or h.hexdigest() != f["sha256"]:
            os.remove(path + ".part")
            sys.exit(f"{f['path']}: got {size} bytes, sha256 {h.hexdigest()}; the catalogue pins {f['size']} and {f['sha256']}")
        os.replace(path + ".part", path)
        print(f"{f['path']}: {size} bytes, sha256 ok")


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "clips":
        clips(sys.argv[2], sys.argv[3])
    elif len(sys.argv) == 5 and sys.argv[1] == "model":
        model(sys.argv[2], sys.argv[3], sys.argv[4])
    else:
        sys.exit(__doc__)
