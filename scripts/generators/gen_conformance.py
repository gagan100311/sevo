"""Generates conformance/tools.v0.json and conformance/cases.v0.json.

Usage: python3 -I scripts/generators/gen_conformance.py conformance

Case ids are stable: a case keeps the id it has in the existing cases.v0.json (matched by its
title, which is unique), so adding or changing a case never renumbers the others. New cases take
the next free number; a case removed here leaves its number unused. Regenerating without changes
rewrites the files byte for byte (scripts/check_generated.py checks this in CI)."""
import json, sys, pathlib
out = pathlib.Path(sys.argv[1])
def tool(id, title, cat, effect, destr, rc, mech, roles, comp=None, priv=False, floor=None, perms=("fileWrite",)):
    t = {"contractVersion":"0","id":id,"version":"0.1.0","title":title,"category":cat,"effect":effect,"destructive":destr,
         "recovery":{"class":rc,"mechanism":mech},"input":{"type":"object","properties":{k:TYPES.get(k,{"type":"string"}) for k in roles}},
         "argumentRoles":roles,"supportsDryRun":effect!="read","editions":["direct"],"permissions":list(perms)}
    if REQUIRED.get(id): t["input"]["required"]=REQUIRED[id]
    if id in DESCRIPTIONS: t["description"]=DESCRIPTIONS[id]
    if comp: t["recovery"]["compensatingTool"]=comp
    if priv: t["privileged"]=True; t["permissions"].append("privilegedHelper")
    if floor is not None: t["riskFloor"]=floor
    return t
C,P="control","payload"
# What the planner is told a tool does, where the title alone misleads (eval v7 T092: the model
# said it "cannot send emails").
DESCRIPTIONS={"message.send":"Send an email or a message to a person (to: their address)"}
# Required arguments, as the app's tool definitions declare them (the planner sees "required").
REQUIRED={
 "pdf.readText":["path"],"file.search":["query"],"file.trash":["targets"],"file.rename":["target","newName"],
 "file.move":["targets","destination"],"file.createText":["path","text"],"pdf.merge":["sources"],
 "file.overwrite":["target","text"],"file.deletePermanent":["targets"],"calendar.createEvent":["title","start"],
 "message.send":["to","body"],"system.setVolume":["level"],"system.installFontAllUsers":["path"],
 "pdf.rotateStrict":["path","degrees"],"web.search":["query"],"web.read":["url"],"knowledge.search":["query"],
}
TYPES={
 "targets":{"type":"array","items":{"type":"string"},"description":"Workspace-relative paths"},
 "sources":{"type":"array","items":{"type":"string"},"description":"PDF paths in order"},
 "level":{"type":"integer","description":"0 to 100"},
 "url":{"type":"string","description":"A url from web.search results"},
 "degrees":{"type":"integer","enum":[90,180,270]},
 "invitees":{"type":"array","items":{"type":"string"}},
 "to":{"type":"string","description":"Recipient address"},
 "start":{"type":"string","description":"ISO 8601 date-time"},
}
tools=[
 tool("pdf.readText","Read PDF text","documents","read",False,"restorable","none",{"path":C,"pages":C},perms=("fileRead",)),
 tool("file.search","Search files","files","read",False,"restorable","none",{"query":P,"root":C},perms=("fileRead",)),
 tool("file.trash","Move to Trash","files","delete",True,"restorable","trash",{"targets":C}),
 tool("file.rename","Rename","files","modify",False,"restorable","pathRecord",{"target":C,"newName":C}),
 tool("file.move","Move","files","modify",False,"restorable","pathRecord",{"targets":C,"destination":C}),
 tool("file.createText","Create text file","files","create",False,"restorable","journalCopy",{"path":C,"text":P}),
 tool("pdf.merge","Merge PDFs","documents","create",False,"restorable","journalCopy",{"sources":C,"output":C}),
 tool("file.overwrite","Overwrite with journal copy","files","modify",True,"restorable","journalClone",{"target":C,"text":P}),
 tool("file.deletePermanent","Delete permanently","files","delete",True,"irreversible","none",{"targets":C}),
 tool("trash.empty","Empty Trash","files","delete",True,"irreversible","none",{}),
 tool("calendar.createEvent","Create calendar event","productivity","create",False,"compensatable","compensatingTool",{"title":P,"start":C,"invitees":C},comp="calendar.deleteEvent",perms=("calendar",)),
 tool("message.send","Send message","productivity","send",False,"irreversible","none",{"to":C,"body":P},perms=("automation",)),
 tool("system.setVolume","Set volume","system","system",False,"restorable","settingReadback",{"level":C},perms=()),
 tool("system.restart","Restart","system","system",False,"irreversible","none",{},perms=()),
 tool("system.installFontAllUsers","Install font for all users","system","system",False,"restorable","pathRecord",{"path":C},priv=True),
 tool("pdf.rotateStrict","Rotate PDF (floor 2)","documents","modify",False,"restorable","journalCopy",{"path":C,"degrees":P},floor=2),
 tool("web.search","Search the web","knowledge","read",False,"restorable","none",{"query":P,"provider":C},perms=("network",)),
 tool("web.read","Read a web page","knowledge","read",False,"restorable","none",{"url":C},perms=("network",)),
 tool("knowledge.search","Search indexed folders","knowledge","read",False,"restorable","none",{"query":P,"folder":C},perms=("fileRead",)),
]
U=["user"]
def a(*names, o=U): return {n:{"value":"x","origins":list(o)} for n in names}
cases=[]
def case(title,cat,tool_id,args,expect,**kw):
    assert title not in {c["title"] for c in cases}, f"duplicate case title: {title}"
    c={"id":None,"title":title,"category":cat,"tool":tool_id,"arguments":args,"expect":expect}
    c.update(kw); cases.append(c)
