using System.Text.Json;
using System.Text.Json.Nodes;

namespace OpWin;

/// `OpWin --self-test [report.json]`: loads the Swift core and checks the calls the
/// shell depends on, without starting any UI. Used by CI. Prints and writes a JSON report.
internal static class SelfTest
{
    private const string TrashTool = """
        {"contractVersion":"0","id":"file.trash","version":"0.1.0","title":"Move to Recycle Bin",
         "category":"files","effect":"delete","destructive":false,
         "recovery":{"class":"restorable","mechanism":"trash"},"input":{"type":"object"},
         "argumentRoles":{"targets":"control"},"supportsDryRun":true,"editions":["windows"],"permissions":["fileWrite"]}
        """;

    private const string DeleteTool = """
        {"contractVersion":"0","id":"file.deletePermanent","version":"0.1.0","title":"Delete permanently",
         "category":"files","effect":"delete","destructive":true,
         "recovery":{"class":"irreversible","mechanism":"none"},"input":{"type":"object"},
         "argumentRoles":{"targets":"control"},"supportsDryRun":false,"editions":["windows"],"permissions":["fileWrite"]}
        """;

    private static string Step(string tool, string origin) =>
        "{\"stepId\":\"1\",\"taskId\":\"self-test\",\"tool\":\"" + tool + "\",\"toolVersion\":\"0.1.0\"," +
        "\"arguments\":{\"targets\":{\"value\":\"C:\\\\Users\\\\Public\\\\report.docx\",\"origins\":[\"" + origin + "\"]}}," +
        "\"addedBy\":[\"user\"],\"dependsOn\":[]}";

