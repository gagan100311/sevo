# Third-party notices: inference provider packages

These dependencies are used only by `Providers/OpInferenceMLX` and
`Providers/OpInferenceLlama`, not by the root package. All licences are
compatible with MPL 2.0.

| Component | Version | Licence | Used by |
| --- | --- | --- | --- |
| [ml-explore/mlx-swift-lm](https://github.com/ml-explore/mlx-swift-lm) | 3.33.0 | MIT | OpInferenceMLX |
| [ml-explore/mlx-swift](https://github.com/ml-explore/mlx-swift) (and MLX C++) | 0.33.x (via mlx-swift-lm) | MIT | OpInferenceMLX |
| [mlc-ai/xgrammar](https://github.com/mlc-ai/xgrammar) (vendored in mlx-swift-lm) | see mlx-swift-lm | Apache 2.0 | OpInferenceMLX |
| [huggingface/swift-transformers](https://github.com/huggingface/swift-transformers) | 1.4.0 | Apache 2.0 | OpInferenceMLX |
| swift-transformers transitive deps: swift-jinja, swift-huggingface (Hugging Face), swift-collections, swift-crypto (Apple), yyjson | resolved by SwiftPM | Apache 2.0 / MIT | OpInferenceMLX |
| [swiftlang/swift-syntax](https://github.com/swiftlang/swift-syntax) (macros in mlx-swift-lm) | 602–603 | Apache 2.0 | OpInferenceMLX (build time) |
| [ggml-org/llama.cpp](https://github.com/ggml-org/llama.cpp) `llama.xcframework` | b13024 | MIT | OpInferenceLlama |

## Models tested (not distributed)

| Model | Repo used | Licence |
| --- | --- | --- |
| Qwen3.5-4B | mlx-community/Qwen3.5-4B-MLX-4bit, unsloth/Qwen3.5-4B-GGUF (Q4_K_M) | Apache 2.0 |
| SmolLM3-3B | mlx-community/SmolLM3-3B-4bit, ggml-org/SmolLM3-3B-GGUF (Q4_K_M) | Apache 2.0 |
| Gemma 4 E2B-it (dropped 2026-12-06) | mlx-community/Gemma4-E2B-IT-Text-int4 (MLX only) | Apache 2.0 |

Default model: Qwen3.5-4B on both runtimes; SmolLM3-3B is the challenger. Gemma 4 E2B was dropped after baseline v2 (malformed tool calls); see evals/results/m3-baseline-v2-2026-12-06.md.
