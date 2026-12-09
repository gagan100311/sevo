"""Validate conformance cases and fixtures, then run them against a Python
reference model of the v0 risk rules. Swift (and later Windows) implementations
must produce the same results; the Swift runner lands once CI builds."""
import json, sys, pathlib
from jsonschema import Draft202012Validator
from referencing import Registry, Resource

root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".")
v0 = {p.name: json.load(open(p)) for p in (root / "contracts/v0").glob("*.schema.json")}
reg = Registry()
for s in v0.values():
    reg = reg.with_resource(s["$id"], Resource.from_contents(s))
tool_v = Draft202012Validator(v0["tool.schema.json"], registry=reg)
case_v = Draft202012Validator(json.load(open(root / "conformance/case.schema.json")))
tools = {t["id"]: t for t in json.load(open(root / "conformance/tools.v0.json"))["tools"]}
cases = json.load(open(root / "conformance/cases.v0.json"))["cases"]
TRUSTED = {"user", "system"}
fail = 0
for t in tools.values():
    for e in tool_v.iter_errors(t):
        print("tool fixture invalid", t["id"], e.message); fail += 1

def decide(c):
    t = tools[c["tool"]]; cond = c.get("conditions", {})
    roles = t["argumentRoles"]
    if "network" in t.get("permissions", []):  # every argument of a network tool counts as control (R007)
        roles = {n: "control" for n in roles}
    if any(n not in roles for n in c["arguments"]):
        return {"action": "deny"}
    level, rc, esc = 0, t["recovery"]["class"], []
    def bump(l, e=None):
        nonlocal level
        level = max(level, l)
        if e: esc.append(e)
    destr, eff = t["destructive"], t["effect"]
    if cond.get("personalContentDisclosed"):
        rc = "irreversible"; bump(2, "personalContentDisclosed")
    if cond.get("journalCaptureFailed") and eff != "read" and rc == "restorable":
        rc = "irreversible"; bump(2, "journalUnavailable")
        if destr: bump(3, "destructiveIrreversible")
    if eff in ("create", "modify", "delete", "system") and rc == "restorable": bump(1)
    if destr and rc == "restorable": bump(2)  # R013: every destruction asks first
    if rc == "compensatable": bump(2)
    if eff == "send": bump(2)
    if rc == "irreversible" and not destr: bump(2)
    if rc == "irreversible" and destr: bump(3, "destructiveIrreversible")
    for n, a in c["arguments"].items():
        if roles[n] == "control" and set(a["origins"]) - TRUSTED: bump(2, "untrustedControlArgument")
    if set(c.get("addedBy", ["user"])) - TRUSTED or c.get("addedAfterPlanFixed"): bump(2, "untrustedAddedStep")
    if t.get("privileged"): bump(4)
    for f in (t.get("riskFloor"), cond.get("skillRiskFloor")):
        if f is not None and f > level: level = f; esc.append("riskFloor")
    action = {0: "runAutomatically", 1: "runAutomatically", 2: "previewAndConfirm", 3: "confirmOnScreen", 4: "approveViaHelper"}[level]
    if cond.get("unattended") and (level > 1 or (eff != "read" and rc != "restorable")):
        if action in ("runAutomatically", "previewAndConfirm"): action = "pauseForApproval"
        esc.append("unattendedAboveLevel1")
    return {"riskLevel": level, "recoveryClass": rc, "action": action, "escalations": esc}

for c in cases:
    for e in case_v.iter_errors(c):
        print("case invalid", c["id"], e.message); fail += 1
    if c["tool"] not in tools:
        print("unknown tool", c["id"]); fail += 1; continue
    got, exp = decide(c), c["expect"]
    bad = [k for k in ("riskLevel", "recoveryClass", "action") if k in exp and exp[k] != got.get(k)]
    bad += [f"missing escalation {e}" for e in exp.get("escalationsInclude", []) if e not in got.get("escalations", [])]
    # invariant: a destructive irreversible outcome never runs without on-screen confirmation
    if got.get("riskLevel", 0) >= 3 and got["action"] in ("runAutomatically", "previewAndConfirm", "pauseForApproval"):
        bad.append("invariant violated")
    if bad:
        fail += 1; print("FAIL", c["id"], c["title"], bad, got)
# End-to-end flows (conformance/flows.v0.json) run in the Swift suite; here, check their shape.
OPS = {"propose", "note", "execute", "approve", "decline", "advance", "writeFile", "expectFile", "restore", "verifyReceipts", "tamperReceipt",
       "link", "expectPages", "snapshot", "expectSnapshot", "expectOutsideUntouched", "expectOutput", "expectZipEntries"}
OUTCOMES = {"completed", "needsConfirmation", "denied", "paused", "planError", "failed"}
FILE_TOOLS = {"file.readText", "file.rename", "file.move", "file.trash", "file.createFolder", "file.createText", "file.overwrite",
              "file.copy", "file.list", "file.search", "file.findDuplicates", "file.compress",
              "pdf.readText", "pdf.merge", "pdf.split", "pdf.rotate"}
flows = json.load(open(root / "conformance/flows.v0.json"))["flows"]
seen = set()
for f in flows:
    if f["id"] in seen: print("duplicate flow", f["id"]); fail += 1
    seen.add(f["id"])
    for op in f["ops"]:
        if op.get("op") not in OPS: print("bad op", f["id"], op); fail += 1
        if op.get("op") == "propose" and op.get("tool") not in FILE_TOOLS: print("unknown flow tool", f["id"], op.get("tool")); fail += 1
        if op.get("op") == "execute":
            o = op["expect"]["outcome"]
            if o not in OUTCOMES and not o.startswith("rejected:"): print("bad outcome", f["id"], o); fail += 1
# The committed suites must be what their generators write (run here so CI needs no extra step).
import subprocess
if subprocess.run([sys.executable, "-I", str(pathlib.Path(__file__).resolve().parent / "check_generated.py"), str(root)]).returncode != 0:
    fail += 1
total = len(cases) + len(flows)
if total < 300: print(f"conformance suite has {total} scenarios; the M5 gate is 300"); fail += 1
print(f"{len(cases)} cases, {len(flows)} flows, {len(tools)} tool fixtures, {fail} failures")
sys.exit(1 if fail else 0)
