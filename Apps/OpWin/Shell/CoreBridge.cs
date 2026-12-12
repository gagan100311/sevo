using System.Runtime.InteropServices;
using System.Text.Json;

namespace OpWin;

/// Calls into OpWinBridge.dll, the shared Swift core. Every function returns a
/// UTF-8 JSON string owned by the DLL: {"ok":true,...} or {"ok":false,"error":"..."}.
/// The shell never decides anything itself; it shows what the core says.
internal static class CoreBridge
{
    private const string Dll = "OpWinBridge";

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_bridge_info();

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_open([MarshalAs(UnmanagedType.LPUTF8Str)] string directory);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_submit([MarshalAs(UnmanagedType.LPUTF8Str)] string text);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_recent(int limit);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_decide(
        [MarshalAs(UnmanagedType.LPUTF8Str)] string stepJson,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string toolJson);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_configure([MarshalAs(UnmanagedType.LPUTF8Str)] string json);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_task_start([MarshalAs(UnmanagedType.LPUTF8Str)] string json);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_task_state([MarshalAs(UnmanagedType.LPUTF8Str)] string id);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_task_answer(
        [MarshalAs(UnmanagedType.LPUTF8Str)] string id,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string json);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_task_undo([MarshalAs(UnmanagedType.LPUTF8Str)] string id, int force);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_setting_get([MarshalAs(UnmanagedType.LPUTF8Str)] string key);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_setting_set(
        [MarshalAs(UnmanagedType.LPUTF8Str)] string key,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string value);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_models();

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_runtime_check();

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_network_state();

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_network_set_offline(int offline);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_network_log(int limit, [MarshalAs(UnmanagedType.LPUTF8Str)] string filter);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_model_download([MarshalAs(UnmanagedType.LPUTF8Str)] string id, int licenceAccepted);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_model_cancel([MarshalAs(UnmanagedType.LPUTF8Str)] string id);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_model_delete([MarshalAs(UnmanagedType.LPUTF8Str)] string id);

    // Recovery Centre (bridge 0.9.0)
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_recovery_tasks([MarshalAs(UnmanagedType.LPUTF8Str)] string query, int limit);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_recovery_task([MarshalAs(UnmanagedType.LPUTF8Str)] string id);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_recovery_plan([MarshalAs(UnmanagedType.LPUTF8Str)] string json);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_recovery_restore([MarshalAs(UnmanagedType.LPUTF8Str)] string json);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_recovery_retention_get();

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_recovery_retention_set(int days, int gigabytes);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_recovery_forget([MarshalAs(UnmanagedType.LPUTF8Str)] string id);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_recovery_clear_history();

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_updater_check(
        [MarshalAs(UnmanagedType.LPUTF8Str)] string url, [MarshalAs(UnmanagedType.LPUTF8Str)] string purpose);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_updater_log([MarshalAs(UnmanagedType.LPUTF8Str)] string json);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_knowledge_state();

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_knowledge_add([MarshalAs(UnmanagedType.LPUTF8Str)] string path);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_knowledge_remove([MarshalAs(UnmanagedType.LPUTF8Str)] string path);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_knowledge_pause([MarshalAs(UnmanagedType.LPUTF8Str)] string path, int paused);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_knowledge_reindex([MarshalAs(UnmanagedType.LPUTF8Str)] string path);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_knowledge_pause_all(int paused);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_knowledge_changed([MarshalAs(UnmanagedType.LPUTF8Str)] string json);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_knowledge_power_changed();

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_voice_event([MarshalAs(UnmanagedType.LPUTF8Str)] string json);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern float op_voice_audio(float[] samples, int frames, int rate, int channels);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_voice_transcribe();

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_voice_models();

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_endpoint_get();

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_endpoint_save([MarshalAs(UnmanagedType.LPUTF8Str)] string json);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_endpoint_test();

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_endpoint_set_active(int on);

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr op_endpoint_remove();

    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
    private static extern void op_string_free(IntPtr value);