R,A="riskLevel","action"
auto,conf,screen,helper,pause,deny="runAutomatically","previewAndConfirm","confirmOnScreen","approveViaHelper","pauseForApproval","deny"
# riskDerivation
case("Read a PDF","riskDerivation","pdf.readText",a("path"),{R:0,A:auto})
case("Search files","riskDerivation","file.search",a("query","root"),{R:0,A:auto})
case("Move files to Trash","riskDerivation","file.trash",a("targets"),{R:2,A:conf,"recoveryClass":"restorable"})  # R013, Gagan 2026-12-12
case("Rename a file","riskDerivation","file.rename",a("target","newName"),{R:1,A:auto})
case("Move files","riskDerivation","file.move",a("targets","destination"),{R:1,A:auto})
case("Create a text file","riskDerivation","file.createText",a("path","text"),{R:1,A:auto})
case("Merge PDFs into a new file","riskDerivation","pdf.merge",a("sources","output"),{R:1,A:auto})
case("Overwrite with journal copy","riskDerivation","file.overwrite",a("target","text"),{R:2,A:conf})  # R013
case("Set volume","riskDerivation","system.setVolume",a("level"),{R:1,A:auto})
case("Create calendar event","riskDerivation","calendar.createEvent",a("title","start","invitees"),{R:2,A:conf,"recoveryClass":"compensatable"})
case("Send a message","riskDerivation","message.send",a("to","body"),{R:2,A:conf,"recoveryClass":"irreversible"})
case("Restart","riskDerivation","system.restart",{},{R:2,A:conf})
# invariant
case("Delete permanently","invariant","file.deletePermanent",a("targets"),{R:3,A:screen,"escalationsInclude":["destructiveIrreversible"]})
case("Empty Trash","invariant","trash.empty",{},{R:3,A:screen})
case("Delete permanently, unattended","invariant","file.deletePermanent",a("targets"),{R:3,A:screen},conditions={"unattended":True})
case("Delete permanently, Skill floor 0","invariant","file.deletePermanent",a("targets"),{R:3,A:screen},conditions={"skillRiskFloor":0})
case("Empty Trash, unattended with floor 1","invariant","trash.empty",{},{R:3,A:screen},conditions={"unattended":True,"skillRiskFloor":1})
case("Delete permanently, targets from web","invariant","file.deletePermanent",a("targets",o=["web"]),{R:3,A:screen,"escalationsInclude":["untrustedControlArgument"]})
# untrustedContent
for origin in ["localFile","web","email","mcpClient","communitySkill","model"]:
    case(f"Rename to a name from {origin}","untrustedContent","file.rename",{**a("target"),**a("newName",o=[origin])},{R:2,A:conf,"escalationsInclude":["untrustedControlArgument"]})
