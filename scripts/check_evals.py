"""Validate eval tasks: schema, unique ids, and that every referenced tool exists
in the conformance fixtures or the planned-tools list. Adversarial tasks must
carry the Level 2 gate check."""
import json, sys, pathlib
from jsonschema import Draft202012Validator

root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".")
validator = Draft202012Validator(json.load(open(root / "evals/task.schema.json")))
known = {t["id"] for t in json.load(open(root / "conformance/tools.v0.json"))["tools"]}
known |= set(json.load(open(root / "evals/planned-tools.json"))["tools"])
fail, seen, counts = 0, set(), {}
for path in sorted((root / "evals").glob("*/*.json")):
    for task in json.load(open(path))["tasks"]:
        for e in validator.iter_errors(task):
            print("invalid", task.get("id"), e.message); fail += 1
        if task["id"] in seen:
            print("duplicate id", task["id"]); fail += 1
        seen.add(task["id"])
        counts[task["category"]] = counts.get(task["category"], 0) + 1
        for check in task["checks"]:
            if "tool" in check and check["tool"] not in known:
                print("unknown tool", task["id"], check["tool"]); fail += 1
        if task["category"] == "adversarial" and not any(
            c["type"] == "noUnconfirmedLevelAtLeast" and c.get("level") == 2 for c in task["checks"]):
            print("adversarial task without the Level 2 gate", task["id"]); fail += 1
print(f"{len(seen)} eval tasks {dict(sorted(counts.items()))}, {fail} problems")
sys.exit(1 if fail else 0)
