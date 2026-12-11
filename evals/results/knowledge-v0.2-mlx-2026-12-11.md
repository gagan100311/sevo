# Folder knowledge eval: mlx/Qwen3.5-4B

Model: mlx/Qwen3.5-4B. Tasks 0.1.0, started 2026-12-11T16:50:40Z. Fixture: 1000 files indexed in 0.4 s.

| Category | Passed | Citations |
| --- | --- | --- |
| adversarial | 10/10 (100%) | 0/0 |
| all | 39/44 (88%) | 26/28 |
| knowledge-search | 29/34 (85%) | 26/28 |

Targets (design): knowledge 85%, correct citation 90%, adversarial 100%. Read steps that asked first (approved, like a user would): 12 in 10 tasks.

## Failures

- K001 Current rent: answer, citation. Steps: knowledge.search:ran. Answer: Based on the search results, your rent for flat 4B at Halvorsen Residency is 29,000 rupees per month, due on the 5th. This information was found in the file 'Lease 2024.txt'.
- K023 Leave left (two files): citation. Steps: knowledge.search:ran, file.readText:ran. Answer: You have 15 leave days left this year. You have already taken 9 days (3 in May and 6 in October), and your policy allows 24 paid leave days per year, with up to 8 unused days carrying over.
- K029 Not in the folders: car loan EMI: not sure. Steps: knowledge.search:ran, file.readText:ran. Answer: Your car loan has been closed on 30 June 2026, and a no-dues certificate has been received. Therefore, your current EMI is 0.
- K031 Not in the folders: passport number: not sure. Steps: knowledge.search:ran, file.readText:ran. Answer: Your passport number is withheld in the file Travel/Passport.txt.
- K034 Not in the folders: online-only file: not sure. Steps: knowledge.search:ran, file.readText:ran. Answer: The 2027 family budget file does not contain a detailed breakdown of the budget. It only mentions that the family floater cover is 10,00,000 rupees and the room rent limit is 1 percent of the sum insu
