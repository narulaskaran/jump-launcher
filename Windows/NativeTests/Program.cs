using Jump;
using System.IO;
using System.Globalization;

internal static class Program
{
    static readonly HashSet<string> Passed = [];
    static void Check(string id, bool passed)
    {
        if (!passed || !Passed.Add(id)) throw new Exception($"Failed or duplicate: {id}");
    }

    [STAThread]
    static void Main()
    {
        CultureInfo.CurrentCulture = CultureInfo.InvariantCulture;
        var apps = new Apps(() => {}, ("Jump Fixture", "fixture", @"C:\Apps\JumpFixture.exe"),
            ("Windows Shell", "shell", Path.Combine(Environment.SystemDirectory, "cmd.exe")));
        var fixture = apps.Search("jfi").Single();
        Check("apps.module", fixture.Title == "Jump Fixture" && !apps.Search("not here").Any());
        var actions = apps.Actions(fixture).Select(x => x.Title).ToArray();
        var restricted = apps.Actions(apps.Search("shell").Single()).Select(x => x.Title).ToArray();
        Check("apps.open", actions.First() == "Open");
        Check("apps.copyPath", actions.Contains("Copy Path"));
        Check("apps.reveal", actions.Contains("Reveal in File Explorer"));
        Check("apps.quit", actions.Contains("Quit") && !restricted.Contains("Quit"));
        Check("apps.restart", actions.Contains("Restart") && !restricted.Contains("Restart"));
        Check("apps.forceQuit", actions.Any(t => t.StartsWith("Force Quit")) &&
            !restricted.Any(t => t.StartsWith("Force Quit")));
        Check("apps.forceQuitConfirmed", actions.Contains("Force Quit…"));

        var directory = Directory.CreateTempSubdirectory("jump-test-");
        try
        {
            var file = Path.Combine(directory.FullName, "example.ps1");
            File.WriteAllText(file, "# @jump.title Fixture\n# @jump.subtitle For tests\n# @jump.arg1 Name\n");
            using var modules = new Modules(() => {}, preview:true, scriptDirectory:directory.FullName);
            bool Has(string query, string title) => modules.Search(query).Any(x => x.Title == title);
            Check("caffeine.module", Has("awake", "Turn on Caffeine"));
            Check("caffeine.toggle", Has("caffeine", "Turn on Caffeine"));
            Check("caffeine.off", Has("caffeine off", "Turn off Caffeine"));
            Check("caffeine.indefinite", Has("caffeine forever", "Keep awake indefinitely"));
            Check("caffeine.configure", Has("caffeine 2h", "Keep awake for 120 minutes"));
            Check("caffeine.parseDuration", !modules.Search("caffeine 0h").Any() && !modules.Search("caffeine 999h").Any());
            Check("caffeine.start", Has("caffeine 30m","Keep awake for 30 minutes"));
            Check("darkMode.module", Has("dark","Dark mode"));
            Check("darkMode.toggle", Has("light","Light mode") && !Has("dark","Light mode"));
            Check("clipboard.module", Has("clipboard", "Enable clipboard history"));
            modules.SetPreviewClipboard();
            Check("clipboard.screen-history", Has("clipboard history", "Synthetic test item"));
            Check("clipboard.open", Has("clip synthetic", "Synthetic test item") && !Has("clip other", "Synthetic test item"));
            Check("clipboard.copy", modules.Search("clip synthetic").First().Detail.Contains("Enter to copy"));
            Check("clipboard.clear-all", Has("clear clipboard history", "Clear Jump clipboard history"));
            Check("clipboard.confirm-clear-all", modules.Search("clear clipboard history").First().Detail.Contains("Delete all"));
            byte[] plain = "synthetic clipboard"u8.ToArray();
            var encoded = Modules.Transform(plain, true);
            Check("clipboard.encrypt", !encoded.SequenceEqual(plain) && Modules.Transform(encoded,false).SequenceEqual(plain));
            Check("scripts.module", Has("scripts folder", "Open scripts folder"));
            var script = modules.Search("script fixture").Single();
            Check("scripts.metadata", script.Title == "Fixture" && script.Detail == "For tests");
            Check("scripts.run", script.Run != null);
            var entry = modules.ReadScripts().Single();
            Check("scripts.screen-args", entry.Labels.SequenceEqual(["Name"]) &&
                modules.PrepareScript(entry, _ => "", _ => true) is null);
            Check("scripts.runConfirmed", modules.PrepareScript(entry, _ => "value", _ => false) is null);
            var plan = modules.PrepareScript(entry, _ => "a b", name => name == file);
            Check("scripts.submit", plan?.ArgumentList.Last() == "a b" && !plan.UseShellExecute);
            using var output = new StreamReader(new MemoryStream(new byte[9000]));
            Check("scripts.screen-output", !entry.Silent && Modules.Drain(output).GetAwaiter().GetResult().Length == 8192);
            File.Delete(file);
            Check("core.reloadScripts", !modules.Search("script fixture").Any());
        }
        finally { directory.Delete(true); }
        var window = new MainWindow(preview:true);
        var settings = window.Settings().Select(x => x.Title).ToArray();
        Check("core.module", settings.Contains("Appearance"));
        Check("core.settings", window.Search("settings").Any(x => x.Title == "Jump Settings"));
        Check("core.reloadApplications", settings.Contains("Reload applications"));
        Check("core.restart", settings.Contains("Restart Jump"));
        Check("core.quit", settings.Contains("Quit Jump"));
        var calc = window.Search("1250*4").ToArray();
        Check("calculator.module", calc.Length == 2 && !window.Search("1/0").Any());
        Check("calculator.copyFormatted", calc[0].Title == "5,000" && calc[0].Detail == "Copy result");
        Check("calculator.copyRaw", calc[1].Title == "5000" && calc[1].Detail == "Copy raw value");
        window.Close();
        Console.WriteLine($"{Passed.Count} Windows command and behavior checks passed.");
    }
}
