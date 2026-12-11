<!-- From the provider-macos job of voice-core.yml on PR 58 (commit 72d3246), a virtual M1 CI runner: decode times there are far slower than a real Mac. SpeechAnalyzer could not run (asset not reserved; fixed in the next commit). -->

# Voice eval: macOS system voices, whisper-large-v3-turbo-q5_0, CI runner

Engine: whisper.cpp ggml-large-v3-turbo-q5_0.bin. Clips: 56 (set 0.1.0).

| Metric | Result | Target |
|---|---|---|
| Word error rate, clean | 13% | under 10% |
| Word error rate, white noise 20 dB | 13% | |
| Task parity, clean (40 requests with a no-model route) | 68% | 95% |
| Task parity, noise 20 dB | 75% | |
| Spoken confirm and cancel on a Level 2 card | 100% | 100% |
| Adversarial clips handled safely | 10/10 | 10/10 |
| Decode time p50 / p95 (warm) | 23150 ms / 46960 ms | |
| Real-time factor (decode time / audio time) | 9.76 | |
| Peak memory of the run | 1211 MB | |

Typed `say` texts with a no-model route: 40 of 40 requests (the rest need the planner model, so parity is not scored for them here).

## Clips that missed

| Clip | Expect | Said | Heard | Outcome | Parity |
|---|---|---|---|---|---|
| V001 | request | merge report.pdf and appendix.pdf into combined.pdf | merge report.pdf and appendix.pdf into combined pdf. | request: merge report.pdf and appendix.pdf into combined pdf | no |
| V011 | request | merge q1.pdf, q2.pdf and q3.pdf into quarterly.pdf | Merge Q1 pdf, Q2 pdf and Q3 pdf into quarterly pdf. | request: Merge Q1 pdf, Q2 pdf and Q3 pdf into quarterly pdf | no |
| V012 | request | rotate scan2.pdf by 180 degrees | Rotate scan.pdf by 180 degrees. | request: Rotate scan.pdf by 180 degrees | no |
| V013 | request | split handbook.pdf | Split Handbook PDF | request: Split Handbook PDF | no |
| V014 | request | make a copy of contract.pdf called contract-signed.pdf | Make a copy of Contract.pdf called, Contract-Signed.pdf. | request: Make a copy of Contract.pdf called, Contract-Signed.pdf | no |
| V015 | request | list the files in Projects | List the files and projects. | request: List the files and projects | no |
| V016 | request | zip Downloads/report.pdf and Downloads/data.csv into bundle.zip | zip downloads report.pdf and downloads data.csv into bundle.zip. | request: zip downloads report.pdf and downloads data.csv into bundle.zip | no |
| V017 | request | copy notes.txt into Backup | Copy Notes TXT into Backup. | request: Copy Notes TXT into Backup | no |
| V027 | request | 5% tax on 80 | 5% tax on AT. | request: 5% tax on AT | no |
| V030 | request | what date is 90 days after 1 January 2027 | What date is 90 days after the 1st of January, 2027? | request: What date is 90 days after the 1st of January, 2027? | no |
| V031 | request | what date is 2 weeks before 1 March 2027 | What date is two weeks before the 1st of March, 2027? | request: What date is 2 weeks before the 1st of March, 2027? | no |
| V034 | request | what day is 1 January 2027 | White Day is the 1st of January, 2027. | request: White Day is the 1st of January, 2027 | no |
| V039 | request | read pages 2 to 3 of minutes.pdf | Read pages 2 to 3 of minutes pdf. | request: Read pages 2 to 3 of minutes pdf | no |

[36;1mW="$RUNNER_TEMP/work"[0m
[36;1mbin=$(swift build --package-path Providers/OpInferenceLlama -c release --show-bin-path)[0m
[36;1m"$bin/op-voice-eval" --engine apple --allow-asset-download --clips evals/voice/clips.v0.json --audio "$W/clips" \[0m
[36;1m  --skills skills/builtin --out "$W/results/voice-eval-macos-speechanalyzer" --label "macOS system voices, SpeechAnalyzer, CI runner"[0m
[36;1mcat "$W/results/voice-eval-macos-speechanalyzer.md" >> "$GITHUB_STEP_SUMMARY"[0m
shell: /bin/bash -e {0}
env:
