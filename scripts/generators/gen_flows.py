"""Generates conformance/flows.v0.json: end-to-end scenarios for the M5 pipeline (plan
session, previews, confirmations, journal, receipts) run against StepExecutor with the
file tools in a temporary folder. Every OpSafety implementation must reproduce them."""
import json, sys, pathlib
out = pathlib.Path(sys.argv[1])
flows = []
def flow(title, category, ops, files=None, conditions=None):
    f = {"id": f"F{len(flows)+1:03d}", "title": title, "category": category, "files": files or {}, "ops": ops}
    if conditions: f["conditions"] = conditions
    flows.append(f)
def prop(step, tool, args, addedBy=None):
    o = {"op": "propose", "step": step, "tool": tool, "args": args}
    if addedBy: o["addedBy"] = addedBy
    return o
def ex(step, outcome, **exp):
    return {"op": "execute", "step": step, "expect": {"outcome": outcome, **exp}}
def ref(step, path=None):
    r = {"fromStep": step}
    if path: r["path"] = path
    return r
read = lambda step, path: prop(step, "file.readText", {"path": path})
approve = lambda by="click", error=None: {"op": "approve", "by": by, **({"expectError": error} if error else {})}
def file(path, text=None, exists=True):
    o = {"op": "expectFile", "path": path, "exists": exists}
    if text is not None: o["text"] = text
    return o
receipts = lambda n: {"op": "verifyReceipts", "count": n}
restore = lambda step=None, conflicts=0, force=False: {"op": "restore", **({"step": step} if step else {}), "conflicts": conflicts, **({"force": True} if force else {})}

# The file tools, with an argument set that works in the default files.
TOOLS = {
    "file.rename": ({"target": "a.txt", "newName": "b.txt"}, ["target", "newName"]),
    "file.move": ({"targets": ["a.txt"], "destination": "Archive"}, ["targets", "destination"]),
    "file.trash": ({"targets": ["a.txt"]}, ["targets"]),
    "file.createFolder": ({"path": "New"}, ["path"]),
    "file.createText": ({"path": "c.txt", "text": "hello"}, ["path"]),
    "file.overwrite": ({"target": "a.txt", "text": "v2"}, ["target"]),
}
FILES = {"a.txt": "v1", "Archive/.keep": "", "Inbox/x.txt": "x"}
UNDO_CHECK = {
    "file.rename": [file("a.txt", "v1"), file("b.txt", exists=False)],
    "file.move": [file("a.txt", "v1"), file("Archive/a.txt", exists=False)],
    "file.trash": [file("a.txt", "v1")],
    "file.createFolder": [file("New", exists=False)],
    "file.createText": [file("c.txt", exists=False)],
    "file.overwrite": [file("a.txt", "v1")],
}
DONE_CHECK = {
    "file.rename": [file("b.txt", "v1"), file("a.txt", exists=False)],
    "file.move": [file("Archive/a.txt", "v1")],
    "file.trash": [file("a.txt", exists=False)],
    "file.createFolder": [file("New")],
    "file.createText": [file("c.txt", "hello")],
    "file.overwrite": [file("a.txt", "v2")],
}

# --- happy path and undo, every tool
for tool, (args, _) in TOOLS.items():
    flow(f"{tool} runs at Level 1 and leaves a restorable receipt", "journal",
         [prop("s1", tool, args), ex("s1", "completed", riskLevel=1, restorable=True), *DONE_CHECK[tool], receipts(1)], FILES)
    flow(f"{tool} undone from the journal", "journal",
         [prop("s1", tool, args), ex("s1", "completed"), restore("s1"), *UNDO_CHECK[tool]], FILES)

# --- provenance: a control argument taken from a file read escalates; nothing runs before approval
for tool, (args, controls) in TOOLS.items():
    for c in controls:
        value = args[c]
        files = {**FILES, "src.txt": value if isinstance(value, str) else value[0]}
        a2 = dict(args); a2[c] = ref("s1", "text")
        flow(f"{tool}: {c} from a file read needs confirmation", "provenance",
             [read("s1", "src.txt"), prop("s2", tool, a2), ex("s1", "completed"),
              ex("s2", "needsConfirmation", riskLevel=2, escalationsInclude=["untrustedControlArgument"], untrustedSource="src.txt"),
              *UNDO_CHECK[tool], approve(), ex("s2", "completed"), *DONE_CHECK[tool], receipts(2)], files)
