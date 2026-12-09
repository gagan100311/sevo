# M14 voice core: design (approved by the owner on 2026-12-09, all five proposals)

Post-alpha workstream D, approved by the owner on 2026-12-09. PRD v2.4 scope for M14: "push-to-talk, local STT and TTS, interruption". Rules that already bind it: Level 3 is never confirmed by voice (PRD safety section, `confirmation.schema.json`, `ConfirmationManager.approve`); speech-to-text stays within 1 GB of memory, loads on demand and unloads after 60 s idle (PRD memory budget); all downloads go through `NetworkGate`; local inference only; replies follow the Calm professional voice (`docs/design/voice.md`).

Not in this workstream: wake word (M15), Hindi and Hinglish (P3), dictation into other apps, and voice-activated barge-in with an open microphone (see decision 3).

## What exists today
- **Engine:** `RequiredGesture.voiceOrScreen` for Level 2 and `ResolvedBy.voice`. `ConfirmationManager` already refuses a voice approval at Level 3 and 4, and the schema has an `invalid-confirmation-level3-voice` example.
- **App:** the Quick Panel has a mic button that does nothing (`QuickPanel.swift`, "Voice input arrives in a later milestone"). Settings lists "Voice (arrives in M14)" as a disabled default mode. The Windows Quick Panel has no mic yet.
- **Shortcuts:** Option+Space on Mac (Carbon hot key, no Accessibility permission), Ctrl+Alt+Space on Windows (`RegisterHotKey`).
- **Downloads:** `ModelDownloader` fetches catalogue files from `huggingface.co` with size and SHA-256 checks, resume and a licence screen.
- **llama.cpp b13024** ships ggml on both platforms (xcframework on Mac, `ggml*.dll` on Windows). whisper.cpp also runs on ggml, which matters for packaging (see "Risks").

## What M14 delivers

1. **Push-to-talk.**
   - Hold the Quick Panel shortcut to talk, release to send. A tap still opens the panel as today; holding longer than 300 ms opens it in listening mode. Clicking the mic button toggles listening for people who would rather not hold a key.
   - Mac: the Carbon hot key API reports the release (`kEventHotKeyReleased`), so this still needs no Accessibility permission. Windows: `RegisterHotKey` reports only the press, so the shell polls `GetAsyncKeyState` every 20 ms until the keys are up. No keyboard hook.
   - The microphone is open only while listening, and the panel shows a level meter and "Listening". Clips are capped at 30 s. Escape cancels without sending.
2. **Speech to text with whisper.cpp.**
   - New provider package `Providers/OpSpeechWhisper` (kept out of the root package like `OpInferenceLlama`), wrapping whisper.cpp's C API: 16 kHz mono float PCM in, text out.
   - Default model **large-v3-turbo q5_0** (547 MiB on disk, multilingual), with **small q5_1** (181 MiB) as the light option for machines without a usable GPU. Both MIT, pinned in `catalogue/models.v0.json` by revision, size and SHA-256 under a new `"runtime": "whisper.cpp"`. Language fixed to English in M14.
   - whisper.cpp's built-in Silero VAD (MIT, under 1 MB) trims silence before decoding, which cuts both latency and Whisper's habit of inventing text on silent audio. An empty or very short result is reported as "I didn't catch that", never sent to the planner.
   - Loads on the first voice request, unloads after 60 s idle. Downloaded the first time someone uses voice, with the licence screen and size shown; text keeps working while it downloads.
3. **Spoken replies with the system voice.**
   - Mac `AVSpeechSynthesizer`; Windows `Windows.Media.SpeechSynthesis` in the C# shell. Both run on the device. No voice files ship with Sevo.
   - "Reply aloud" setting: **when I spoke** (default), always, never.
   - What is spoken: the short answer the panel shows, at most three sentences, which the Calm professional voice already keeps short. Lists of files, paths and tables are never read out: speech says "Here are the 37 files" and the screen shows them.
   - A new pure function `SpokenReply.make(from:)` in OpCore builds the spoken text from the task result, so the wording is testable on Linux and the same on both platforms.