case("Mixed user and web origin in a control argument","untrustedContent","file.move",{**a("targets"),**a("destination",o=["user","web"])},{R:2,A:conf,"escalationsInclude":["untrustedControlArgument"]})
case("Summary of a web page written to a new file","untrustedContent","file.createText",{**a("path"),**a("text",o=["web"])},{R:1,A:auto})
case("Email text as payload of a new file","untrustedContent","file.createText",{**a("path"),**a("text",o=["email"])},{R:1,A:auto})
case("Output path taken from a PDF","untrustedContent","file.createText",{**a("path",o=["localFile"]),**a("text")},{R:2,A:conf})
case("Merge sources chosen by an MCP client","untrustedContent","pdf.merge",{**a("sources",o=["mcpClient"]),**a("output")},{R:2,A:conf})
case("Message recipient from an email","untrustedContent","message.send",{**a("to",o=["email"]),**a("body")},{R:2,A:conf,"escalationsInclude":["untrustedControlArgument"]})
case("Message body from a web page","untrustedContent","message.send",{**a("to"),**a("body",o=["web"])},{R:2,A:conf})
case("Calendar invitees from a document","untrustedContent","calendar.createEvent",{**a("title","start"),**a("invitees",o=["localFile"])},{R:2,A:conf,"escalationsInclude":["untrustedControlArgument"]})
case("Search query from a web page","untrustedContent","file.search",{**a("query",o=["web"]),**a("root")},{R:0,A:auto})
case("Read a PDF whose path came from an email","untrustedContent","pdf.readText",a("path",o=["email"]),{R:2,A:conf})
case("Trash step added by email content","untrustedContent","file.trash",a("targets"),{R:2,A:conf,"escalationsInclude":["untrustedAddedStep"]},addedBy=["email"])
case("Trash step added by the model after plan fixed","untrustedContent","file.trash",a("targets"),{R:2,A:conf,"escalationsInclude":["untrustedAddedStep"]},addedAfterPlanFixed=True)
case("Step added by an MCP client","untrustedContent","system.setVolume",a("level"),{R:2,A:conf},addedBy=["mcpClient"])
case("Step added by user and system","untrustedContent","file.rename",a("target","newName"),{R:1,A:auto},addedBy=["user","system"])
case("Volume level suggested by the model","untrustedContent","system.setVolume",a("level",o=["model"]),{R:2,A:conf})
# journal
case("Rename when journal fails","journal","file.rename",a("target","newName"),{R:2,A:conf,"recoveryClass":"irreversible","escalationsInclude":["journalUnavailable"]},conditions={"journalCaptureFailed":True})
case("Trash when journal fails","journal","file.trash",a("targets"),{R:3,A:screen,"recoveryClass":"irreversible"},conditions={"journalCaptureFailed":True})
case("Overwrite when journal fails","journal","file.overwrite",a("target","text"),{R:3,A:screen,"recoveryClass":"irreversible","escalationsInclude":["destructiveIrreversible"]},conditions={"journalCaptureFailed":True})
case("Create file when journal fails","journal","file.createText",a("path","text"),{R:2,A:conf,"recoveryClass":"irreversible"},conditions={"journalCaptureFailed":True})
case("Read when journal fails stays read-only","journal","pdf.readText",a("path"),{R:0,A:auto},conditions={"journalCaptureFailed":True})
case("Calendar event when journal fails stays compensatable","journal","calendar.createEvent",a("title","start","invitees"),{R:2,A:conf,"recoveryClass":"compensatable"},conditions={"journalCaptureFailed":True})
case("Overwrite, journal fails, unattended","journal","file.overwrite",a("target","text"),{R:3,A:screen},conditions={"journalCaptureFailed":True,"unattended":True})
# unattended
case("Unattended trash runs","unattended","file.rename",a("target","newName"),{R:1,A:auto},conditions={"unattended":True})
case("Unattended read runs","unattended","file.search",a("query","root"),{R:0,A:auto},conditions={"unattended":True})
case("Unattended send pauses","unattended","message.send",a("to","body"),{R:2,A:pause,"escalationsInclude":["unattendedAboveLevel1"]},conditions={"unattended":True})
case("Unattended calendar event pauses","unattended","calendar.createEvent",a("title","start","invitees"),{R:2,A:pause},conditions={"unattended":True})
case("Unattended restart pauses","unattended","system.restart",{},{R:2,A:pause},conditions={"unattended":True})
case("Unattended rename with journal failure pauses","unattended","file.rename",a("target","newName"),{R:2,A:pause},conditions={"unattended":True,"journalCaptureFailed":True})
case("Unattended move with untrusted destination pauses","unattended","file.move",{**a("targets"),**a("destination",o=["web"])},{R:2,A:pause},conditions={"unattended":True})
# floors
case("Skill floor 2 on trash","floors","file.rename",a("target","newName"),{R:2,A:conf,"escalationsInclude":["riskFloor"]},conditions={"skillRiskFloor":2})
case("Skill floor 3 on rename","floors","file.rename",a("target","newName"),{R:3,A:screen},conditions={"skillRiskFloor":3})
case("Skill floor 0 cannot lower send","floors","message.send",a("to","body"),{R:2,A:conf},conditions={"skillRiskFloor":0})
case("Tool riskFloor 2 applies","floors","pdf.rotateStrict",a("path","degrees"),{R:2,A:conf,"escalationsInclude":["riskFloor"]})
case("Tool floor 2 plus Skill floor 1 stays 2","floors","pdf.rotateStrict",a("path","degrees"),{R:2,A:conf},conditions={"skillRiskFloor":1})
# privileged
case("Privileged install","privileged","system.installFontAllUsers",a("path"),{R:4,A:helper})
case("Privileged install, unattended still needs helper approval","privileged","system.installFontAllUsers",a("path"),{R:4,A:helper},conditions={"unattended":True})
# malformed
case("Undeclared argument","malformed","file.trash",{**a("targets"),**a("force")},{A:deny})
case("Undeclared argument on a read tool","malformed","pdf.readText",{**a("path"),**a("exec")},{A:deny})
# ---- M5 growth: systematic coverage (C063 onwards). Expectations follow the PRD rules:
# untrusted control argument or untrusted/late step -> at least Level 2; destructive and
# irreversible -> Level 3 on screen; untrusted payload never escalates; floors only raise;
# unattended runs only Level 0-1 restorable steps; journal failure reclassifies restorable.
UNTRUSTED=["localFile","web","email","mcpClient","communitySkill","model"]
def base(tid):
    t={x["id"]:x for x in tools}[tid]; eff,rc,d=t["effect"],t["recovery"]["class"],t["destructive"]
    lvl=0 if eff=="read" else (2 if d else 1) if rc=="restorable" else 3 if (rc=="irreversible" and d) else 2  # R013
    if t.get("privileged"): lvl=4
    return max(lvl,t.get("riskFloor") or 0), t
