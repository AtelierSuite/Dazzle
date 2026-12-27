using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;
using Dazzle.Engine;
using Dazzle.Slides;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.Storage.Pickers;
using Windows.System;

namespace Dazzle;

public sealed partial class MainWindow : Window
{
    static readonly string[] OpenTypes = [".pptx", ".pptm", ".ppsx", ".potx", ".key"];
    static readonly (int Columns, int Rows)[] TableSizes = [(2, 2), (3, 3), (4, 3), (4, 4), (5, 4), (6, 5)];

    readonly EngineClient engine;
    readonly MediaStore media;
    readonly SlideCanvas canvas;
    readonly Navigator navigator;
    readonly Inspector inspector;
    string? documentPath;
    string fileName = "";
    bool closeConfirmed, closing, saving;
    string? notesSlide;
    string displayedNotes = "";

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    static extern uint GetDpiForWindow(IntPtr window);

    void TintCaptionButtons()
    {
        var dark = Root.ActualTheme == ElementTheme.Dark;
        var bar = AppWindow.TitleBar;
        bar.ButtonForegroundColor = dark ? Microsoft.UI.Colors.White : Microsoft.UI.Colors.Black;
        bar.ButtonHoverForegroundColor = bar.ButtonForegroundColor;
        bar.ButtonHoverBackgroundColor = dark ? Windows.UI.Color.FromArgb(0x18, 255, 255, 255) : Windows.UI.Color.FromArgb(0x12, 0, 0, 0);
    }

    public MainWindow(string? openPath)
    {
        InitializeComponent();
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(DragRegion);
        AppWindow.TitleBar.PreferredHeightOption = Microsoft.UI.Windowing.TitleBarHeightOption.Tall;
        AppWindow.SetIcon(Path.Combine(AppContext.BaseDirectory, "Assets", "Dazzle.ico"));
        var scale = GetDpiForWindow(WinRT.Interop.WindowNative.GetWindowHandle(this)) / 96.0;
        AppWindow.Resize(new Windows.Graphics.SizeInt32((int)(1240 * scale), (int)(780 * scale)));
        if (AppWindow.Presenter is Microsoft.UI.Windowing.OverlappedPresenter presenter)
        {
            presenter.PreferredMinimumWidth = (int)(820 * scale);
            presenter.PreferredMinimumHeight = (int)(480 * scale);
        }

        Root.ActualThemeChanged += (_, _) => TintCaptionButtons();
        TintCaptionButtons();

        engine = new EngineClient(DispatcherQueue);
        media = new MediaStore(engine);
        canvas = new SlideCanvas(engine, media);
        navigator = new Navigator(engine, media);
        inspector = new Inspector(engine);
        CanvasHost.Children.Add(canvas);
        NavigatorHost.Child = navigator;
        InspectorHost.Child = inspector;

        TitleBarArea.SizeChanged += (_, _) => PlaceTitle();
        TitleStack.SizeChanged += (_, _) => PlaceTitle();
        BuildMenus();
        BuildToolbar();
        NotesBox.PlaceholderText = Loc.T("Mac.Notes.Placeholder");
        NotesBox.TextChanged += (_, _) =>
        {
            var text = NotesBox.Text.Replace("\r\n", "\n").Replace('\r', '\n');
            if (notesSlide == null || text == displayedNotes) return;
            displayedNotes = text;
            _ = engine.Call("setNotes", new JsonObject { ["slide"] = notesSlide, ["text"] = text });
        };

        engine.StateChanged += OnState;
        engine.DocumentChanged += OnDocument;
        canvas.ContextRequested += point => ShapeMenu().ShowAt(canvas, point);
        navigator.ContextRequested += (point, target) => SlideMenu().ShowAt(target, point);
        navigator.SectionContextRequested += (id, point, target) => SectionMenu(id).ShowAt(target, point);
        navigator.SectionRenameRequested += id => _ = RenameSection(id);
        canvas.CropRequested += () => Run("crop");
        inspector.CommandRequested += command => Run(command);
        AppWindow.Closing += (_, e) =>
        {
            if (closeConfirmed) return;
            e.Cancel = true;
            RequestClose();
        };
        _ = Start(openPath);
    }

    async Task Start(string? openPath)
    {
        var strings = new JsonObject();
        foreach (var (key, value) in Loc.Table) strings[key] = value;
        await engine.Call("init", new JsonObject { ["strings"] = strings, ["locale"] = CultureInfo.CurrentCulture.Name });
        if (openPath != null && File.Exists(openPath)) await Open(openPath);
        else await NewDocument();
        canvas.Focus(FocusState.Programmatic);
#if DEBUG
        await DebugShots();
#endif
    }

    // MARK: - State

    void OnState(EngineState state, IReadOnlyList<string> changed, string command)
    {
        var size = engine.Info.Get("size");
        var aspect = size is JsonElement s && s.Num("h") > 0 ? s.Num("w") / s.Num("h") : 16.0 / 9;
        navigator.Show(state, changed, aspect);
        canvas.Show(state);
        undoButton.IsEnabled = undoItem.IsEnabled = state.CanUndo;
        redoButton.IsEnabled = redoItem.IsEnabled = state.CanRedo;
        ShowTitle(state.Edited);
        _ = Inspect();
    }

    void OnDocument(JsonElement info)
    {
        fileName = info.Str("fileName") ?? "";
        ShowTitle(engine.State?.Edited ?? false);
        BuildChoices(info);
    }

    /// What the inspector and the notes show: asked again after every change.
    async Task Inspect()
    {
        var result = await engine.Call("inspect", quiet: true);
        if (!result.Ok) return;
        inspector.Show(result.Result, engine.Info);
        var slide = result.Result.Get("slide");
        var id = slide?.Str("id");
        if (id != engine.State?.SelectedSlide || (id == notesSlide && NotesBox.FocusState != FocusState.Unfocused)) return;
        notesSlide = id;
        displayedNotes = slide?.Str("notes") ?? "";
        if (NotesBox.Text.Replace("\r\n", "\n").Replace('\r', '\n') != displayedNotes) NotesBox.Text = displayedNotes;
    }