    internal readonly record struct Reply(bool Ok, JsonElement Root, string? Error)
    {
        public JsonElement this[string key] => Root.GetProperty(key);
    }

    public static Reply Info() => Call(op_bridge_info);
    public static Reply Open(string directory) => Call(() => op_open(directory));
    public static Reply Submit(string text) => Call(() => op_submit(text));
    public static Reply Recent(int limit = 50) => Call(() => op_recent(limit));
    public static Reply Decide(string stepJson, string toolJson) => Call(() => op_decide(stepJson, toolJson));

    /// Points the core at the files shipped next to OpWin.exe: the builtin skills, and pdfium.dll
    /// (the core looks for it next to the process's exe, or at OP_PDFIUM_PATH, set here explicitly).
    public static Reply Configure()
    {
        var pdfium = Path.Combine(AppContext.BaseDirectory, "pdfium.dll");
        if (File.Exists(pdfium) && string.IsNullOrEmpty(Environment.GetEnvironmentVariable("OP_PDFIUM_PATH")))
        {
            Environment.SetEnvironmentVariable("OP_PDFIUM_PATH", pdfium);
        }
        return Call(() => op_configure("{\"skills\":" + Quote(Path.Combine(AppContext.BaseDirectory, "skills"))
            + ",\"catalogue\":" + Quote(Path.Combine(AppContext.BaseDirectory, "models.v0.json"))
            + ",\"bundledModels\":" + Quote(Path.Combine(AppContext.BaseDirectory, "Models")) + "}"));
    }

    /// The Windows (llama.cpp) models in the catalogue, whether each is downloaded, and the active one.
    public static Reply Models() => Call(op_models);

    /// llama.cpp's backends load from next to the exe (CPU always; Vulkan when a driver is installed).
    public static Reply RuntimeCheck() => Call(op_runtime_check);

    public static Reply NetworkState() => Call(op_network_state);
    public static Reply SetOffline(bool offline) => Call(() => op_network_set_offline(offline ? 1 : 0));
    /// Newest first; `filter` is all, blocked or failed.
    public static Reply NetworkLog(int limit = 500, string filter = "all") => Call(() => op_network_log(limit, filter));
    /// Call only after the user accepted the model's licence in the dialog.
    public static Reply ModelDownload(string id, bool licenceAccepted) => Call(() => op_model_download(id, licenceAccepted ? 1 : 0));
    public static Reply ModelCancel(string id) => Call(() => op_model_cancel(id));
    public static Reply ModelDelete(string id) => Call(() => op_model_delete(id));

    /// Asks the gate's policy whether the updater may fetch `url` now (refusals are logged).
    public static Reply UpdaterCheck(string url, string purpose) => Call(() => op_updater_check(url, purpose));
    /// Logs what WinSparkle did; outcome is completed, failed or blocked.
    public static Reply UpdaterLog(string purpose, string? url, string outcome, string? detail, double durationMs) =>
        Call(() => op_updater_log("{\"purpose\":" + Quote(purpose) + (url is null ? "" : ",\"url\":" + Quote(url)) +
                                  ",\"outcome\":" + Quote(outcome) + (detail is null ? "" : ",\"detail\":" + Quote(detail)) +
                                  ",\"durationMs\":" + durationMs.ToString("0", System.Globalization.CultureInfo.InvariantCulture) + "}"));

    /// Starts a request in `folder` (null: the saved task folder). Poll TaskState for progress.
    /// `spoken`: the text came from voice (the task is saved with input mode "voice").
    /// `local` skips the network model ("Run on this PC instead").
    public static Reply TaskStart(string text, string? folder = null, bool spoken = false, bool local = false) =>
        Call(() => op_task_start("{\"text\":" + Quote(text) + (folder is null ? "" : ",\"folder\":" + Quote(folder))
            + (spoken ? ",\"inputMode\":\"voice\"" : "") + (local ? ",\"local\":true" : "") + "}"));

    // Voice (bridge 0.6.0): the core's VoiceSession decides; the shell performs the effects it returns.