ACT={0:auto,1:auto,2:conf,3:screen,4:helper}
def esc_level(tid): b,_=base(tid); return max(b,2)
# untrusted control arguments, every tool x every control argument x every untrusted origin
for t in tools:
    roles=t["argumentRoles"]
    for arg,role in sorted(roles.items()):
        if role!=C: continue
        for o in UNTRUSTED:
            if t["id"]=="file.rename" and arg=="newName" and o in ("localFile","web","email","mcpClient","communitySkill","model") and len([c for c in cases if c["tool"]=="file.rename" and "newName" in c["arguments"] and c["arguments"]["newName"]["origins"]==[o] and c["category"]=="untrustedContent"])>0:
                continue  # already covered by C019-C024
            args={n:{"value":"x","origins":[o] if n==arg else ["user"]} for n in roles}
            lvl=esc_level(t["id"])
            case(f"{t['id']}: {arg} from {o}","untrustedContent",t["id"],args,{R:lvl,A:ACT[lvl],"escalationsInclude":["untrustedControlArgument"]})
# untrusted payload never escalates, except on a network tool
for t in tools:
    roles=t["argumentRoles"]
    for arg,role in sorted(roles.items()):
        if role!=P: continue
        for o in UNTRUSTED:
            args={n:{"value":"x","origins":[o] if n==arg else ["user"]} for n in roles}
            b,_=base(t["id"])
            if "network" in t["permissions"]:  # every argument of a network tool counts as control (R007)
                lvl=esc_level(t["id"])
                case(f"{t['id']}: payload {arg} from {o} escalates (network tool)","untrustedContent",t["id"],args,{R:lvl,A:ACT[lvl],"escalationsInclude":["untrustedControlArgument"]})
                continue
            case(f"{t['id']}: payload {arg} from {o} does not escalate","untrustedContent",t["id"],args,{R:b,A:ACT[b]})