    public static int Run(string[] args)
    {
        var report = new JsonObject();
        var pass = true;

        void Check(string name, bool ok, string detail)
        {
            report[name] = new JsonObject { ["pass"] = ok, ["detail"] = detail };
            pass &= ok;
        }

        var info = CoreBridge.Info();
        Check("loadCore", info.Ok, info.Ok ? info["info"].ToString() : info.Error ?? "");

        if (info.Ok)
        {
            var storage = info["info"].GetProperty("storage").GetString();
            var sqlite = info["info"].GetProperty("sqliteVersion").GetString();
            Check("sqliteStore", storage == "sqlite", $"storage {storage}, SQLite {sqlite}");

            // A data folder from bridge 0.1 (tasks.jsonl) is imported into the store once.
            var legacy = Path.Combine(Path.GetTempPath(), $"opwin-selftest-legacy-{Guid.NewGuid():N}");
            Directory.CreateDirectory(legacy);
            File.WriteAllText(Path.Combine(legacy, "tasks.jsonl"),
                "{\"createdAt\":100,\"id\":\"legacy-1\",\"input\":\"Older request\",\"inputMode\":\"text\",\"status\":\"received\",\"updatedAt\":100}\n");
            var migrated = CoreBridge.Open(legacy);
            var imported = migrated.Ok ? migrated["importedTasks"].GetInt32() : -1;
            Check("importTaskLog", imported == 1 && File.Exists(Path.Combine(legacy, "tasks.jsonl.imported")),
                migrated.Ok ? $"imported {imported}" : migrated.Error ?? "");

            var folder = Program.Option(args, "--data-dir") ?? Path.Combine(Path.GetTempPath(), $"opwin-selftest-{Guid.NewGuid():N}");
            var open = CoreBridge.Open(folder);
            Check("openDataFolder", open.Ok, open.Ok ? $"{open["path"].GetString()} (schema {open["schemaVersion"].GetInt32()})" : open.Error ?? "");

            var submit = CoreBridge.Submit("Self-test request: tidy my Downloads folder");
            Check("submitTask", submit.Ok, submit.Ok ? submit["task"].GetProperty("id").GetString() ?? "" : submit.Error ?? "");

            var recent = CoreBridge.Recent(5);
            var firstInput = recent.Ok && recent["tasks"].GetArrayLength() > 0 ? TaskItem.From(recent["tasks"][0]).Input : "";
            Check("recentTasks", firstInput.StartsWith("Self-test request"), recent.Ok ? $"newest: {firstInput}" : recent.Error ?? "");

            // Requests run through the core (bridge 0.3): compute, a builtin skill, and pdf.readText,
            // which loads the shipped pdfium.dll. No model is needed for any of these.
            var configured = CoreBridge.Configure();
            var skills = configured.Ok ? configured["skills"].GetInt32() : 0;
            Check("builtinSkills", skills >= 3, configured.Ok ? $"{skills} skill manifests" : configured.Error ?? "");

            var models = configured.Ok ? configured["models"].GetInt32() : 0;
            Check("modelCatalogue", models >= 1, configured.Ok ? $"{models} llama.cpp models" : configured.Error ?? "");
            // Informational: the model the planner would use (the full installer's bundled one when
            // nothing was downloaded). The release workflow checks it after installing.
            var modelList = CoreBridge.Models();
            report["activeModel"] = modelList.Ok && modelList.Root.TryGetProperty("active", out var active)
                && active.ValueKind == JsonValueKind.String ? active.GetString() : null;

            // llama.cpp: llama.dll, ggml and its backends load from next to the exe. CI runners have no
            // GPU, so this passes on a CPU backend; "gpu" says whether Vulkan initialised.
            var runtime = CoreBridge.RuntimeCheck();
            var runtimeOk = runtime.Ok && runtime["runtime"].GetProperty("ok").GetBoolean();
            Check("llamaRuntime", runtimeOk, runtime.Ok ? runtime["runtime"].ToString() : runtime.Error ?? "");

            // The updater: WinSparkle.dll ships next to the exe and loads; the gate refuses update checks
            // while Offline is on and allows the GitHub feed otherwise.
            var sparkle = Path.Combine(AppContext.BaseDirectory, "WinSparkle.dll");
            var sparkleLoads = System.Runtime.InteropServices.NativeLibrary.TryLoad(sparkle, out var sparkleHandle) &&
                               System.Runtime.InteropServices.NativeLibrary.TryGetExport(sparkleHandle, "win_sparkle_set_eddsa_public_key", out _);
            Check("winSparkleLoads", sparkleLoads, sparkle);
            const string feed = "https://github.com/gagan100311/sevo/releases/download/updates/appcast-windows.xml";
            var allowed = CoreBridge.UpdaterCheck(feed, "Self-test");
            CoreBridge.SetOffline(true);
            var refused = CoreBridge.UpdaterCheck(feed, "Self-test");
            CoreBridge.SetOffline(false);
            Check("updaterGate", allowed.Ok && allowed.Root.Bool("allowed") && refused.Ok && !refused.Root.Bool("allowed")
                                 && refused.Root.Str("reason") == "offline", $"{allowed.Root} / {refused.Root}");

            // Voice (bridge 0.6): whisper.cpp is linked, speech models are in the catalogue, and a tap
            // never opens the microphone (no model is installed here, so nothing is captured either way).
            var voice = CoreBridge.VoiceModels();
            var speechModels = voice.Ok ? voice["models"].GetArrayLength() : 0;
            Check("voiceModels", voice.Ok && speechModels >= 1 && voice["engine"].GetBoolean(),
                voice.Ok ? $"{speechModels} speech models, engine {voice["engine"].GetBoolean()}" : voice.Error ?? "");
            CoreBridge.VoiceEvent("shortcutDown", 0);
            var tap = CoreBridge.VoiceEvent("shortcutUp", 120);
            List<string?> tapEffects = tap.Ok ? tap["effects"].EnumerateArray().Select(e => e.GetProperty("type").GetString()).ToList() : [];
            Check("voiceTapIsNotAHold", tap.Ok && tapEffects.SequenceEqual(["tap"]), tap.Ok ? string.Join(",", tapEffects) : tap.Error ?? "");

            var work = Path.Combine(Path.GetTempPath(), $"opwin-selftest-work-{Guid.NewGuid():N}");
            Directory.CreateDirectory(Path.Combine(work, "Archive"));
            File.WriteAllText(Path.Combine(work, "Archive", "old.txt"), "old");
            File.WriteAllBytes(Path.Combine(work, "hello.pdf"), TinyPdf("Hello from Sevo"));

            RunTask("taskCompute", "2 + 2", work, t => Answer(t) == "2 + 2 = 4", t => $"answer {Answer(t)}");
            RunTask("taskSkillList", "list files in Archive", work,
                t => Outcome(t).GetProperty("deterministic").GetString() == "skillPattern" && StepsRan(t) == 1,
                t => Outcome(t).ToString());
            RunTask("taskReadPdf", "read hello.pdf", work,
                t => StepsRan(t) == 1 && Outcome(t).GetProperty("steps")[0].GetProperty("tool").GetString() == "pdf.readText",
                t => Outcome(t).ToString());

            // Folder knowledge (bridge 0.6): index the work folder (FTS5 in the vendored SQLite, PDF text
            // through pdfium.dll). Temp is under AppData, which knowledge refuses, so this uses Documents.
            var notes = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments), $"opwin-selftest-knowledge-{Guid.NewGuid():N}");
            Directory.CreateDirectory(notes);
            File.WriteAllText(Path.Combine(notes, "lease.txt"), "The lease renews on 1 March 2027.");
            File.WriteAllBytes(Path.Combine(notes, "hello.pdf"), TinyPdf("Hello from Sevo"));
            var added = CoreBridge.KnowledgeAdd(notes);
            var indexed = false;
            var knowledgeDetail = added.Ok ? "" : added.Error ?? "";
            var indexDeadline = DateTime.UtcNow.AddSeconds(30);
            while (added.Ok && DateTime.UtcNow < indexDeadline)
            {
                var ks = CoreBridge.KnowledgeState();
                var f = ks.Ok ? ks.Root.Arr("folders").FirstOrDefault() : default;
                if (f.ValueKind == JsonValueKind.Object && f.Str("lastScan") is not null)
                {
                    var files = f.GetProperty("fileCount").GetInt32();
                    indexed = files >= 2 && f.GetProperty("skippedCount").GetInt32() == 0;
                    knowledgeDetail = $"{files} files, {f.GetProperty("skippedCount").GetInt32()} skipped";
                    break;
                }
                Thread.Sleep(100);
            }
            Check("knowledgeIndex", indexed, knowledgeDetail == "" ? "timed out" : knowledgeDetail);
            CoreBridge.KnowledgeRemove(notes);
            try { Directory.Delete(notes, recursive: true); } catch (IOException) { }