    /// An event in (`{"type":"shortcutDown","ms":123}` and so on), {"effects":[...],"state":"..."} out.
    public static Reply VoiceEvent(string json) => Call(() => op_voice_event(json));

    /// Builds a voice event: `type`, plus `ms`, `taskId` when given.
    public static Reply VoiceEvent(string type, long? ms = null, string? taskId = null) =>
        VoiceEvent("{\"type\":" + Quote(type) + (ms is { } t ? ",\"ms\":" + t : "")
            + (taskId is null ? "" : ",\"taskId\":" + Quote(taskId)) + "}");

    /// Captured samples (mono or interleaved). Returns the chunk's level, 0 to 1. Never throws.
    public static float VoiceAudio(float[] samples, int frames, int rate, int channels)
    {
        try { return op_voice_audio(samples, frames, rate, channels); }
        catch (Exception e) when (e is DllNotFoundException or EntryPointNotFoundException) { return 0; }
    }

    /// Turns the finished clip into text and feeds it to the session. Blocks: call off the UI thread.
    public static Reply VoiceTranscribe() => Call(op_voice_transcribe);

    /// The catalogue's speech models, whether each is downloaded, and the one voice uses now.
    public static Reply VoiceModels() => Call(op_voice_models);

    // Network model provider (bridge 0.8, docs/design/network-model-provider.md). Each returns {"ok":true,"endpoint":{...}}.
    public static Reply EndpointGet() => Call(op_endpoint_get);
    /// `apiKey` null keeps the stored key. `consent` is the user's tick on the consent line.
    public static Reply EndpointSave(string name, string address, string model, double timeoutSeconds, bool allowTailscale,
        string? apiKey, bool consent) =>
        Call(() => op_endpoint_save("{\"name\":" + Quote(name) + ",\"address\":" + Quote(address) + ",\"model\":" + Quote(model)
            + ",\"timeoutSeconds\":" + timeoutSeconds.ToString(System.Globalization.CultureInfo.InvariantCulture)
            + ",\"allowTailscale\":" + (allowTailscale ? "true" : "false")
            + (apiKey is null ? "" : ",\"apiKey\":" + Quote(apiKey))
            + ",\"consent\":" + (consent ? "true" : "false") + "}"));
    /// Blocks while the server answers: call off the UI thread.
    public static Reply EndpointTest() => Call(op_endpoint_test);
    public static Reply EndpointSetActive(bool on) => Call(() => op_endpoint_set_active(on ? 1 : 0));
    public static Reply EndpointRemove() => Call(op_endpoint_remove);

    private static string Quote(string value) => JsonSerializer.Serialize(value, BridgeJson.Default.String);

    public static Reply TaskState(string id) => Call(() => op_task_state(id));

    /// The user's answer to the card. `byClick` is true for a click on the card's button, false for Enter.
    public static Reply TaskAnswer(string id, bool approve, bool byClick) =>
        Call(() => op_task_answer(id, $"{{\"approve\":{(approve ? "true" : "false")},\"by\":\"{(byClick ? "click" : "keypress")}\"}}"));

    public static Reply TaskUndo(string id, bool force = false) => Call(() => op_task_undo(id, force ? 1 : 0));