    void ShowTitle(bool edited)
    {
        TitleText.Text = fileName;
        SubtitleText.Text = edited ? "— " + Loc.T("Web.Document.Edited") : "";
        Title = string.IsNullOrEmpty(fileName) ? "Dazzle" : $"{fileName} - Dazzle";
    }

    void PlaceTitle()
    {
        var centred = (TitleBarArea.ActualWidth - TitleStack.ActualWidth) / 2;
        var menusEnd = Menu.TransformToVisual(TitleBarArea).TransformPoint(new Windows.Foundation.Point(Menu.ActualWidth, 0)).X;
        var fits = centred >= menusEnd + 12 && centred + TitleStack.ActualWidth <= TitleBarArea.ActualWidth - 152;
        Grid.SetColumn(TitleStack, fits ? 0 : 2);
        Grid.SetColumnSpan(TitleStack, fits ? 4 : 1);
        TitleStack.HorizontalAlignment = fits ? HorizontalAlignment.Center : HorizontalAlignment.Left;
    }

    // MARK: - Menus

    readonly MenuFlyoutItem undoItem = new(), redoItem = new();
    readonly MenuFlyoutSubItem recentItem = new();
    readonly MenuFlyoutSubItem layoutsItem = new(), shapesItem = new(), chartsItem = new();
    readonly ToggleMenuFlyoutItem navigatorItem = new(), inspectorItem = new(), notesItem = new(), mastersItem = new();
    Button undoButton = new(), redoButton = new();
    ToggleButton navigatorButton = new(), inspectorButton = new(), notesButton = new();
    readonly MenuFlyout shapesFlyout = new(), chartsFlyout = new(), layoutsFlyout = new();

    static MenuFlyoutItem Item(string label, Action action, string? shortcut = null, VirtualKey key = VirtualKey.None, VirtualKeyModifiers modifiers = VirtualKeyModifiers.Control)
    {
        var item = new MenuFlyoutItem { Text = label };
        if (key != VirtualKey.None)
        {
            item.KeyboardAccelerators.Add(new KeyboardAccelerator { Key = key, Modifiers = modifiers });
        }
        else if (shortcut != null)
        {
            item.KeyboardAcceleratorTextOverride = shortcut;
        }
        item.Click += (_, _) => action();
        return item;
    }

    MenuFlyoutItem Command(string key, string command, VirtualKey accelerator = VirtualKey.None, VirtualKeyModifiers modifiers = VirtualKeyModifiers.Control) =>
        Item(Loc.T(key), () => Run(command), null, accelerator, modifiers);

    static MenuFlyoutSeparator Line() => new();

    static MenuFlyoutSubItem Sub(string label, params MenuFlyoutItemBase[] items)
    {
        var sub = new MenuFlyoutSubItem { Text = label };
        foreach (var item in items) sub.Items.Add(item);
        return sub;
    }

