# Voice core spike: one ggml for llama.cpp and whisper.cpp

Step 1 of `docs/design/m14-voice-core.md`. It answers one question before any voice code is
written: can whisper.cpp run on the ggml that our pinned llama.cpp release (b13024) already
ships, so the app carries one ggml instead of two (on Windows, two copies would clash, because both
are named `ggml.dll`)?

- `fetch.py` checks out whisper.cpp at a pinned commit, the first one on ggml 1.2.0, the same
  version as llama.cpp b13024, and the llama.cpp sources of that tag for the headers. It also downloads the tiny
  English Whisper model, pinned by revision and SHA-256.
- `CMakeLists.txt` defines a `ggml` target over the prebuilt libraries before adding whisper.cpp,
  so whisper.cpp links to them instead of building its own ggml.
- `voice_spike.cpp` starts llama.cpp, lists the ggml devices, then transcribes whisper.cpp's
  `samples/jfk.wav` and checks the transcript.

`.github/workflows/voice-spike.yml` runs it on:
- **macOS:** the release `llama.xcframework`, whose `llama.framework` exports ggml with Metal.
- **Windows:** the official `win-vulkan-x64` DLLs that OpWin ships, through `scripts/fetch_llama_windows.py`.
- **Linux:** ggml built from the same tag. Linux isn't a ship target.

On each platform the workflow also checks that libwhisper defines no ggml functions of its own.

Nothing here ships. whisper.cpp (MIT), the Whisper weights (MIT) and Silero VAD (MIT) are added
to `third_party/components.json` when `Providers/OpSpeechWhisper` lands (step 3).

```sh
python3 -I spikes/voice-ggml/fetch.py /tmp/work   # then see the workflow for the cmake lines
```