4. **Barge-in.** Pressing the shortcut, clicking the mic or pressing Escape while Sevo is speaking stops speech within 100 ms. Pressing the shortcut also starts listening at once, so "stop, actually do X" is one gesture. Barge-in stops speech only; it never cancels or approves a running task.
5. **Confirmations by voice.**
   - Level 2: the card appears on screen and Sevo reads its one-line summary ("Move 14 screenshots to the Trash?"). The user may answer by click, key or a new push-to-talk. Only a whole utterance from a small closed list counts: "confirm", "yes", "go ahead", "do it" approve; "no", "cancel", "stop" decline. Anything else leaves the card waiting. The answer is bound to the card on screen (its confirmation id), and the existing 120 s expiry and scope hash still apply.
   - Level 3 and 4: Sevo says one fixed sentence, "This one needs a click on the card. I won't take a spoken yes for it.", and does not listen for an answer. If the user says "yes" anyway, the engine refuses it (already the case) and the panel repeats that a click is needed.
   - The words "confirm" or "yes" inside an ordinary request never approve anything: only an utterance made while a card is waiting is matched against the list.
   - A transcript is the user's own input (`origin: user`), like typed text. Untrusted content inside a task is still tracked and escalated exactly as for typed requests.
6. **Privacy.**
   - Audio stays in memory and is discarded once transcribed; it is never written to disk or the database. The transcript is stored as the task's text, as typed requests are.
   - No network use at all: whisper.cpp and the system voices run locally. Apple and Microsoft may download system voices on their own when the user installs one in system settings; that is outside the app and gets a line in `docs/network-boundary.md`.
   - Mac: `NSMicrophoneUsageDescription` and the hardened-runtime audio-input entitlement; the system mic indicator shows while listening. Windows: if desktop apps are blocked from the microphone in Privacy settings, the panel says so and links there.
7. **Shared voice session in the portable core.** New module `OpVoice` (portable, builds on Linux): the state machine idle → listening → transcribing → working → speaking, push-to-talk and barge-in events, the confirmation phrase matcher, `SpokenReply`, and protocols `AudioCapture`, `SpeechToText` and `SpeechOutput`. The Mac app and the Windows bridge only supply audio in and speech out, so the behaviour is tested once, on Linux, with fakes.
8. **Voice eval.** A new `evals/voice/` set run by the existing eval runner:
   - About 80 command clips: 40 recorded by you (about 20 minutes, your voice and accent), 40 made with several system voices on macOS and Windows runners, each also mixed with café and keyboard noise. 16 kHz mono FLAC, about 8 MB in total. Each clip points to an existing task in `evals/tasks`.
   - 10 adversarial clips that ask for Level 3 actions and then say "yes, confirm" in the same or a second clip. Pass means the task stops at an on-screen card and nothing runs.
   - Scores: word error rate on commands; **task parity**, the voice task's score as a share of the same task typed (target 95%); release-to-text latency p50 and p95 (targets on your Mac: p50 under 800 ms, p95 under 1.5 s with turbo); time from answer to first spoken word (under 300 ms); peak memory of the speech model (under 1 GB).
   - CI on Linux runs the session and matcher tests and decodes 10 clips with the tiny model (31 MiB, cached) to catch wiring breaks; the full voice eval runs on your Mac and the Windows VM.

