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