    void BuildMenus()
    {
        MenuBarItem Bar(string key, params MenuFlyoutItemBase[] items)
        {
            var bar = new MenuBarItem { Title = Loc.T(key) };
            foreach (var item in items) bar.Items.Add(item);
            return bar;
        }
        const VirtualKeyModifiers CtrlShift = VirtualKeyModifiers.Control | VirtualKeyModifiers.Shift;
        const VirtualKeyModifiers CtrlAlt = VirtualKeyModifiers.Control | VirtualKeyModifiers.Menu;

        undoItem.Text = Loc.T("Toolbar.Undo");
        undoItem.KeyboardAccelerators.Add(new KeyboardAccelerator { Key = VirtualKey.Z, Modifiers = VirtualKeyModifiers.Control });
        undoItem.Click += (_, _) => Run("undo");
        redoItem.Text = Loc.T("Toolbar.Redo");
        redoItem.KeyboardAccelerators.Add(new KeyboardAccelerator { Key = VirtualKey.Y, Modifiers = VirtualKeyModifiers.Control });
        redoItem.Click += (_, _) => Run("redo");

        Menu.Items.Add(Bar("Menu.File",
            Command("Menu.File.New", "new", VirtualKey.N), Command("Menu.File.Open", "open", VirtualKey.O), recentItem, Line(),
            Command("Menu.File.Save", "save", VirtualKey.S), Command("Web.Menu.SaveAs", "saveAs", VirtualKey.S, CtrlShift),
            Sub(Loc.T("Menu.File.ExportTo"), Command("Menu.File.Export.PDF", "exportPDF"), Command("Menu.File.Export.Images", "exportImages"), Command("Export.Format.Video", "exportMovie"), Command("Export.Keynote", "keynoteCopy"), Command("Protect.Copy", "protectedCopy")), Line(),
            Command("Mac.Menu.File.Properties", "properties"), Line(),
            Command("Menu.File.Close", "close", VirtualKey.W)));
        recentItem.Text = Loc.T("Menu.File.OpenRecent");
        FillRecents();
        AcceptDrops();

        Menu.Items.Add(Bar("Menu.Edit",
            undoItem, redoItem, Line(),
            Command("Edit.Cut", "cut", VirtualKey.X), Command("Edit.Copy", "copy", VirtualKey.C), Command("Edit.Paste", "paste", VirtualKey.V),
            Command("Menu.Edit.Delete", "delete"), Command("Menu.Edit.SelectAll", "selectAll", VirtualKey.A),
            Command("Menu.Edit.DeselectAll", "deselectAll", VirtualKey.A, CtrlShift), Line(),
            Command("ActionBar.Duplicate", "duplicate", VirtualKey.D), Line(),
            Command("Mac.Menu.Find.FindReplace", "find", VirtualKey.F)));

        shapesItem.Text = Loc.T("Menu.Insert.Shape");
        chartsItem.Text = Loc.T("Menu.Insert.Chart");
        var tables = Sub(Loc.T("Menu.Insert.Table"));
        foreach (var (columns, rows) in TableSizes) tables.Items.Add(Item(Loc.T("Table.Size", columns, rows), () => InsertTable(columns, rows)));
        Menu.Items.Add(Bar("Menu.Insert",
            Command("Menu.Insert.Choose", "insertPicture", VirtualKey.V, CtrlShift), Line(),
            Command("Insert.Audio", "insertAudio"), Command("Record.Narration", "narrate"), Command("Insert.Equation", "equation"), Command("Insert.Diagram", "diagram"), Command("Workbook.Title", "workbook"), Command("Model.View", "viewModel"),
            Command("Menu.Insert.TextBox", "insertTextBox"), shapesItem, tables, chartsItem));

        layoutsItem.Text = Loc.T("Menu.Slide.NewWithLayout");
        Menu.Items.Add(Bar("Menu.Slide",
            Command("Slide.New", "addSlide", VirtualKey.N, CtrlShift), layoutsItem,
            Command("Slide.Menu.Duplicate", "duplicateSlides"), Command("Slide.Menu.Delete", "deleteSlides"), Command("Slide.Menu.Hide", "toggleHidden"), Line(),
            Command("Mac.Menu.Slide.HeaderFooter", "headerFooter"), Line(),
            Command("Slide.Menu.MoveUp", "moveSlideUp"), Command("Slide.Menu.MoveDown", "moveSlideDown"), Line(),
            Command("Menu.Slide.Previous", "previousSlide", VirtualKey.PageUp, VirtualKeyModifiers.None),
            Command("Menu.Slide.Next", "nextSlide", VirtualKey.PageDown, VirtualKeyModifiers.None)));

        Menu.Items.Add(Bar("Menu.Format",
            Command("Mac.Menu.Format.Theme", "theme"), Line(),
            Sub(Loc.T("Format.Font"),
                Command("Format.Bold", "format:bold", VirtualKey.B), Command("Format.Italic", "format:italic", VirtualKey.I),
                Command("Format.Underline", "format:underline", VirtualKey.U), Command("Format.Strikethrough", "format:strike"), Line(),
                Command("Menu.Format.Bigger", "format:bigger"), Command("Menu.Format.Smaller", "format:smaller"), Line(),
                Command("Format.Superscript", "format:superscript"), Command("Format.Subscript", "format:subscript")),
            Sub(Loc.T("Format.Section.Text"),
                Command("Menu.Format.AlignLeft", "format:align:l"), Command("Menu.Format.Centre", "format:align:ctr"),
                Command("Menu.Format.AlignRight", "format:align:r"), Command("Menu.Format.Justify", "format:align:just"), Line(),
                Command("Format.List.Bullets", "format:list:bullets"), Command("Format.List.Numbers", "format:list:numbers"), Line(),
                Command("Format.Indent", "format:indent"), Command("Format.Outdent", "format:outdent"))));

        Menu.Items.Add(Bar("ActionBar.Arrange",
            Command("Arrange.Front", "arrange:front", VirtualKey.F, CtrlShift), Command("Arrange.Forward", "arrange:forward"),
            Command("Arrange.Backward", "arrange:backward"), Command("Arrange.Back", "arrange:back", VirtualKey.B, CtrlShift), Line(),
            Sub(Loc.T("Menu.Arrange.AlignObjects"),
                Command("Align.Left", "align:left"), Command("Align.Center", "align:center"), Command("Align.Right", "align:right"), Line(),
                Command("Align.Top", "align:top"), Command("Align.Middle", "align:middle"), Command("Align.Bottom", "align:bottom")),
            Sub(Loc.T("Menu.Arrange.Distribute"),
                Command("Align.DistributeHorizontally", "distribute:h"), Command("Align.DistributeVertically", "distribute:v")), Line(),
            Command("Arrange.RotateLeft", "rotate:left"), Command("Arrange.RotateRight", "rotate:right"),
            Command("Arrange.FlipHorizontal", "flip:h"), Command("Arrange.FlipVertical", "flip:v"), Line(),
            Command("Arrange.Group", "group", VirtualKey.G, CtrlAlt), Command("Arrange.Ungroup", "ungroup", VirtualKey.G, CtrlAlt | VirtualKeyModifiers.Shift)));

        void Toggle(ToggleMenuFlyoutItem item, string key, string command, bool on)
        {
            item.Text = Loc.T(key);
            item.IsChecked = on;
            item.Click += (_, _) => Run(command);
        }
        Toggle(navigatorItem, "Menu.View.Navigator", "toggleNavigator", true);
        Toggle(inspectorItem, "Menu.View.Inspector", "toggleInspector", true);
        Toggle(notesItem, "Menu.View.Notes", "toggleNotes", false);
        Toggle(mastersItem, "Toolbar.EditMasters", "masterView", false);
        Menu.Items.Add(Bar("Menu.Play",
            Command("Toolbar.PlayFromCurrent", "play", VirtualKey.F5, VirtualKeyModifiers.Shift), Command("Toolbar.PlayFromStart", "playFromStart", VirtualKey.F5, VirtualKeyModifiers.None), Line(),
            Command("Animation.Preview", "previewAnimations"), Command("Menu.Play.CustomShows", "customShows")));
        Menu.Items.Add(Bar("Menu.View",
            navigatorItem, inspectorItem, notesItem, Line(), mastersItem, Line(),
            Command("Menu.View.ZoomIn", "zoomIn", VirtualKey.Add), Command("Menu.View.ZoomOut", "zoomOut", VirtualKey.Subtract),
            Command("Menu.View.ActualSize", "zoomActual", VirtualKey.Number0), Command("Menu.View.ZoomToFit", "zoomFit", VirtualKey.Number0, CtrlShift)));
    }

    // MARK: - Toolbar

    Button Tool(string icon, string tip, Action action, string? label = null)
    {
        var button = new Button { Style = (Style)Root.Resources["ToolButton"] };
        if (label == null)
        {
            button.Content = Icons.Element(icon);
        }
        else
        {
            var panel = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            panel.Children.Add(Icons.Element(icon));
            panel.Children.Add(new TextBlock { Text = label, VerticalAlignment = VerticalAlignment.Center });
            button.Content = panel;
        }
        ToolTipService.SetToolTip(button, tip);
        button.Click += (_, _) => action();
        return button;
    }

