using System.Collections.Concurrent;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.UI.Dispatching;

namespace Dazzle.Engine;

public sealed class EngineResult
{
    public bool Ok;
    public string? Error;
    public JsonElement Result;
    public byte[]? Payload;
    public EngineState? State;
}

public sealed class SlideEntry
{
    public string Id = "";
    public int Revision;
    public bool Hidden;
    public string? Role, Name;
    public bool CanDelete;
}

public sealed class SectionEntry
{
    public string Id = "", Name = "";
    public List<string> Slides = new();
}

public sealed class EngineState
{
    public int Version;
    public bool Edited, CanUndo, CanRedo, MasterView;
    public List<SlideEntry> Slides = new();
    public List<SectionEntry> Sections = new();
    public string? SelectedSlide, EditingShape;
    public List<string> SelectedShapes = new(), OpenGroups = new();
    public (int Row, int Column, bool Editing)? Cell;

    public int SelectedIndex => Slides.FindIndex(slide => slide.Id == SelectedSlide);

    public static EngineState Parse(JsonElement e)
    {
        var state = new EngineState
        {
            Version = e.GetProperty("version").GetInt32(),
            Edited = e.GetProperty("edited").GetBoolean(),
            CanUndo = e.GetProperty("canUndo").GetBoolean(),
            CanRedo = e.GetProperty("canRedo").GetBoolean(),
            MasterView = e.GetProperty("masterView").GetBoolean(),
        };
        foreach (var slide in e.GetProperty("slides").EnumerateArray())
        {
            state.Slides.Add(new SlideEntry
            {
                Id = slide.GetProperty("id").GetString()!,
                Revision = slide.GetProperty("rev").GetInt32(),
                Hidden = slide.TryGetProperty("hidden", out var hidden) && hidden.ValueKind == JsonValueKind.True,
                Role = slide.TryGetProperty("role", out var role) ? role.GetString() : null,
                Name = slide.TryGetProperty("name", out var name) ? name.GetString() : null,
                CanDelete = slide.TryGetProperty("canDelete", out var canDelete) && canDelete.ValueKind == JsonValueKind.True,
            });
        }
        foreach (var section in e.GetProperty("sections").EnumerateArray())
        {
            state.Sections.Add(new SectionEntry
            {
                Id = section.GetProperty("id").ToString(),
                Name = section.GetProperty("name").GetString() ?? "",
                Slides = section.GetProperty("slides").EnumerateArray().Select(id => id.GetString()!).ToList(),
            });
        }
        var selection = e.GetProperty("sel");
        if (selection.TryGetProperty("slide", out var selected) && selected.ValueKind == JsonValueKind.String) state.SelectedSlide = selected.GetString();
        state.SelectedShapes = selection.GetProperty("shapes").EnumerateArray().Select(id => id.GetString()!).ToList();
        state.OpenGroups = selection.GetProperty("groups").EnumerateArray().Select(id => id.GetString()!).ToList();
        if (selection.TryGetProperty("editing", out var editing)) state.EditingShape = editing.GetString();
        if (selection.TryGetProperty("cell", out var cell))
        {
            state.Cell = (cell.GetProperty("r").GetInt32(), cell.GetProperty("c").GetInt32(), cell.GetProperty("editing").GetBoolean());
        }
        return state;
    }
}

/// The Swift engine (DazzleCore.dll, built from Engine/DazzleBridge), driven with
/// the same JSON requests the web app sends its worker.
public sealed unsafe class EngineClient
{
    const string Library = "DazzleCore";

    [DllImport(Library)] static extern int dazzle_call(byte* request, int requestLength, byte* input, int inputLength);
    [DllImport(Library)] static extern IntPtr dazzle_response_pointer();
    [DllImport(Library)] static extern int dazzle_response_length();
    [DllImport(Library)] static extern IntPtr dazzle_payload_pointer();
    [DllImport(Library)] static extern int dazzle_payload_length();

