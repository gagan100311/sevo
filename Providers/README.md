# Inference providers (M3)

Two SwiftPM packages that implement `OpInference.InferenceProvider` for local
models. They live outside the root package so the portable core (`OpCore`,
`OpSafety`, `OpSkills`, `OpStorage`) never pulls MLX or llama.cpp. Both depend
on the root package by path (`../..`, identity `sevo`).

Both providers constrain every generation to `GenerationRequest.outputSchema`,
so a model can only emit output that matches the schema. Models are read from
local disk only. Nothing is downloaded at run time (the app downloads models separately, through NetworkGate). The Mac app links both packages and embeds their runtimes: see docs/release/mac-alpha.md.

| Package | Runtime | Constraint | Model format |
| --- | --- | --- | --- |
| `OpInferenceMLX` | mlx-swift-lm 3.33.0 (MLX, Metal) | MLXGuidedGeneration (xgrammar), JSON Schema | MLX safetensors directory |
| `OpInferenceLlama` | llama.cpp `b13024` prebuilt `llama.xcframework` (Metal) | GBNF from `JSONSchemaGrammar`, llama.cpp grammar sampler | GGUF file |

## Models

Models are not in the repository. Put them in `../models` next to the
checkout (for example `~/Projects/models` when the repo is `~/Projects/sevo`), or set `OP_MODELS_DIR`:

```
models/mlx/<org>--<repo>/        config.json, model.safetensors, tokenizer files, SOURCE.txt
models/gguf/<org>--<repo>/*.gguf  plus SOURCE.txt
```

`SOURCE.txt` holds `<repo id>@<commit>` and gives the model id in smoke output.
Use only models whose licence is Apache 2.0 or MIT.

## Build and smoke test

MLX's Metal shaders are not compiled by `swift build`, so build the MLX package with `xcodebuild`:

```sh
cd Providers/OpInferenceMLX
xcodebuild -scheme op-infer-smoke-mlx -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build-xcode -configuration Release \
  -skipMacroValidation -skipPackagePluginValidation build
.build-xcode/Build/Products/Release/op-infer-smoke-mlx           # every model in models/mlx

cd ../OpInferenceLlama
swift build -c release && swift test
.build/release/op-infer-smoke-llama                                 # every .gguf in models/gguf
```

`op-infer-smoke-mlx` and `op-infer-smoke-llama` ask each model for one tool call ("merge report.pdf
and appendix.pdf into combined.pdf") constrained to a `{tool, arguments}` schema.
It prints one JSON line per model, with these fields:

- `load_ms`: time to load the model.
- `ttft_ms`: time to first token, measured from the start of `generate`. It includes the schema compile and the prompt prefill.
- `total_ms`: generation time, without the load.
- `tokens`: tokens generated.
- `tokens_per_s`: decode rate after the first token.
- `peak_rss_mb`: peak resident set size.
- `peak_footprint_mb`: peak physical footprint. llama.cpp maps its weights from the file, so they show up in RSS but not in the footprint. MLX's GPU buffers count in both.
- `output`: the tool call.

The two smoke targets have different names because SwiftPM needs target names to be
unique across a package graph, and `Tools/OpEval` depends on both packages.

Each model runs in its own child process, so the memory figures are per model.
Set `OP_INFER_DEBUG=1` to stream the generated text, and the llama.cpp logs, to stderr.

## Default model

Qwen3.5-4B (4-bit) is the default on both MLX and llama.cpp, chosen from the M3 baseline v2 eval (evals/results/m3-baseline-v2-2026-12-06.md). SmolLM3-3B stays as the challenger. Gemma 4 E2B was dropped on 2026-12-06.