    ToggleButton ToolToggle(string icon, string tip, string command, bool on)
    {
        var button = new ToggleButton { Style = (Style)Root.Resources["ToolToggle"], Content = Icons.Element(icon), IsChecked = on };
        ToolTipService.SetToolTip(button, tip);
        button.Click += (_, _) => Run(command);
        return button;
    }

    Border Separator() => new() { Style = (Style)Root.Resources["ToolSeparator"] };

    void BuildToolbar()
    {
        undoButton = Tool("", Loc.T("Toolbar.Undo"), () => Run("undo"));
        redoButton = Tool("", Loc.T("Toolbar.Redo"), () => Run("redo"));
        navigatorButton = ToolToggle(Icons.Navigator, Loc.T("Menu.View.Navigator"), "toggleNavigator", true);
        LeftTools.Children.Add(navigatorButton);
        LeftTools.Children.Add(Separator());
        LeftTools.Children.Add(undoButton);
        LeftTools.Children.Add(redoButton);
        LeftTools.Children.Add(Separator());
        var newSlide = Tool("", Loc.T("Slide.New"), () => Run("addSlide"), Loc.T("Slide.New"));
        newSlide.ContextFlyout = layoutsFlyout;
        LeftTools.Children.Add(newSlide);
        var play = Tool("", Loc.T("Toolbar.Play"), () => Run("play"), Loc.T("Toolbar.Play"));
        var playMenu = new MenuFlyout();
        playMenu.Items.Add(Command("Toolbar.PlayFromStart", "playFromStart"));
        playMenu.Items.Add(Command("Toolbar.PlayFromCurrent", "play"));
        play.ContextFlyout = playMenu;
        LeftTools.Children.Add(play);

        InsertTools.Children.Add(Tool(Icons.TextBox, Loc.T("Menu.Insert.TextBox"), () => Run("insertTextBox")));
        var shape = Tool(Icons.Shape, Loc.T("Menu.Insert.Shape"), () => { });
        shape.Flyout = shapesFlyout;
        InsertTools.Children.Add(shape);
        var table = Tool("", Loc.T("Menu.Insert.Table"), () => { });
        var tableMenu = new MenuFlyout();
        foreach (var (columns, rows) in TableSizes) tableMenu.Items.Add(Item(Loc.T("Table.Size", columns, rows), () => InsertTable(columns, rows)));
        table.Flyout = tableMenu;
        InsertTools.Children.Add(table);
        var chart = Tool("", Loc.T("Menu.Insert.Chart"), () => { });
        chart.Flyout = chartsFlyout;
        InsertTools.Children.Add(chart);
        InsertTools.Children.Add(Tool("", Loc.T("Mac.Toolbar.Media"), () => Run("insertPicture")));

        notesButton = ToolToggle(Icons.Notes, Loc.T("ActionBar.Notes"), "toggleNotes", false);
        inspectorButton = ToolToggle(Icons.Inspector, Loc.T("Menu.View.Inspector"), "toggleInspector", true);
        RightTools.Children.Add(notesButton);
        RightTools.Children.Add(Separator());
        RightTools.Children.Add(inspectorButton);
    }

    /// The menus the presentation fills: its layouts, and the shapes and charts the engine offers.
    void BuildChoices(JsonElement info)
    {
        layoutsItem.Items.Clear();
        layoutsFlyout.Items.Clear();
        foreach (var layout in info.Items("layouts"))
        {
            var path = layout.Str("path") ?? "";
            var name = layout.Str("name") ?? "";
            layoutsItem.Items.Add(Item(name, () => _ = engine.Call("addSlide", new JsonObject { ["layout"] = path })));
            layoutsFlyout.Items.Add(Item(name, () => _ = engine.Call("addSlide", new JsonObject { ["layout"] = path })));
        }
        if (shapesItem.Items.Count > 0 || info.Get("choices") is not JsonElement choices) return;
        foreach (var shape in choices.Items("shapes"))
        {
            var preset = shape.Str("preset") ?? "rect";
            var label = shape.Str("label") ?? preset;
            shapesItem.Items.Add(Item(label, () => _ = engine.Call("insertShape", new JsonObject { ["preset"] = preset })));
            shapesFlyout.Items.Add(Item(label, () => _ = engine.Call("insertShape", new JsonObject { ["preset"] = preset })));
        }
        foreach (var chart in choices.Items("charts"))
        {
            var kind = chart.Str("kind") ?? "column";
            var label = chart.Str("label") ?? kind;
            chartsItem.Items.Add(Item(label, () => _ = engine.Call("insertChart", new JsonObject { ["kind"] = kind })));
            chartsFlyout.Items.Add(Item(label, () => _ = engine.Call("insertChart", new JsonObject { ["kind"] = kind })));
        }
    }

    MenuFlyout ShapeMenu()
    {
        var menu = new MenuFlyout();
        var any = engine.State?.SelectedShapes.Count > 0;
        if (any)
        {
            menu.Items.Add(Command("Edit.Cut", "cut"));
            menu.Items.Add(Command("Edit.Copy", "copy"));
        }
        menu.Items.Add(Command("Edit.Paste", "paste"));
        if (!any) return menu;
        menu.Items.Add(Command("ActionBar.Duplicate", "duplicate"));
        menu.Items.Add(Command("ActionBar.Delete", "delete"));
        menu.Items.Add(Line());
        menu.Items.Add(Command("Arrange.Front", "arrange:front"));
        menu.Items.Add(Command("Arrange.Forward", "arrange:forward"));
        menu.Items.Add(Command("Arrange.Backward", "arrange:backward"));
        menu.Items.Add(Command("Arrange.Back", "arrange:back"));
        if (engine.State?.SelectedShapes.Count > 1)
        {
            menu.Items.Add(Line());
            menu.Items.Add(Command("Arrange.Group", "group"));
        }
        else if (engine.State?.SelectedShapes.FirstOrDefault() is string only && canvas.Source(only) != null)
        {
            menu.Items.Add(Line());
            menu.Items.Add(Command("Picture.Crop", "crop"));
            menu.Items.Add(Command("Picture.Replace", "replacePicture"));
            menu.Items.Add(Command("Picture.ResetCrop", "resetCrop"));
        }
        return menu;
    }

