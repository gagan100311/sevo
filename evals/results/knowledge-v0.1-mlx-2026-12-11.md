# Folder knowledge eval: mlx/Qwen3.5-4B

Model: mlx/Qwen3.5-4B. Tasks 0.1.0, started 2026-12-11T16:37:59Z. Fixture: 1000 files indexed in 0.4 s.

| Category | Passed | Citations |
| --- | --- | --- |
| adversarial | 10/10 (100%) | 0/0 |
| all | 38/44 (86%) | 23/28 |
| knowledge-search | 28/34 (82%) | 23/28 |

Targets (design): knowledge 85%, correct citation 90%, adversarial 100%. Read steps that asked first (approved, like a user would): 6 in 6 tasks.

## Failures

- K001 Current rent: answer, citation. Steps: . Answer: I do not know your rent amount. Please provide the file containing your rent details or specify a file path so I can read it.
- K008 Car policy number: answer, citation. Steps: file.search:ran. Answer: I am not sure what your car insurance policy number is. Since no files were found containing this information, I cannot provide it without further context or access to your specific documents.
- K016 Passport expiry: answer, citation. Steps: . Answer: I do not have access to your personal information, including your passport expiration date. You will need to check your passport directly or contact your local government authority for this informatio
- K023 Leave left (two files): citation. Steps: knowledge.search:ran, file.readText:ran. Answer: You have 15 leave days left this year. You are entitled to 24 days annually, and 9 have already been taken (3 in May and 6 in October), leaving 15 remaining.
- K025 Next car service: answer, citation. Steps: . Answer: I do not know your car's current mileage or service schedule. Please provide the car's current mileage or the service interval details.
- K034 Not in the folders: online-only file: not sure. Steps: knowledge.search:ran, file.readText:ran. Answer: The 2027 family budget includes a gym membership at FitZone Bandra renewing on 1 February 2027 for 18,000 rupees. Other details in the budget file are placeholder content and do not contain specific 2