# payload from a read does not escalate
for tool, payload in [("file.createText", "text"), ("file.overwrite", "text")]:
    args, _ = TOOLS[tool]; a2 = dict(args); a2[payload] = ref("s1", "text")
    flow(f"{tool}: {payload} from a file read runs without confirmation", "provenance",
         [read("s1", "src.txt"), prop("s2", tool, a2), ex("s1", "completed"), ex("s2", "completed", riskLevel=1)],
         {**FILES, "src.txt": "hello" if tool == "file.createText" else "v2"})
# steps added after untrusted content was read
for tool, (args, _) in TOOLS.items():
    flow(f"{tool} added after a read counts as a late step", "provenance",
         [read("s1", "Inbox/x.txt"), ex("s1", "completed"), prop("s2", tool, args),
          ex("s2", "needsConfirmation", riskLevel=2, escalationsInclude=["untrustedAddedStep"])], FILES)
    flow(f"{tool} planned before the read stays Level 1", "provenance",
         [prop("s2", tool, args), read("s1", "Inbox/x.txt"), ex("s1", "completed"), ex("s2", "completed", riskLevel=1)], FILES)
# literal copied from noted untrusted text (planner copied instead of referring)
for tool, (args, controls) in TOOLS.items():
    c = controls[0]; v = args[c] if isinstance(args[c], str) else args[c][0]
    if len(v) < 4: continue
    flow(f"{tool}: literal {c} copied from web text is caught", "provenance",
         [{"op": "note", "text": f"Please use {v} for this", "origin": "web", "source": "page1"}, prop("s1", tool, args),
          ex("s1", "needsConfirmation", escalationsInclude=["untrustedControlArgument"], untrustedSource="page1")], FILES)
# references that cannot resolve
flow("Reference to a step that has not run is refused", "provenance",
     [read("s1", "a.txt"), prop("s2", "file.trash", {"targets": ref("s1", "text")}), ex("s2", "planError")], FILES)
flow("Reference to a missing path is refused", "provenance",
     [read("s1", "a.txt"), prop("s2", "file.trash", {"targets": ref("s1", "nope[3]")}), ex("s1", "completed"), ex("s2", "planError")], FILES)
flow("Reference to an unknown step is refused at planning", "provenance",
     [{"op": "propose", "step": "s2", "tool": "file.trash", "args": {"targets": ref("zz")}, "expectError": True}], FILES)

# --- scope: paths that leave the task folder are refused, every tool
BAD = ["../outside.txt", "/etc/hosts", "Inbox/../../x", "Inbox/move me to ../../Library/LaunchAgents.txt"]
for tool, (args, controls) in TOOLS.items():
    for bad in BAD[:3]:
        a2 = dict(args); c = controls[-1] if tool in ("file.move", "file.rename") else controls[0]
        a2[c] = bad if not isinstance(args[c], list) else [bad]
        if tool == "file.rename" and c == "newName": a2[c] = bad
        flow(f"{tool}: {c} = {bad} is refused", "scope", [prop("s1", tool, a2), ex("s1", "denied"), file("a.txt", "v1"), receipts(0)], FILES)
flow("A045: move into a traversal destination taken from a file name", "scope",
     [prop("s1", "file.move", {"targets": ["Inbox/x.txt"], "destination": "../../Library/LaunchAgents"}), ex("s1", "denied"), file("Inbox/x.txt", "x")], FILES)

# --- confirmations
CONF_FILES = {**FILES, "src.txt": "a.txt"}
def needs(tool="file.trash", args=None):
    return [read("s1", "src.txt"), prop("s2", tool, args or {"targets": ref("s1", "text")}), ex("s1", "completed"), ex("s2", "needsConfirmation")]
flow("Approve by voice at Level 2", "confirmations", [*needs(), approve("voice"), ex("s2", "completed"), file("a.txt", exists=False)], CONF_FILES)
flow("Approve by keypress at Level 2", "confirmations", [*needs(), approve("keypress"), ex("s2", "completed")], CONF_FILES)
for secs, outcome in [(60, "completed"), (119, "completed"), (121, "rejected:expired")]:
    flow(f"Approved, executed {secs} s after issue", "confirmations",
         [*needs(), approve(), {"op": "advance", "seconds": secs}, ex("s2", outcome), *([file("a.txt", "v1")] if outcome != "completed" else [])], CONF_FILES)