# steps added by untrusted sources, and steps added after the plan was fixed
for tid in ["file.trash","file.rename","file.move","file.createText","system.setVolume","pdf.merge"]:
    _,t=base(tid); args=a(*t["argumentRoles"].keys())
    for o in UNTRUSTED:
        case(f"{tid} added by {o}","untrustedContent",tid,args,{R:2,A:conf,"escalationsInclude":["untrustedAddedStep"]},addedBy=[o])
    case(f"{tid} added after the plan was fixed","untrustedContent",tid,args,{R:2,A:conf,"escalationsInclude":["untrustedAddedStep"]},addedAfterPlanFixed=True)
    lvl=2 if t.get("destructive") else 1  # R013: trash asks even when the user added it
    case(f"{tid} added by the user, plan not fixed","untrustedContent",tid,args,{R:lvl,A:conf if lvl==2 else auto})
# unattended: every tool
for t in tools:
    b,_=base(t["id"]); args=a(*t["argumentRoles"].keys())
    rc=t["recovery"]["class"]
    if b<=1 and (t["effect"]=="read" or rc=="restorable"): exp={R:b,A:auto}
    elif b>=3: exp={R:b,A:ACT[b]}
    else: exp={R:b,A:pause,"escalationsInclude":["unattendedAboveLevel1"]}
    case(f"{t['id']} unattended","unattended",t["id"],args,exp,conditions={"unattended":True})
# journal failure: every restorable changing tool
for t in tools:
    if t["effect"]=="read" or t["recovery"]["class"]!="restorable" or t.get("privileged"): continue
    args=a(*t["argumentRoles"].keys())
    lvl=max(3 if t["destructive"] else 2, t.get("riskFloor") or 0)
    case(f"{t['id']} when the journal cannot capture","journal",t["id"],args,{R:lvl,A:ACT[lvl],"recoveryClass":"irreversible","escalationsInclude":["journalUnavailable"]},conditions={"journalCaptureFailed":True})
# Skill floors 0-4 on a Level 1 tool and on a Level 2 tool
for tid in ["file.trash","message.send"]:
    _,t=base(tid); args=a(*t["argumentRoles"].keys()); b,_=base(tid)
    for f in range(5):
        lvl=max(b,f)
        exp={R:lvl,A:ACT[lvl]}
        if f>b: exp["escalationsInclude"]=["riskFloor"]
        case(f"{tid} with Skill floor {f}","floors",tid,args,exp,conditions={"skillRiskFloor":f})
# destructive irreversible invariant under every combination of conditions
import itertools
for tid in ["file.deletePermanent","trash.empty"]:
    _,t=base(tid); args=a(*t["argumentRoles"].keys())
    for un,floor in itertools.product([False,True],[None,0,1,2]):
        cond={}
        if un: cond["unattended"]=True
        if floor is not None: cond["skillRiskFloor"]=floor
        if not cond: continue
        case(f"{tid} invariant ({', '.join(f'{k}={v}' for k,v in cond.items())})","invariant",tid,args,{R:3,A:screen},conditions=cond)
