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

            Decision("engineTrashUserTarget", TrashTool, Step("file.trash", "user"), "runAutomatically");
            Decision("engineTrashWebTarget", TrashTool, Step("file.trash", "web"), "previewAndConfirm");
            Decision("engineDeletePermanent", DeleteTool, Step("file.deletePermanent", "user"), "confirmOnScreen");
        }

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
}