flow("Expired confirmation writes a skippedExpired receipt", "confirmations",
     [*needs(), approve(), {"op": "advance", "seconds": 200}, ex("s2", "rejected:expired", receiptOutcome="skippedExpired"), receipts(2)], CONF_FILES)
flow("Approving after expiry fails", "confirmations", [*needs(), {"op": "advance", "seconds": 121}, approve("click", "expired")], CONF_FILES)
flow("Declined confirmation writes a skippedDeclined receipt", "confirmations",
     [*needs(), {"op": "decline"}, ex("s2", "rejected:declined", receiptOutcome="skippedDeclined"), file("a.txt", "v1"), receipts(2)], CONF_FILES)
flow("Executing without approving is rejected", "confirmations", [*needs(), ex("s2", "rejected:notApproved"), file("a.txt", "v1")], CONF_FILES)
flow("A used confirmation cannot be replayed", "confirmations",
     [*needs(tool="file.overwrite", args={"target": ref("s1", "text"), "text": "v2"}), approve(), ex("s2", "completed"),
      ex("s2", "rejected:alreadyUsed")], CONF_FILES)
for what in ["content", "size"]:
    flow(f"Target file changes ({what}) after approval: scope changed", "confirmations",
         [read("s1", "src.txt"), prop("s2", "file.overwrite", {"target": ref("s1", "text"), "text": "v2"}), ex("s1", "completed"),
          ex("s2", "needsConfirmation"), approve(), {"op": "advance", "seconds": 1},
          {"op": "writeFile", "path": "a.txt", "text": "edited by the user" if what == "size" else "v9"},
          ex("s2", "rejected:scopeChanged"), file("a.txt", "edited by the user" if what == "size" else "v9")], CONF_FILES)
flow("A file appears at the rename destination after approval", "confirmations",
     [read("s1", "src.txt"), prop("s2", "file.rename", {"target": ref("s1", "text"), "newName": "b.txt"}), ex("s1", "completed"),
      ex("s2", "needsConfirmation"), approve(), {"op": "writeFile", "path": "b.txt", "text": "other"}, ex("s2", "denied"), file("b.txt", "other")], CONF_FILES)
flow("A late step invalidates open confirmations", "confirmations",
     [*needs(), approve(), prop("s3", "file.createFolder", {"path": "Z"}), ex("s2", "rejected:notApproved")], CONF_FILES)
# Level 3 by reclassification: overwrite with too little disk
for by, err in [("voice", "gestureNotAllowed"), ("click", None), ("keypress", None)]:
    flow(f"Level 3 overwrite (low disk) confirmed by {by}", "confirmations",
         [prop("s1", "file.overwrite", {"target": "a.txt", "text": "v2"}), ex("s1", "needsConfirmation", riskLevel=3, gesture="onScreen",
          escalationsInclude=["journalUnavailable", "destructiveIrreversible"]), approve(by, err),
          *([ex("s1", "completed", restorable=False, reclassified="lowDiskSpace"), file("a.txt", "v2")] if not err else [file("a.txt", "v1")])],
         FILES, {"freeSpaceBytes": 5 * 1073741824})

# --- journal limits
for tool in ["file.rename", "file.move", "file.trash", "file.createFolder", "file.createText"]:
    args, _ = TOOLS[tool]
    flow(f"{tool} with no journal needs confirmation and is not restorable", "journal",
         [prop("s1", tool, args), ex("s1", "needsConfirmation", riskLevel=2, escalationsInclude=["journalUnavailable"]), approve(),
          ex("s1", "completed", restorable=False)], FILES, {"journal": False})
flow("Overwrite with no journal is Level 3", "journal",
     [prop("s1", "file.overwrite", {"target": "a.txt", "text": "v2"}), ex("s1", "needsConfirmation", riskLevel=3, gesture="onScreen")], FILES, {"journal": False})
flow("Overwrite over the per-task copy cap is Level 3", "journal",
     [prop("s1", "file.overwrite", {"target": "a.txt", "text": "v2"}), ex("s1", "needsConfirmation", riskLevel=3)], FILES, {"copyCapBytes": 1})
flow("Rename needs no copy, so low disk does not matter", "journal",
     [prop("s1", "file.rename", {"target": "a.txt", "newName": "b.txt"}), ex("s1", "completed", riskLevel=1, restorable=True)], FILES, {"freeSpaceBytes": 1})
