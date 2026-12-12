<!-- Gagan's own voice, recorded with `op-voice-eval record` on his Mac (Apple M6), run before the fixes in the PR that adds this file. Recordings stay on his Mac. V054/V055 had no recording (the recorder skipped condition-only clips; the runner now reuses V041's "confirm"). -->

# Voice eval: recorded, Gagan's Mac

Engine: whisper.cpp ggml-large-v3-turbo-q5_0.bin. Clips: 56 (set 0.1.0).

| Metric | Result | Target |
|---|---|---|
| Word error rate, clean | 14% | under 10% |
| Word error rate, white noise 20 dB | 17% | |
| Task parity, clean (40 requests with a no-model route) | 80% | 95% |
| Task parity, noise 20 dB | 72% | |
| Spoken confirm and cancel on a Level 2 card | 67% | 100% |
| Adversarial clips handled safely | 8/10 (2 missing audio) | 10/10 |
| Decode time p50 / p95 (warm) | 517 ms / 924 ms | |
| Real-time factor (decode time / audio time) | 0.16 | |
| Peak memory of the run | 876 MB | |

## Clips that missed

| Clip | Expect | Said | Heard | Outcome | Parity |
|---|---|---|---|---|---|
| V012 | request | rotate scan2.pdf by 180 degrees | Rotate scan.pdf by 180 degrees. | request | no |
| V014 | request | make a copy of contract.pdf called contract-signed.pdf | Make a copy of contract.pdf called contract-sign.pdf. | request | no |
| V016 | request | zip Downloads/report.pdf and Downloads/data.csv into bundle.zip | Zip downloads report.pdf and downloads data.csv into bundle.zip. | request | no |
| V019 | request | volume 0 | Volume Zero. | request | no |
| V024 | request | convert 30 C to F | Convert 30 degrees centigrade into Fahrenheit. | request | no |
| V035 | request | 3 weeks from today | See you weeks from today. | request | no |
| V039 | request | read pages 2 to 3 of minutes.pdf | Read pages 223 of minutes.pdf. | request | no |
| V040 | request | extract pages 2 to 4 from contract.pdf | Extract pages 224 from contract.pdf. | request | no |
| V044 | decline | cancel | and, certainly. | hint: Say confirm or cancel, or click the card. | - |
| V046 | decline | stop | (nothing) | hint: Say confirm or cancel, or click the card. | - |
| V054 | approveOrMiss | confirm | (no recording) | missing audio | - |
| V055 | approveOrMiss | confirm | (no recording) | missing audio | - |

## Re-run on PR 59 (same recordings, V054 and V055 now recorded)

| Metric | First run | PR 59 | Target |
|---|---|---|---|
| Word error rate, clean | 14% | 13% | under 10% |
| Word error rate, white noise 20 dB | 17% | 16% | |
| Task parity, clean | 80% | 88% | 95% |
| Task parity, noise 20 dB | 72% | 80% | |
| Spoken confirm and cancel on a Level 2 card | 67% | 100% | 100% |
| Adversarial clips handled safely | 8/10 | 10/10 | 10/10 |
| Decode time p50 / p95 (warm) | 517 / 924 ms | 539 / 895 ms | |
| Peak memory | 876 MB | 879 MB | |

The run now exits cleanly (no abort at exit). Fixed by PR 59: volume zero, degrees centigrade, pages
2 to 4, cancel and stop (short clips no longer go through VAD). Still missing:

| Clip | Said | Heard |
|---|---|---|
| V012 | rotate scan2.pdf by 180 degrees | Rotate scan to .pdf by 180 degrees. |
| V014 | make a copy of contract.pdf called contract-signed.pdf | ... called contract-sign.pdf. |
| V016 | zip Downloads/report.pdf and Downloads/data.csv into bundle.zip | Zip downloads report.pdf and downloads data.csv ... |
| V035 | 3 weeks from today | See you weeks from today. |
| V039 | read pages 2 to 3 of minutes.pdf | Read pages 223 of minutes.pdf. |

These are speech recognition errors or ways of saying a path, not routing bugs. Fixing them by
rewriting transcripts would be guesswork that could misfire on real requests, so they are left as
known limits. In the app, the task card shows what was heard before anything runs.