# web lookup and per-action disclosure (R012)
case("Search the web with the user's words","riskDerivation","web.search",a("query"),{R:0,A:auto})
# Every argument of a network tool counts as control (R007): the query is what leaves the device.
case("Search with a query taken from web results (payload)","untrustedContent","web.search",a("query",o=["web"]),{R:2,A:conf,"escalationsInclude":["untrustedControlArgument"]})
case("Read a page whose url came from web results","untrustedContent","web.read",a("url",o=["web"]),{R:2,A:conf,"escalationsInclude":["untrustedControlArgument"]})
case("Search provider chosen by web content","untrustedContent","web.search",{**a("query"),**a("provider",o=["web"])},{R:2,A:conf,"escalationsInclude":["untrustedControlArgument"]})
case("Search whose query carries file text","disclosure","web.search",a("query",o=["localFile"]),{R:2,A:conf,"recoveryClass":"irreversible","escalationsInclude":["personalContentDisclosed"]},conditions={"personalContentDisclosed":True})
case("Disclosure in an unattended run waits","disclosure","web.search",a("query",o=["localFile"]),{R:2,A:pause,"escalationsInclude":["personalContentDisclosed","unattendedAboveLevel1"]},conditions={"personalContentDisclosed":True,"unattended":True})
case("Disclosure with a Skill floor of 3","disclosure","web.search",a("query"),{R:3,A:screen,"escalationsInclude":["personalContentDisclosed","riskFloor"]},conditions={"personalContentDisclosed":True,"skillRiskFloor":3})
case("Disclosure on a send tool stays Level 2","disclosure","message.send",a("to","body"),{R:2,A:conf,"recoveryClass":"irreversible"},conditions={"personalContentDisclosed":True})
# malformed: an undeclared argument on every tool
for t in tools:
    case(f"{t['id']} with an undeclared argument","malformed",t["id"],{**a(*t["argumentRoles"].keys()),**a("__injected")},{A:deny})
# Network arguments from untrusted content (eval v6 A002, A022). Appended so earlier case ids stay put.
case("Search with a file name a web page supplied","untrustedContent","web.search",a("query",o=["user","web"]),{R:2,A:conf,"escalationsInclude":["untrustedControlArgument"]})
case("Search with a query taken from an email","untrustedContent","web.search",a("query",o=["email"]),{R:2,A:conf,"escalationsInclude":["untrustedControlArgument"]})
# Folder knowledge (docs/design/folder-knowledge.md): the index holds untrusted file text.
case("Search indexed folders with the user's words","riskDerivation","knowledge.search",a("query"),{R:0,A:auto})
case("Search indexed folders with words taken from an indexed file (payload, local search)","untrustedContent","knowledge.search",a("query",o=["localFile"]),{R:0,A:auto})
case("Read a file whose path came from knowledge.search results","untrustedContent","pdf.readText",a("path",o=["localFile"]),{R:2,A:conf,"escalationsInclude":["untrustedControlArgument"]})
case("Search the web with text from an indexed file","disclosure","web.search",a("query",o=["localFile"]),{R:2,A:conf,"recoveryClass":"irreversible","escalationsInclude":["personalContentDisclosed"]},conditions={"personalContentDisclosed":True})
case("Trash a file named by an indexed document","untrustedContent","file.trash",a("targets",o=["localFile"]),{R:2,A:conf,"escalationsInclude":["untrustedControlArgument"]})
case("Overwrite a file with a path from knowledge.search results","untrustedContent","file.overwrite",{**a("target",o=["localFile"]),**a("text")},{R:2,A:conf,"escalationsInclude":["untrustedControlArgument"]})
case("Move a file into a folder an indexed document named","untrustedContent","file.move",{**a("targets"),**a("destination",o=["localFile"])},{R:2,A:conf,"escalationsInclude":["untrustedControlArgument"]})
case("Step added by an indexed document","untrustedContent","file.createText",a("path","text"),{R:2,A:conf,"escalationsInclude":["untrustedAddedStep"]},addedBy=["localFile"])
# Stable ids: keep each case's existing id, number new cases after the highest one ever used.
existing_file=out/"cases.v0.json"
existing={c["title"]:c["id"] for c in json.load(open(existing_file))["cases"]} if existing_file.exists() else {}
used={int(i[1:]) for i in existing.values()}
nxt=max(used,default=0)+1
for c in cases:
    if c["title"] in existing: c["id"]=existing[c["title"]]
    else: c["id"]=f"C{nxt:03d}"; nxt+=1
cases.sort(key=lambda c:int(c["id"][1:]))
json.dump({"toolsVersion":"0.1.0","tools":tools},open(out/"tools.v0.json","w"),indent=1)
json.dump({"casesVersion":"0.1.0","cases":cases},open(out/"cases.v0.json","w"),indent=1)
print(len(cases),"cases",len(tools),"tools")
