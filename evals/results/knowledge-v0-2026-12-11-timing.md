# Folder knowledge timing, 2026-12-11

- Machine: Mac18,1 (Apple M6, 12 cores, 32 GB), macOS 27.2.1 (26B7131)
- Repository: `a433099` on `knowledge-step8` (branch `claude/project-thread-tdmpbm`)
- Debug build (`swift test`), nothing else running on the machine during the scale test

## 10,000 files (`OP_KNOWLEDGE_SCALE=10 swift test --filter KnowledgeScaleTests`)

```
knowledge scale: 10000 files indexed in 8.4 s, rescan (no changes) 4.2 s, search p50 0.6 ms, max 10.5 ms, index 27 MiB
```

1 test, 0 failures (13.9 s).

## 1,000-file fixture (`swift test --filter "OpKnowledgeTests|OpKnowledgeEvalTests"`)

```
knowledge fixture: indexed 1000 files in 0.7 s, search p50 0.4 ms, index 2876 KiB, 36 tasks checked, PDF text true
```

OpKnowledgeTests: 64 tests, 0 failures, 1 skipped (the scale test, which needs `OP_KNOWLEDGE_SCALE`). OpKnowledgeEvalTests: 2 tests, 0 failures.

## Knowledge eval fixture (op-eval, Release build)

- mlx/Qwen3.5-4B: 1000 files indexed in 0.4 s
- llama.cpp/Qwen3.5-4B: 1000 files indexed in 0.5 s

Both eval runs were made from a separate worktree after another session's eval in the main checkout had finished, so no other model was loaded during them. An earlier MLX run that overlapped that eval was discarded; it failed the same tasks as this one except K023 (Leave left, two files), which passed there (33/44 against 32/44 here).