    /// Commands after which the presentation's details may have changed.
    static readonly HashSet<string> DocumentCommands = new()
    {
        "new", "open", "rename", "save", "confirmSave", "undo", "redo", "addSlide", "duplicateSlides", "deleteSlides", "cut", "moveSlides",
        "toggleHidden", "setLayout", "setSlideSize", "paste", "loop", "showSettings", "replace", "headerFooter", "masterView",
        "addLayout", "renameLayout", "addCustomShow", "renameCustomShow", "setCustomShowSlides", "duplicateCustomShow",
        "deleteCustomShow", "setTheme", "endText", "setProperties",
    };

    readonly BlockingCollection<Action> queue = new();
    readonly DispatcherQueue ui;

    public EngineState? State { get; private set; }
    public JsonElement Info { get; private set; }
    /// Every response: the session's state, and the slides that look different now.
    public event Action<EngineState, IReadOnlyList<string>, string>? StateChanged;
    public event Action<JsonElement>? DocumentChanged;

    public EngineClient(DispatcherQueue ui)
    {
        this.ui = ui;
        // Reading a deeply nested document recurses. The engine's library is first
        // loaded on this thread, the only one that ever calls it.
        var thread = new Thread(Run, 256 * 1024 * 1024) { IsBackground = true, Name = "Dazzle engine" };
        thread.Start();
    }

    void Run()
    {
        foreach (var work in queue.GetConsumingEnumerable()) work();
    }

    /// `quiet`: a question that changes nothing, so listeners needn't hear of it.
    public Task<EngineResult> Call(string command, JsonObject? arguments = null, byte[]? payload = null, bool quiet = false)
    {
        var request = arguments ?? new JsonObject();
        request["cmd"] = command;
        var json = Encoding.UTF8.GetBytes(request.ToJsonString());
        var completion = new TaskCompletionSource<EngineResult>();
        queue.Add(() =>
        {
            EngineResult result;
            JsonElement? info = null;
            try
            {
                result = Invoke(json, payload);
                if (!quiet && result.State != null && (DocumentCommands.Contains(command) || Info.ValueKind == JsonValueKind.Undefined))
                {
                    info = Invoke("{\"cmd\":\"info\"}"u8.ToArray(), null).Result;
                }
            }
            catch (Exception error)
            {
                result = new EngineResult { Ok = false, Error = error.Message };
            }
            ui.TryEnqueue(() =>
            {
                if (result.State != null && !quiet)
                {
                    var previous = State;
                    State = result.State;
                    if (info is JsonElement details)
                    {
                        Info = details;
                        DocumentChanged?.Invoke(details);
                    }
                    var before = previous?.Slides.ToDictionary(slide => slide.Id, slide => slide.Revision) ?? new();
                    var isNew = command is "new" or "open";
                    var changed = result.State.Slides
                        .Where(slide => isNew || !before.TryGetValue(slide.Id, out var revision) || revision != slide.Revision)
                        .Select(slide => slide.Id).ToList();
                    StateChanged?.Invoke(result.State, changed, command);
                }
                completion.SetResult(result);
            });
        });
        return completion.Task;
    }

    static EngineResult Invoke(byte[] request, byte[]? payload)
    {
        fixed (byte* requestPointer = request)
        fixed (byte* payloadPointer = payload)
        {
            dazzle_call(requestPointer, request.Length, payloadPointer, payload?.Length ?? 0);
        }
        var response = new byte[dazzle_response_length()];
        Marshal.Copy(dazzle_response_pointer(), response, 0, response.Length);
        using var document = JsonDocument.Parse(response);
        var root = document.RootElement;
        var result = new EngineResult { Ok = root.GetProperty("ok").GetBoolean() };
        if (root.TryGetProperty("error", out var error)) result.Error = error.GetString();
        if (root.TryGetProperty("result", out var value)) result.Result = value.Clone();
        if (root.TryGetProperty("state", out var state)) result.State = EngineState.Parse(state);
        var payloadLength = dazzle_payload_length();
        if (payloadLength > 0)
        {
            result.Payload = new byte[payloadLength];
            Marshal.Copy(dazzle_payload_pointer(), result.Payload, 0, payloadLength);
        }
        return result;
    }
}
