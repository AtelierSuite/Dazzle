using System.Text.Json.Nodes;
using System.Xml.Linq;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Dazzle.Slides;

namespace Dazzle;

public sealed partial class MainWindow
{
    async Task<string?> EditEquation(string value)
    {
        var box = new TextBox { Text = value, MinWidth = 320, PlaceholderText = "a^2 + b^2 = c^2" };
        var preview = new ScrollViewer
        {
            MinHeight = 70, MaxHeight = 200, HorizontalScrollMode = ScrollMode.Enabled,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
        };
        var content = new StackPanel { Spacing = 12, Children = { box, preview } };
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot, Title = Loc.T("Insert.Equation"), Content = content,
            PrimaryButtonText = Loc.T("Common.OK"), CloseButtonText = Loc.T("Common.Cancel"),
            DefaultButton = ContentDialogButton.Primary,
        };
        int revision = 0;
        async Task Refresh()
        {
            int request = ++revision;
            string input = box.Text;
            dialog.IsPrimaryButtonEnabled = !string.IsNullOrWhiteSpace(input);
            if (!dialog.IsPrimaryButtonEnabled)
            {
                preview.Content = null;
                return;
            }
            await Task.Delay(100);
            if (request != revision) return;
            var response = await engine.Call("equationPreview", new JsonObject { ["text"] = input }, quiet: true);
            if (request != revision) return;
            if (!response.Ok || response.Result.Str("math") is not string xml)
            {
                preview.Content = new TextBlock { Text = input };
                return;
            }
            try
            {
                var math = XElement.Parse(xml, LoadOptions.PreserveWhitespace);
                preview.Content = math.Descendants().Take(1001).Count() > 1000
                    ? new TextBlock { Text = input } : MathView(math, 24);
            }
            catch (System.Xml.XmlException) { preview.Content = new TextBlock { Text = input }; }
        }
        box.Loaded += async (_, _) =>
        {
            box.Focus(FocusState.Programmatic);
            box.SelectAll();
            await Refresh();
        };
        box.TextChanged += async (_, _) => await Refresh();
        var result = await dialog.ShowAsync();
        revision++;
        return result == ContentDialogResult.Primary ? box.Text : null;
    }

    static FrameworkElement MathView(XElement element, double size)
    {
        var children = element.Elements().ToArray();
        var panel = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        var rule = new TextBlock().Foreground;
        TextBlock Token(string text) => new()
        {
            Text = text, FontFamily = new FontFamily("Cambria Math"), FontSize = size,
            VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center,
        };
        var small = Math.Max(11, size * 0.75);
        switch (element.Name.LocalName)
        {
            case "mfrac" when children.Length == 2:
                panel.Orientation = Orientation.Vertical;
                panel.Margin = new Thickness(3, 0, 3, 0);
                foreach (var child in children)
                {
                    if (panel.Children.Count > 0) panel.Children.Add(new Border { Height = 1, Background = rule });
                    var part = MathView(child, small);
                    part.HorizontalAlignment = HorizontalAlignment.Center;
                    panel.Children.Add(part);
                }
                break;
            case "msqrt":
                panel.Children.Add(Token("√"));
                var radicand = new StackPanel { Orientation = Orientation.Horizontal };
                foreach (var child in children) radicand.Children.Add(MathView(child, size));
                panel.Children.Add(new Border { BorderBrush = rule, BorderThickness = new Thickness(0, 1, 0, 0), Child = radicand });
                break;
            case "msub" or "msup" or "msubsup" when children.Length >= 2:
                panel.Children.Add(MathView(children[0], size));
                var scripts = new StackPanel();
                if (element.Name.LocalName != "msub") scripts.Children.Add(MathView(children[^1], small));
                else scripts.Children.Add(new Border { Height = size * 0.7 });
                if (element.Name.LocalName != "msup") scripts.Children.Add(MathView(children[1], small));
                else scripts.Children.Add(new Border { Height = size * 0.7 });
                panel.Children.Add(scripts);
                break;
            default:
                if (children.Length == 0) return Token(element.Value);
                foreach (var child in children) panel.Children.Add(MathView(child, size));
                break;
        }
        return panel;
    }
}