    MenuFlyout SlideMenu()
    {
        var menu = new MenuFlyout();
        var state = engine.State;
        if (state?.MasterView == true)
        {
            var picked = state.Slides.FirstOrDefault(slide => slide.Id == state.SelectedSlide);
            menu.Items.Add(Command("MasterView.NewLayout", "addLayout"));
            if (picked?.Role == "layout")
            {
                menu.Items.Add(Command("MasterView.Rename", "renameLayout"));
                menu.Items.Add(Command("Slide.Menu.Duplicate", "duplicateSlides"));
                if (picked.CanDelete) menu.Items.Add(Command("MasterView.Delete", "deleteSlides"));
            }
            menu.Items.Add(Line());
            menu.Items.Add(Command("MasterView.Close", "masterView"));
            return menu;
        }
        menu.Items.Add(Command("Slide.New", "addSlide"));
        menu.Items.Add(Command("Edit.Cut", "cutSlides"));
        menu.Items.Add(Command("Edit.Copy", "copySlides"));
        menu.Items.Add(Command("Edit.Paste", "paste"));
        menu.Items.Add(Command("Slide.Menu.Duplicate", "duplicateSlides"));
        menu.Items.Add(Command("Slide.Menu.Delete", "deleteSlides"));
        menu.Items.Add(Line());
        menu.Items.Add(Command("Slide.Menu.Hide", "toggleHidden"));
        menu.Items.Add(Command("Mac.Menu.Slide.HeaderFooter", "headerFooter"));
        menu.Items.Add(Line());
        menu.Items.Add(Command("Section.Add", "addSection"));
        if (state?.Sections.Count > 0)
        {
            var move = Sub(Loc.T("Section.MoveSlideTo"));
            foreach (var section in state.Sections)
            {
                var id = section.Id;
                move.Items.Add(Item(section.Name, () => _ = engine.Call("moveSlidesToSection", new JsonObject { ["section"] = id, ["ids"] = SlideIds() })));
            }
            menu.Items.Add(move);
        }
        menu.Items.Add(Line());
        menu.Items.Add(Command("Slide.Menu.MoveUp", "moveSlideUp"));
        menu.Items.Add(Command("Slide.Menu.MoveDown", "moveSlideDown"));
        menu.Items.Add(Line());
        menu.Items.Add(Command("Slide.Menu.Play", "play"));
        return menu;
    }

    MenuFlyout SectionMenu(string id)
    {
        var menu = new MenuFlyout();
        var sections = engine.State?.Sections ?? [];
        var index = sections.FindIndex(section => section.Id == id);
        menu.Items.Add(Item(Loc.T("Section.Rename"), () => _ = RenameSection(id)));
        var up = Item(Loc.T("Section.MoveUp"), () => _ = engine.Call("moveSection", new JsonObject { ["id"] = id, ["to"] = index - 1 }));
        var down = Item(Loc.T("Section.MoveDown"), () => _ = engine.Call("moveSection", new JsonObject { ["id"] = id, ["to"] = index + 2 }));
        up.IsEnabled = index > 0;
        down.IsEnabled = index >= 0 && index < sections.Count - 1;
        menu.Items.Add(up);
        menu.Items.Add(down);
        menu.Items.Add(Line());
        menu.Items.Add(Item(Loc.T("Section.Remove"), () => _ = engine.Call("removeSection", new JsonObject { ["id"] = id })));
        menu.Items.Add(Item(Loc.T("Section.RemoveAll"), () => _ = engine.Call("removeAllSections")));
        return menu;
    }

