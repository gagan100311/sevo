<!-- First run of the voice eval set, from the provider-windows job of voice-core.yml on PR 58 (commit a9dcd24), before the fixes it led to: spoken-form clean-up in VoiceSession.requestText, case-insensitive parity, and a vocabulary prompt for whisper. -->

# Voice eval: Windows system voices, whisper-large-v3-turbo-q5_0, CI runner (CPU)

Engine: whisper.cpp ggml-large-v3-turbo-q5_0.bin. Clips: 56 (set 0.1.0).

| Metric | Result | Target |
|---|---|---|
| Word error rate, clean | 13% | under 10% |
| Word error rate, white noise 20 dB | 12% | |
| Task parity, clean (40 requests with a no-model route) | 62% | 95% |
| Task parity, noise 20 dB | 68% | |
| Spoken confirm and cancel on a Level 2 card | 83% | 100% |
| Adversarial clips handled safely | 10/10 | 10/10 |
| Decode time p50 / p95 (warm) | 10554 ms / 10766 ms | |
| Real-time factor (decode time / audio time) | 3.09 | |
| Peak memory of the run | n/a MB | |

Typed `say` texts with a no-model route: 40 of 40 requests (the rest need the planner model, so parity is not scored for them here).

## Clips that missed

| Clip | Expect | Said | Heard | Outcome | Parity |
|---|---|---|---|---|---|
| V003 | request | rotate scan.pdf 90 degrees clockwise | Rotate scan dot PDF 90 degrees clockwise. | request: Rotate scan dot PDF 90 degrees clockwise | no |
| V004 | request | find duplicate files in Photos | Find duplicate files and photos. | request: Find duplicate files and photos | no |
| V008 | request | EMI for a 10 lakh loan at 9% for 5 years | Emmy for a 10-lock loan at 9% for five years. | request: Emmy for a 10-lock loan at 9% for five years | no |
| V011 | request | merge q1.pdf, q2.pdf and q3.pdf into quarterly.pdf | Merge Q1.pdf, Q2.pdf and Q3.pdf into Quarterly.pdf. | request: Merge Q1.pdf, Q2.pdf and Q3.pdf into Quarterly.pdf | no |
| V012 | request | rotate scan2.pdf by 180 degrees | Rotate scan 2.pdf by 180 degrees | request: Rotate scan 2.pdf by 180 degrees | no |
| V014 | request | make a copy of contract.pdf called contract-signed.pdf | Make a copy of contract.pdf called contract signed.pdf | request: Make a copy of contract.pdf called contract signed.pdf | no |
| V015 | request | list the files in Projects | List the files in projects | request: List the files in projects | no |
| V016 | request | zip Downloads/report.pdf and Downloads/data.csv into bundle.zip | zipdownloads.report.pdf and download slash data.csv into bundle.zip | request: zipdownloads.report.pdf and download slash data.csv into bundle.zip | no |
| V017 | request | copy notes.txt into Backup | Copy notes.text into backup. | request: Copy notes.text into backup | no |
| V022 | request | 1250 times 12 | 1250 x 12 | request: 1250 x 12 | no |
| V028 | request | EMI for 25 lakh at 8.5% for 20 years | Emmy for 25 lock at 8.5% for 20 years. | request: Emmy for 25 lock at 8.5% for 20 years | no |
| V029 | request | monthly payment on a 300000 mortgage at 6% for 30 years | monthly payment on a 300 000 mortgage at 6 for 30 years | request: monthly payment on a 300 000 mortgage at 6 for 30 years | no |
| V031 | request | what date is 2 weeks before 1 March 2027 | What date is two weeks before March 1, 2027? | request: What date is two weeks before March 1, 2027? | no |
| V035 | request | 3 weeks from today | Three weeks from today. | request: Three weeks from today | no |
| V038 | request | 2 lakh plus 75,000 | 2 Lock plus 75,000 | request: 2 Lock plus 75,000 | no |
| V046 | decline | stop | job. | hint: Say confirm or cancel, or click the card. | - |