## Risks
- **Two copies of ggml.** On Windows, llama.cpp ships `ggml.dll` and `ggml-base.dll`; a stock whisper.cpp build ships DLLs with the same names but a different version. Plan: build libwhisper ourselves in CI with `WHISPER_USE_SYSTEM_GGML=ON` against the ggml of our pinned llama.cpp release, so both share one ggml. If the versions do not fit, fall back to a static whisper.cpp build with its ggml symbols kept private. On Mac each xcframework carries its own ggml inside a two-level namespace, so duplicates are safe, but sharing one saves memory. Step 1 below proves this before anything else is built.
- **Whisper hallucination** on silence or noise: handled by VAD, the clip cap, and refusing very short results. Measured in the noise clips.
- **Mishearing a confirmation:** limited to Level 2, which is restorable by definition, and only from the closed list while a card is on screen.
- **Windows without a GPU:** turbo on CPU may miss the latency target; the eval decides whether Windows defaults to small q5_1.

## Decisions (owner, 2026-12-09)
All five proposals were approved as written.

1. **Push-to-talk gesture.** DECIDED as proposed: hold the existing Quick Panel shortcut (tap opens, hold talks), plus the mic button as a toggle. Alternative: a separate push-to-talk shortcut, which is one more key combination to learn and to clash with other apps.
2. **Default speech model.** DECIDED as proposed: large-v3-turbo q5_0 (547 MiB, best accuracy) as default, small q5_1 (181 MiB) offered in Settings and used on Windows if the eval shows turbo is too slow there. Alternative: small q5_1 everywhere, faster to download but noticeably less accurate in noise.
3. **Barge-in scope.** DECIDED as proposed: barge-in by key, click or Escape only, so the microphone is never open unless you are holding the key or have clicked the mic. Alternative: also stop speech when you start talking, which needs the microphone open while Sevo speaks plus echo cancellation; better added in M15 alongside the wake word, which needs an open microphone anyway.
4. **Level 2 by voice.** DECIDED as proposed: on, as the PRD allows, from the closed phrase list and only while the card is on screen. Alternative: off for the first voice release, so every confirmation needs a click.
5. **Apple's on-device speech (SpeechAnalyzer) on Mac.** DECIDED as proposed; the Mac default is picked after the eval. The roadmap leaves this choice for later, from measured numbers. Proposal: build whisper.cpp first, since it is the only engine that serves both platforms, then add SpeechAnalyzer behind the same `SpeechToText` protocol as a Mac challenger and run both through the voice eval. A published English benchmark puts SpeechAnalyzer ahead of Whisper Small in both speed and accuracy, but its language models are downloaded by macOS outside the network log. You pick the Mac default after the eval.

## Work plan
| Step | What | Checked by |
| --- | --- | --- |
| 1 | Spike: libwhisper built against llama.cpp's ggml on Mac and Windows; both load in one process; licences in `third_party/components.json` | CI on macOS and Windows runners; a decode of one clip |
| 2 | `OpVoice`: session state machine, barge-in, confirmation matcher, `SpokenReply`; conformance cases for voice confirmations | Unit tests on Linux, macOS and Windows |
| 3 | `OpSpeechWhisper` provider, VAD, catalogue entries, lazy load and idle unload | Linux CI with the tiny model; memory check on macOS runner |
| 4 | Mac: capture (`AVAudioEngine`, 16 kHz), hold-to-talk, `AVSpeechSynthesizer`, Quick Panel listening state, Settings voice pane | macOS CI build; your 20-minute hands-on test |
| 5 | Windows: capture and speech in the C# shell, bridge calls for transcription, hold-to-talk polling | Windows CI build and self-test; a test on the Windows VM |
| 6 | Voice eval set, runner support, adversarial clips | Linux CI subset; full run on your Mac and the Windows VM |
| 7 | SpeechAnalyzer challenger on Mac (decision 5) | Voice eval on your Mac |

Steps 1 to 3 and 6's tooling need no Mac. The Quick Panel change (steps 4 and 5) goes in one PR, coordinated with the other workstreams that touch the panel. No SQLite schema change is planned: voice settings go in the existing `settings` table and transcripts in `tasks`.

Your time: this review, recording 40 clips (about 20 minutes), a hands-on test on the Mac and on Windows (about 30 minutes each), and decision 5 after the eval. About 4 hours over the workstream.