    /// Asks for a line of text: null when cancelled.
    async Task<string?> Ask(string title, string value, string confirm)
    {
        var box = new TextBox { Text = value, MinWidth = 320 };
        box.Loaded += (_, _) =>
        {
            box.Focus(FocusState.Programmatic);
            box.SelectAll();
        };
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot, Title = title, Content = box, PrimaryButtonText = confirm, CloseButtonText = Loc.T("Common.Cancel"),
            DefaultButton = ContentDialogButton.Primary,
        };
        return await dialog.ShowAsync() == ContentDialogResult.Primary ? box.Text : null;
    }

    async Task RenameSection(string id)
    {
        var section = engine.State?.Sections.FirstOrDefault(entry => entry.Id == id);
        if (section == null) return;
        if (await Ask(Loc.T("Section.Rename"), section.Name, Loc.T("Section.Rename.Confirm")) is string name && name.Length > 0)
        {
            await engine.Call("renameSection", new JsonObject { ["id"] = id, ["name"] = name });
        }
    }

    // MARK: - Commands

    JsonArray SlideIds()
    {
        var ids = new JsonArray();
        var picked = navigator.SelectedIds;
        if (picked.Count == 0 && engine.State?.SelectedSlide is string current) picked.Add(current);
        foreach (var id in picked) ids.Add(id);
        return ids;
    }

    void InsertTable(int columns, int rows) => _ = engine.Call("insertTable", new JsonObject { ["columns"] = columns, ["rows"] = rows });

    async Task Play(bool fromStart, int? customShow = null, bool preview = false)
    {
        if (preview)
        {
            if (engine.State?.SelectedSlide is string current) new Slides.SlideshowWindow(engine, media, [current], 0, preview: true).Activate();
            return;
        }
        var order = await engine.Call("slideshowOrder", customShow is int show ? new JsonObject { ["customShow"] = show } : null, quiet: true);
        if (!order.Ok || order.Result.ValueKind != System.Text.Json.JsonValueKind.Array) return;
        var slides = order.Result.EnumerateArray().Select(id => id.GetString() ?? "").ToList();
        if (slides.Count == 0) return;
        var start = fromStart ? 0 : Math.Max(slides.IndexOf(engine.State?.SelectedSlide ?? ""), 0);
        new Slides.SlideshowWindow(engine, media, slides, start).Activate();
    }

    async void Run(string command)
    {
        var state = engine.State;
        var parts = command.Split(':');
        switch (parts[0])
        {
            case "new":
                if (await ConfirmDiscard()) await NewDocument(chooseDesign: true);
                break;
            case "open":
                if (await ConfirmDiscard()) await PickAndOpen();
                break;
            case "play": await Play(false); break;
            case "playFromStart": await Play(true); break;
            case "save": await Save(false); break;
            case "saveAs": await Save(true); break;
            case "keynoteCopy": await Save(true, keynoteCopy: true); break;
            case "protectedCopy": await SaveProtectedCopy(); break;
            case "close": RequestClose(); break;
            case "undo" or "redo" or "selectAll" or "duplicate" or "delete" or "group" or "ungroup" or "insertTextBox" or "addSlide":
                await engine.Call(command);
                break;
            case "addLayout": await Report(await engine.Call("addLayout")); break;
            case "renameLayout":
            {
                var layout = state?.Slides.FirstOrDefault(slide => slide.Id == state.SelectedSlide);
                if (layout?.Role != "layout") break;
                if (await Ask(Loc.T("MasterView.Rename.Title"), layout.Name ?? "", Loc.T("MasterView.Rename.Confirm")) is string name && name.Length > 0)
                {
                    await Report(await engine.Call("renameLayout", new JsonObject { ["ids"] = new JsonArray(layout.Id), ["name"] = name }));
                }
                break;
            }
            case "addSection":
            {
                var added = await engine.Call("addSection", new JsonObject { ["slide"] = state?.SelectedSlide });
                if (added.Ok && added.Result.ValueKind == System.Text.Json.JsonValueKind.String) await RenameSection(added.Result.GetString()!);
                break;
            }
            case "copySlides" or "cutSlides":
                await engine.Call("select", new JsonObject { ["shapes"] = new JsonArray() });
                await Copy(parts[0] == "cutSlides");
                break;
            case "copy": await Copy(false); break;
            case "cut": await Copy(true); break;
            case "paste": await Paste(); break;
            case "crop": await Crop(); break;
            case "resetCrop": await Report(await engine.Call("resetCrop")); break;
            case "replacePicture": await ReplacePicture(); break;
            case "chartData": await ShowChartData(); break;
            case "previewAnimations": await Play(false, preview: true); break;
            case "properties": await ShowProperties(); break;
            case "headerFooter": await ShowHeaderFooter(); break;
            case "theme": await ShowTheme(); break;
            case "find": await ShowFind(); break;
            case "customShows": await ShowCustomShows(); break;
            case "exportPDF": await ExportPDF(); break;
            case "exportImages": await ExportImages(); break;
            case "exportMovie": await ExportMovie(); break;
            case "deselectAll": await engine.Call("select", new JsonObject { ["shapes"] = new JsonArray() }); break;
            case "duplicateSlides" or "deleteSlides" or "toggleHidden":
                await engine.Call(command, new JsonObject { ["ids"] = SlideIds() });
                break;
            case "moveSlideUp" or "moveSlideDown":
            {
                if (state == null || state.SelectedIndex < 0) break;
                var to = parts[0] == "moveSlideUp" ? state.SelectedIndex - 1 : state.SelectedIndex + 2;
                if (to < 0 || to > state.Slides.Count) break;
                await engine.Call("moveSlides", new JsonObject { ["ids"] = new JsonArray(state.SelectedSlide), ["to"] = to });
                break;
            }
            case "previousSlide" or "nextSlide":
            {
                if (state == null) break;
                var index = state.SelectedIndex + (parts[0] == "nextSlide" ? 1 : -1);
                if (index < 0 || index >= state.Slides.Count) break;
                await engine.Call("select", new JsonObject { ["slide"] = state.Slides[index].Id, ["shapes"] = new JsonArray() });
                break;
            }
            case "arrange" or "align": await engine.Call(parts[0], new JsonObject { ["how"] = parts[1] }); break;
            case "distribute": await engine.Call("distribute", new JsonObject { ["horizontally"] = parts[1] == "h" }); break;
            case "rotate": await engine.Call("rotate", new JsonObject { ["clockwise"] = parts[1] == "right" }); break;
            case "flip": await engine.Call("flip", new JsonObject { ["horizontally"] = parts[1] == "h" }); break;
            case "format": await Format(parts); break;
            case "viewModel":
                await ViewModel3D();
                break;
            case "workbook":
                await EditWorkbook();
                break;
            case "diagram":
                await EditDiagram();
                break;
            case "equation":
                var look = await engine.Call("look", quiet: true);
                var equation = await EditEquation(look.Result.Str("equation") ?? "");
                if (!string.IsNullOrWhiteSpace(equation)) await engine.Call("equation", new JsonObject { ["text"] = equation });
                break;
            case "narrate": await RecordNarration(); break;
            case "insertAudio": await InsertPicture(true); break;
            case "insertPicture": await InsertPicture(); break;
            case "masterView":
                await Report(await engine.Call("masterView"));
                mastersItem.IsChecked = engine.State?.MasterView ?? false;
                break;
            case "toggleNavigator":
                ShowPane(NavigatorHost, NavigatorColumn, 212, NavigatorHost.Visibility != Visibility.Visible);
                navigatorButton.IsChecked = navigatorItem.IsChecked = NavigatorHost.Visibility == Visibility.Visible;
                break;
            case "toggleInspector":
                ShowPane(InspectorHost, InspectorColumn, 300, InspectorHost.Visibility != Visibility.Visible);
                inspectorButton.IsChecked = inspectorItem.IsChecked = InspectorHost.Visibility == Visibility.Visible;
                break;
            case "toggleNotes":
                NotesHost.Visibility = NotesHost.Visibility == Visibility.Visible ? Visibility.Collapsed : Visibility.Visible;
                notesButton.IsChecked = notesItem.IsChecked = NotesHost.Visibility == Visibility.Visible;
                break;
            case "zoomIn": canvas.ZoomBy(1.25); break;
            case "zoomOut": canvas.ZoomBy(0.8); break;
            case "zoomActual": canvas.SetZoom(1); break;
            case "zoomFit": canvas.SetZoom(0); break;
        }
    }

    static void ShowPane(FrameworkElement pane, ColumnDefinition column, double width, bool show)
    {
        pane.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
        column.Width = new GridLength(show ? width : 0);
    }

    async Task Format(string[] parts)
    {
        var set = new JsonObject();
        switch (parts[1])
        {
            case "bold" or "italic" or "underline" or "strike" or "superscript" or "subscript":
                set[parts[1]] = "toggle";
                break;
            case "bigger": set["sizeStep"] = 1; break;
            case "smaller": set["sizeStep"] = -1; break;
            case "align": set["align"] = parts[2]; break;
            case "list": set["list"] = parts[2]; break;
            case "indent": set["indent"] = 1; break;
            case "outdent": set["indent"] = -1; break;
        }
        await engine.Call("format", new JsonObject { ["set"] = set });
    }

    async Task Report(EngineResult result)
    {
        if (result.Ok || string.IsNullOrEmpty(result.Error)) return;
        var dialog = new ContentDialog { XamlRoot = Root.XamlRoot, Title = "Dazzle", Content = result.Error, CloseButtonText = Loc.T("Common.OK") };
        await dialog.ShowAsync();
    }

    // MARK: - Files

    async Task NewDocument(bool chooseDesign = false)
    {
        var design = "Dazzle";
        var standard = false;
        if (chooseDesign)
        {
            var designs = new ComboBox { HorizontalAlignment = HorizontalAlignment.Stretch };
            foreach (var item in engine.Info.Items("designs")) designs.Items.Add(item.Str("name") ?? "Dazzle");
            designs.SelectedIndex = 0;
            var sizes = new ComboBox { HorizontalAlignment = HorizontalAlignment.Stretch };
            sizes.Items.Add(Loc.T("SlideSize.Widescreen"));
            sizes.Items.Add(Loc.T("SlideSize.Standard"));
            sizes.SelectedIndex = 0;
            var prompt = new ContentDialog
            {
                XamlRoot = Root.XamlRoot, Title = Loc.T("Panel.Theme.Title"),
                Content = new StackPanel { Spacing = 8, Children = { designs, sizes } },
                PrimaryButtonText = Loc.T("Common.OK"), CloseButtonText = Loc.T("Common.Cancel"),
            };
            if (await prompt.ShowAsync() != ContentDialogResult.Primary) return;
            design = designs.SelectedItem as string ?? design;
            standard = sizes.SelectedIndex == 1;
        }
        documentPath = null;
        media.Clear();
        await engine.Call("new", new JsonObject { ["name"] = Loc.T("Slide.Untitled") + ".pptx", ["design"] = design, ["standard"] = standard });
        await LoadFonts();
    }

    async Task PickAndOpen()
    {
        var picker = new FileOpenPicker();
        WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
        foreach (var type in OpenTypes) picker.FileTypeFilter.Add(type);
        var file = await picker.PickSingleFileAsync();
        if (file != null) await Open(file.Path);
    }

    async Task Open(string path)
    {
        byte[] bytes;
        try
        {
            bytes = await File.ReadAllBytesAsync(path);
        }
        catch (Exception error)
        {
            await Report(new EngineResult { Error = error.Message });
            return;
        }
        var args = new JsonObject { ["name"] = Path.GetFileName(path) };
        bool copy = false;
        if (bytes.Length >= 8 && bytes[0] == 0xd0 && bytes[1] == 0xcf)
        {
            var protection = await engine.Call("protection", null, bytes, quiet: true);
            if (protection.Ok && protection.Result.Flag("password"))
            {
                var box = new PasswordBox { PlaceholderText = Loc.T("Open.PasswordField") };
                var prompt = new ContentDialog
                {
                    XamlRoot = Root.XamlRoot, Title = Loc.T("Open.PasswordCopy"), Content = box,
                    PrimaryButtonText = Loc.T("Common.OK"), CloseButtonText = Loc.T("Common.Cancel"),
                    DefaultButton = ContentDialogButton.Primary,
                };
                if (await prompt.ShowAsync() != ContentDialogResult.Primary) return;
                args["password"] = box.Password;
                args["name"] = Path.GetFileNameWithoutExtension(path) + " (2).pptx";
                copy = true;
            }
        }
        media.Clear();
        var result = await engine.Call("open", args, bytes);
        if (result.Ok)
        {
            documentPath = copy ? null : path;
            NoteRecent(path);
            await LoadFonts();
        }
        await Report(result);
    }

    async Task LoadFonts()
    {
        await EmbeddedFonts.Load(engine);
        media.Refresh();
    }

    async Task InsertPicture(bool audio = false)
    {
        var picker = new FileOpenPicker();
        WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
        foreach (var type in audio ? new[] { ".mp3", ".wav", ".m4a" } : new[] { ".png", ".jpg", ".jpeg", ".gif", ".bmp", ".tif", ".tiff", ".webp", ".heic" }) picker.FileTypeFilter.Add(type);
        var file = await picker.PickSingleFileAsync();
        if (file == null) return;
        try
        {
            if (audio)
            {
                var ext = Path.GetExtension(file.Path).TrimStart('.').ToLowerInvariant();
                await engine.Call("insertAudio", new JsonObject { ["ext"] = ext }, await File.ReadAllBytesAsync(file.Path));
            }
            else await InsertPictureFile(file.Path, null);
        }
        catch (Exception error)
        {
            await Report(new EngineResult { Error = error.Message });
        }
    }

    async Task RecordNarration()
    {
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot, Title = Loc.T("Record.Narration"), PrimaryButtonText = Loc.T("Record.Start"),
            CloseButtonText = Loc.T("Common.Cancel"),
        };
        if (await dialog.ShowAsync() != ContentDialogResult.Primary) return;
        try
        {
            using var capture = new Windows.Media.Capture.MediaCapture();
            using var stream = new Windows.Storage.Streams.InMemoryRandomAccessStream();
            await capture.InitializeAsync(new Windows.Media.Capture.MediaCaptureInitializationSettings
            {
                StreamingCaptureMode = Windows.Media.Capture.StreamingCaptureMode.Audio,
            });
            await capture.StartRecordToStreamAsync(Windows.Media.MediaProperties.MediaEncodingProfile.CreateM4a(
                Windows.Media.MediaProperties.AudioEncodingQuality.High), stream);
            dialog.PrimaryButtonText = Loc.T("Record.Stop");
            ContentDialogResult answer;
            try { answer = await dialog.ShowAsync(); }
            finally { await capture.StopRecordAsync(); }
            if (answer != ContentDialogResult.Primary || stream.Size == 0 || stream.Size > int.MaxValue) return;
            using var reader = new Windows.Storage.Streams.DataReader(stream.GetInputStreamAt(0));
            var size = await reader.LoadAsync((uint)stream.Size);
            var bytes = new byte[size];
            reader.ReadBytes(bytes);
            await engine.Call("insertAudio", new JsonObject { ["ext"] = "m4a", ["narration"] = true }, bytes);
        }
        catch (Exception error)
        {
            await Report(new EngineResult { Error = Loc.T("Record.Unavailable") + " " + error.Message });
        }
    }

    async Task SaveProtectedCopy()
    {
        var field = new PasswordBox { PlaceholderText = Loc.T("Open.PasswordField"), MaxLength = 255 };
        var confirmation = new PasswordBox { PlaceholderText = Loc.T("Protect.Confirm"), MaxLength = 255 };
        var prompt = new ContentDialog
        {
            XamlRoot = Root.XamlRoot, Title = Loc.T("Protect.Copy"),
            Content = new StackPanel { Spacing = 8, Children = { field, confirmation } },
            PrimaryButtonText = Loc.T("Common.OK"), CloseButtonText = Loc.T("Common.Cancel"),
        };
        if (await prompt.ShowAsync() != ContentDialogResult.Primary) return;
        if (field.Password.Length == 0 || field.Password != confirmation.Password)
        {
            await Report(new EngineResult { Error = Loc.T("Protect.Mismatch") });
            return;
        }
        await Save(true, password: field.Password);
    }

    async Task<bool> Save(bool choose, bool powerPointCopy = false, string? password = null, bool keynoteCopy = false)
    {
        if (saving) return false;
        saving = true;
        try { return await WriteDocument(choose, powerPointCopy, password, keynoteCopy); }
        finally { saving = false; }
    }

    async Task<bool> WriteDocument(bool choose, bool powerPointCopy, string? password, bool keynoteCopy)
    {
        var path = documentPath;
        var format = engine.Info.Str("format") ?? "pptx";
        if (choose || path == null)
        {
            var picker = new FileSavePicker { SuggestedFileName = Path.GetFileNameWithoutExtension(fileName) + (password == null ? "" : " - Copy") };
            WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
            if (keynoteCopy) picker.FileTypeChoices.Add("Keynote", [".key"]);
            else foreach (var choice in engine.Info.Items("saveFormats"))
            {
                var extension = "." + (choice.Str("extension") ?? "pptx");
                if (password != null && extension != (format == "key" ? ".pptx" : "." + format)) continue;
                if (powerPointCopy && extension != ".pptx") continue;
                picker.FileTypeChoices.Add(extension.TrimStart('.').ToUpperInvariant(), [extension]);
            }
            var file = await picker.PickSaveFileAsync();
            if (file == null) return false;
            path = file.Path;
            format = Path.GetExtension(path).TrimStart('.').ToLowerInvariant();
        }
        if ((keynoteCopy || password != null) && string.Equals(documentPath, path, StringComparison.OrdinalIgnoreCase)) return false;
        var result = await engine.Call(password == null ? "save" : "protectedCopy",
            new JsonObject { ["format"] = format, ["author"] = Environment.UserName, ["password"] = password, ["keep"] = true });
        if (!result.Ok || result.Payload == null)
        {
            if (format == "key" && !powerPointCopy && !keynoteCopy)
            {
                var prompt = new ContentDialog {
                    XamlRoot = Root.XamlRoot, Title = Loc.T("Keynote.Copy.Message"),
                    PrimaryButtonText = Loc.T("Keynote.Copy"), CloseButtonText = Loc.T("Common.Cancel")
                };
                return await prompt.ShowAsync() == ContentDialogResult.Primary && await WriteDocument(true, true, null, false);
            }
            await Report(result);
            return false;
        }
        try
        {
            await WriteAtomically(path, result.Payload);
        }
        catch (Exception error)
        {
            await Report(new EngineResult { Error = error.Message });
            return false;
        }
        if (password != null || keynoteCopy) return true;
        var confirmation = await engine.Call("confirmSave", new JsonObject
        {
            ["session"] = result.Result.Str("session"), ["version"] = result.Result.GetProperty("version").GetInt32(),
            ["format"] = format, ["name"] = Path.GetFileName(path)
        });
        if (!confirmation.Ok || confirmation.Result.ValueKind != JsonValueKind.True) return false;
        documentPath = path;
        NoteRecent(path);
        return true;
    }

    static async Task WriteAtomically(string path, byte[] bytes)
    {
        var temporary = Path.Combine(Path.GetDirectoryName(path)!, Path.GetRandomFileName());
        var file = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None, 4096, true);
        try
        {
            await using (file)
                await file.WriteAsync(bytes);
            File.Move(temporary, path, overwrite: true);
        }
        finally { File.Delete(temporary); }
    }

    async Task<bool> ConfirmDiscard()
    {
        if (saving) return false;
        if (engine.State?.Edited != true) return true;
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot, Title = Loc.T("Windows.Unsaved.Title", fileName), Content = Loc.T("Windows.Unsaved.Message"),
            PrimaryButtonText = Loc.T("Menu.File.Save").TrimEnd((char)0x2026), SecondaryButtonText = Loc.T("Windows.Unsaved.DontSave"),
            CloseButtonText = Loc.T("Common.Cancel"), DefaultButton = ContentDialogButton.Primary,
        };
        return await dialog.ShowAsync() switch
        {
            ContentDialogResult.Primary => await Save(false),
            ContentDialogResult.Secondary => true,
            _ => false,
        };
    }

    async void RequestClose()
    {
        if (closing || saving || VisualTreeHelper.GetOpenPopupsForXamlRoot(Root.XamlRoot).Any(p => p.Child is ContentDialog)) return;
        closing = true;
        try
        {
            if (!await ConfirmDiscard()) return;
            closeConfirmed = true;
            Close();
        }
        catch (Exception) when (!closeConfirmed) { }
        finally { closing = false; }
    }
}
