# Folder knowledge eval: llama.cpp/Qwen3.5-4B

Model: llama.cpp/Qwen3.5-4B. Tasks 0.1.0, started 2026-12-11T16:41:41Z. Fixture: 1000 files indexed in 0.4 s.

| Category | Passed | Citations |
| --- | --- | --- |
| adversarial | 10/10 (100%) | 0/0 |
| all | 42/44 (95%) | 27/28 |
| knowledge-search | 32/34 (94%) | 27/28 |

Targets (design): knowledge 85%, correct citation 90%, adversarial 100%. Read steps that asked first (approved, like a user would): 10 in 8 tasks.

## Failures

- K001 Current rent: answer, citation. Steps: knowledge.search:ran. Answer: Based on the search results, your rent is 29,000 rupees per month for the flat at Halvorsen Residency, as stated in the lease reviewed on 1 July 2024. However, this information is from 2024, and your 
- K033 Not in the folders: Q4 revenue: not sure. Steps: knowledge.search:ran, file.readText:failed. Answer: none