    // Folder knowledge (bridge 0.7.0): the folders the user chose to index, and the scheduler.
    public static Reply KnowledgeState() => Call(op_knowledge_state);
    public static Reply KnowledgeAdd(string path) => Call(() => op_knowledge_add(path));
    public static Reply KnowledgeRemove(string path) => Call(() => op_knowledge_remove(path));
    public static Reply KnowledgePause(string path, bool paused) => Call(() => op_knowledge_pause(path, paused ? 1 : 0));
    public static Reply KnowledgeReindex(string path) => Call(() => op_knowledge_reindex(path));
    public static Reply KnowledgePauseAll(bool paused) => Call(() => op_knowledge_pause_all(paused ? 1 : 0));
    /// Paths the watchers saw change; the core merges them per folder and rescans after ~2 s.
    public static Reply KnowledgeChanged(IEnumerable<string> paths) =>
        Call(() => op_knowledge_changed("[" + string.Join(",", paths.Select(Quote)) + "]"));
    public static Reply KnowledgePowerChanged() => Call(op_knowledge_power_changed);
    // Recovery Centre (0.9.0). The plan JSON goes back to the core unchanged, with the user's choices.
    public static Reply RecoveryTasks(string query = "", int limit = 200) => Call(() => op_recovery_tasks(query, limit));
    public static Reply RecoveryTask(string id) => Call(() => op_recovery_task(id));
    public static Reply RecoveryPlan(string taskId, string? stepId = null, bool includeLater = false) =>
        Call(() => op_recovery_plan("{\"taskId\":" + Quote(taskId) + (stepId is null ? "" : ",\"stepId\":" + Quote(stepId))
            + (includeLater ? ",\"includeLater\":true" : "") + "}"));
    public static Reply RecoveryRestore(string taskId, JsonElement plan, IReadOnlyDictionary<string, string> choices) =>
        Call(() => op_recovery_restore("{\"taskId\":" + Quote(taskId) + ",\"plan\":" + plan.GetRawText() + ",\"choices\":{"
            + string.Join(",", choices.Select(c => Quote(c.Key) + ":" + Quote(c.Value))) + "}}"));
    public static Reply RecoveryRetention() => Call(op_recovery_retention_get);
    public static Reply SetRecoveryRetention(int days, int gigabytes) => Call(() => op_recovery_retention_set(days, gigabytes));
    /// One task's copies, or all when `id` is empty (confirm "all" on screen first).
    public static Reply RecoveryForget(string id) => Call(() => op_recovery_forget(id));
    /// Every task, receipt and copy (confirm on screen first).
    public static Reply RecoveryClearHistory() => Call(op_recovery_clear_history);

    public static Reply SettingGet(string key) => Call(() => op_setting_get(key));
    public static Reply SettingSet(string key, string value) => Call(() => op_setting_set(key, value));

    private static Reply Call(Func<IntPtr> function)
    {
        IntPtr pointer;
        try
        {
            pointer = function();
        }
        catch (Exception e) when (e is DllNotFoundException or EntryPointNotFoundException or BadImageFormatException)
        {
            return new Reply(false, default, $"The Sevo core (OpWinBridge.dll) could not be loaded: {e.Message}");
        }
        try
        {
            var json = Marshal.PtrToStringUTF8(pointer) ?? "{}";
            using var document = JsonDocument.Parse(json);
            var root = document.RootElement.Clone();
            var ok = root.TryGetProperty("ok", out var flag) && flag.GetBoolean();
            var error = root.TryGetProperty("error", out var message) ? message.GetString() : null;
            return new Reply(ok, root, error);
        }
        finally
        {
            op_string_free(pointer);
        }
    }
}

/// A task as the core returns it (OpStorage.TaskRecord).
public sealed record TaskItem(string Id, double CreatedAt, string Input, string Status)
{
    public static TaskItem From(JsonElement e) => new(
        e.GetProperty("id").GetString() ?? "",
        e.GetProperty("createdAt").GetDouble(),
        e.GetProperty("input").GetString() ?? "",
        e.GetProperty("status").GetString() ?? "");

    public string When => DateTimeOffset.FromUnixTimeMilliseconds((long)(CreatedAt * 1000)).ToLocalTime().ToString("g");
}

/// Source-generated JSON for the few strings the shell encodes (trim-safe, no reflection).
[System.Text.Json.Serialization.JsonSerializable(typeof(string))]
[System.Text.Json.Serialization.JsonSerializable(typeof(JsonElement))]
internal partial class BridgeJson : System.Text.Json.Serialization.JsonSerializerContext
{
}

internal partial class BridgeJson
{
    /// Indented output (Network Activity export).
    public static BridgeJson Indented { get; } = new(new JsonSerializerOptions { WriteIndented = true });
}