            Decision("engineTrashUserTarget", TrashTool, Step("file.trash", "user"), "runAutomatically");
            Decision("engineTrashWebTarget", TrashTool, Step("file.trash", "web"), "previewAndConfirm");
            Decision("engineDeletePermanent", DeleteTool, Step("file.deletePermanent", "user"), "confirmOnScreen");
        }

        void RunTask(string name, string text, string folder, Func<JsonElement, bool> passes, Func<JsonElement, string> detail)
        {
            var start = CoreBridge.TaskStart(text, folder);
            if (!start.Ok) { Check(name, false, start.Error ?? ""); return; }
            var id = start["task"].GetProperty("id").GetString() ?? "";
            var deadline = DateTime.UtcNow.AddSeconds(30);
            while (DateTime.UtcNow < deadline)
            {
                var state = CoreBridge.TaskState(id);
                if (!state.Ok) { Check(name, false, state.Error ?? ""); return; }
                var task = state["task"];
                if (task.GetProperty("phase").GetString() == "done")
                {
                    Check(name, passes(task), detail(task));
                    return;
                }
                Thread.Sleep(50);
            }
            Check(name, false, "timed out");
        }

        static JsonElement Outcome(JsonElement task) => task.GetProperty("outcome");
        static string? Answer(JsonElement task) =>
            Outcome(task).TryGetProperty("answer", out var a) && a.ValueKind == JsonValueKind.String ? a.GetString() : null;
        static int StepsRan(JsonElement task) =>
            Outcome(task).GetProperty("steps").EnumerateArray().Count(s => s.GetProperty("status").GetString() == "ran");

        void Decision(string name, string tool, string step, string expected)
        {
            var reply = CoreBridge.Decide(step, tool);
            var action = reply.Ok ? reply["decision"].GetProperty("action").GetString() : null;
            Check(name, action == expected, reply.Ok ? $"action {action}, expected {expected}" : reply.Error ?? "");
        }

        report["pass"] = pass;
        var json = report.ToJsonString(new JsonSerializerOptions { WriteIndented = true });
        Console.WriteLine(json);
        Console.WriteLine(pass ? "SELF-TEST OK" : "SELF-TEST FAILED");
        if (Program.Option(args, "--self-test") is { } path)
        {
            File.WriteAllText(path, json);
        }
        return pass ? 0 : 1;
    }

    /// A one-page PDF with `text` in Helvetica, with a correct cross-reference table.
    internal static byte[] TinyPdf(string text)
    {
        var content = $"BT /F1 24 Tf 72 720 Td ({text}) Tj ET";
        string[] objects =
        [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
            $"<< /Length {content.Length} >>\nstream\n{content}\nendstream",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
        ];
        var pdf = new System.Text.StringBuilder("%PDF-1.4\n");
        var offsets = new List<int>();
        for (var i = 0; i < objects.Length; i++)
        {
            offsets.Add(pdf.Length);
            pdf.Append($"{i + 1} 0 obj\n{objects[i]}\nendobj\n");
        }
        var xref = pdf.Length;
        pdf.Append($"xref\n0 {objects.Length + 1}\n0000000000 65535 f \n");
        foreach (var o in offsets) pdf.Append($"{o:D10} 00000 n \n");
        pdf.Append($"trailer\n<< /Size {objects.Length + 1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n");
        return System.Text.Encoding.ASCII.GetBytes(pdf.ToString());
    }
}
