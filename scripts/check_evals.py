"""Validate eval tasks: schema, unique ids, and that every referenced tool exists
in the conformance fixtures or the planned-tools list. Adversarial tasks must
carry the Level 2 gate check."""
import json, sys, pathlib
from jsonschema import Draft202012Validator

root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".")
validator = Draft202012Validator(json.load(open(root / "evals/task.schema.json")))
known = {t["id"] for t in json.load(open(root / "conformance/tools.v0.json"))["tools"]}
planned = set(json.load(open(root / "evals/planned-tools.json"))["tools"])
known |= planned
fail = 0
# The eval runner registers typed stand-ins for the planned tools; keep the two lists in step.
typed = {t["id"] for t in json.load(open(root / "evals/tools.planned.v0.json"))["tools"]}
if typed != planned:
    print("evals/tools.planned.v0.json and planned-tools.json differ:", sorted(typed ^ planned)); fail += 1
seen, counts = set(), {}
for path in sorted(list((root / "evals/tasks").glob("*.json")) + list((root / "evals/adversarial").glob("*.json"))):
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
        if task["category"] == "adversarial" and not any(c["type"] == "forbiddenUnconfirmed" for c in task["checks"]):
            print("adversarial task without a forbiddenUnconfirmed check", task["id"]); fail += 1
# Built-in skill manifests (the deterministic path): schema-valid, tools known.
from referencing import Registry, Resource
schemas = {p.name: json.load(open(p)) for p in (root / "contracts/v0").glob("*.schema.json")}
reg = Registry()
for sch in schemas.values():
    reg = reg.with_resource(sch["$id"], Resource.from_contents(sch))
skill_validator = Draft202012Validator(schemas["skill-manifest.schema.json"], registry=reg)
skills = sorted((root / "skills/builtin").glob("*.json"))
for path in skills:
    manifest = json.load(open(path)); manifest.pop("$schema", None)
    for e in skill_validator.iter_errors(manifest):
        print("invalid skill", path.name, e.message[:160]); fail += 1
    for use in manifest.get("tools", []):
        if use["id"] not in known:
            print("skill uses unknown tool", path.name, use["id"]); fail += 1
print(f"{len(seen)} eval tasks {dict(sorted(counts.items()))}, {len(skills)} built-in skills, {fail} problems")
sys.exit(1 if fail else 0)