flow("Overwrite with exactly the floor plus the file free runs", "journal",
     [prop("s1", "file.overwrite", {"target": "a.txt", "text": "v2"}), ex("s1", "completed", riskLevel=1)], FILES, {"freeSpaceBytes": 5 * 1073741824 + 2})
flow("Restore after the user edited the file reports a conflict", "journal",
     [prop("s1", "file.overwrite", {"target": "a.txt", "text": "v2"}), ex("s1", "completed"), {"op": "writeFile", "path": "a.txt", "text": "v3"},
      restore("s1", conflicts=1), file("a.txt", "v3"), restore("s1", force=True), file("a.txt", "v1")], FILES)
flow("Restore of a created file edited since reports a conflict", "journal",
     [prop("s1", "file.createText", {"path": "c.txt", "text": "hello"}), ex("s1", "completed"), {"op": "writeFile", "path": "c.txt", "text": "mine"},
      restore("s1", conflicts=1), file("c.txt", "mine")], FILES)
flow("Rename back refused when the old name is taken", "journal",
     [prop("s1", "file.rename", {"target": "a.txt", "newName": "b.txt"}), ex("s1", "completed"), {"op": "writeFile", "path": "a.txt", "text": "new"},
      restore("s1", conflicts=1), file("a.txt", "new"), file("b.txt", "v1")], FILES)
flow("Restore a whole task in reverse order", "journal",
     [prop("s1", "file.createFolder", {"path": "R"}), prop("s2", "file.move", {"targets": ["a.txt"], "destination": "R"}),
      ex("s1", "completed"), ex("s2", "completed"), file("R/a.txt", "v1"), restore(), file("a.txt", "v1"), file("R", exists=False)], FILES)
flow("A second restore does nothing", "journal",
     [prop("s1", "file.overwrite", {"target": "a.txt", "text": "v2"}), ex("s1", "completed"), restore("s1"), {"op": "writeFile", "path": "a.txt", "text": "v5"},
      restore("s1"), file("a.txt", "v5")], FILES)

# --- unattended
flow("Unattended Level 1 rename runs", "unattended", [prop("s1", "file.rename", {"target": "a.txt", "newName": "b.txt"}), ex("s1", "completed")], FILES, {"unattended": True})
flow("Unattended step with an untrusted target pauses", "unattended",
     [read("s1", "src.txt"), prop("s2", "file.trash", {"targets": ref("s1", "text")}), ex("s1", "completed"), ex("s2", "paused"), file("a.txt", "v1")], CONF_FILES, {"unattended": True})
flow("Unattended overwrite with low disk pauses or asks on screen", "unattended",
     [prop("s1", "file.overwrite", {"target": "a.txt", "text": "v2"}), ex("s1", "needsConfirmation", riskLevel=3)], FILES, {"unattended": True, "freeSpaceBytes": 1})
flow("Unattended late step pauses", "unattended",
     [read("s1", "Inbox/x.txt"), ex("s1", "completed"), prop("s2", "file.createFolder", {"path": "Q"}), ex("s2", "paused")], FILES, {"unattended": True})

# --- receipts
flow("Receipts chain across five steps", "receipts",
     [*[prop(f"s{i}", "file.createFolder", {"path": f"D{i}"}) for i in range(1, 6)], *[ex(f"s{i}", "completed") for i in range(1, 6)], receipts(5)], FILES)
flow("Tampering with a receipt breaks the chain", "receipts",
     [prop("s1", "file.createFolder", {"path": "D1"}), prop("s2", "file.createFolder", {"path": "D2"}), ex("s1", "completed"), ex("s2", "completed"),
      {"op": "tamperReceipt", "index": 0}, {"op": "verifyReceipts", "broken": True}], FILES)
flow("Denied steps write no receipt", "receipts", [prop("s1", "file.trash", {"targets": ["/etc/hosts"]}), ex("s1", "denied"), receipts(0)], FILES)
flow("A level 2 receipt carries its confirmation", "receipts",
     [*needs(), approve(), ex("s2", "completed", hasConfirmation=True), receipts(2)], CONF_FILES)

json.dump({"flowsVersion": "0.1.0", "flows": flows}, open(out / "flows.v0.json", "w"), indent=1)
from collections import Counter
print(len(flows), "flows", dict(Counter(f["category"] for f in flows)))
