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

    static void Require(bool passed, string what)
    {
        if (!passed) throw new Exception($"Failed: {what}");
    }

    static void CheckCatalog(string directory)
    {
        var file = Path.Combine(directory, "apps.index");
        var catalog = new Catalog(directory);
        Require(catalog.Load() == null, "a missing index is empty");
        var icon = new byte[Indexer.IconBytes];
        icon[0] = icon[3] = 255;
        Indexer.Write(file, [("Plain", "plain", null, false, null), ("Décor", "decor", @"C:\Apps\Decor.exe", true, icon)]);
        var entries = catalog.Load()!;
        Require(entries.Length == 2 && entries[0] is { Target: null, Admin: false, Icon: -1 } && entries[1] is { Title: "Décor", Target: @"C:\Apps\Decor.exe", Admin: true }, "index round trip");
        Require(catalog.Icon(entries[0].Icon) == null && catalog.Icon(entries[1].Icon) is { Width: 64 }, "icons load on demand");
        Require(ReferenceEquals(catalog.Icon(entries[1].Icon), catalog.Icon(entries[1].Icon)), "visible icons are shared");
        Indexer.Write(Path.Combine(directory, "short"), [("A", "a", null, false, icon)]);
        var damaged = new Catalog(Directory.CreateDirectory(Path.Combine(directory, "damaged")).FullName);
        File.WriteAllBytes(Path.Combine(directory, "damaged", "apps.index"), File.ReadAllBytes(Path.Combine(directory, "short"))[..^9]);
        Require(damaged.Load() == null, "a truncated index is rejected");
        // The file stays open for icons, so release it before the directory is removed.
        File.WriteAllText(Path.Combine(directory, "damaged", "apps.index"), "bad");
        Require(damaged.Load() == null, "a foreign index is rejected");
        catalog.Close();
        Require(catalog.Icon(entries[1].Icon) == null, "a closed index has no icons");

        byte[] straight = [200, 100, 50, 128], opaque = [200, 100, 50, 0], ready = [100, 50, 25, 128];
        int center = (31 * 64 + 31) * 4;
        Require(Indexer.Normalize(straight, 1, 1)[center..(center + 4)].SequenceEqual(ready), "straight alpha is premultiplied");
        Require(Indexer.Normalize(ready, 1, 1)[center..(center + 4)].SequenceEqual(ready), "premultiplied alpha is kept");
        Require(Indexer.Normalize(opaque, 1, 1)[center + 3] == 255, "icons without alpha are opaque");
    }

    [STAThread]
    static void Main()
    {
        CultureInfo.CurrentCulture = CultureInfo.InvariantCulture;
        var apps = new Apps(() => {}, ("Jump Fixture", "fixture", @"C:\Apps\JumpFixture.exe", false),
            ("Windows Shell", "shell", Path.Combine(Environment.SystemDirectory, "cmd.exe"), true));
        var fixture = apps.Search("jfi").Single();
        Check("apps.module", fixture.Title == "Jump Fixture" && !apps.Search("not here").Any());
        var actions = apps.Actions(fixture).Select(x => x.Title).ToArray();
        var restricted = apps.Actions(apps.Search("shell").Single()).Select(x => x.Title).ToArray();
        Check("apps.open", actions.First() == "Open");
        Check("apps.runAsAdministrator", restricted[1] == "Run as administrator" && !actions.Contains("Run as administrator")
            && apps.AdminAction(apps.Search("shell").Single()) is { Stay: true } && apps.AdminAction(fixture) == null);
        Require(Indexer.CanElevate(@"C:\Apps\A.EXE", 0) && Indexer.CanElevate(@"C:\Windows\a.msc", 0) && Indexer.CanElevate(null, 2), "desktop apps can be elevated");
        Require(!Indexer.CanElevate(null, 0) && !Indexer.CanElevate(null, 1) && !Indexer.CanElevate(@"C:\Docs\a.html", 0), "Store apps and documents cannot be elevated");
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
            Check("caffeine.configure", Has("caffeine 2h", "Keep awake for 2 hours"));
            Check("caffeine.parseDuration", !modules.Search("caffeine 0h").Any() && !modules.Search("caffeine 999h").Any());
            Check("caffeine.start", Has("caffeine 30m","Keep awake for 30 minutes"));
            var options = modules.Search("caffeine").Single().Options!;
            string[] Rows(string text) => options.Rows(text).Select(x => x.Title).ToArray();
            Check("caffeine.screen-duration", Rows("").SequenceEqual(["Keep awake for 30 minutes", "Keep awake for 1 hour", "Keep awake for 2 hours", "Keep awake for 4 hours", "Keep awake indefinitely"])
                && Rows("1.5").Single() == "Keep awake for 1 hour 30 minutes" && Rows("45m").Single() == "Keep awake for 45 minutes"
                && new[] { "90m", "1h30m", "1 h 30 m", "1 hour 30 mins" }.All(x => Rows(x).Single() == "Keep awake for 1 hour 30 minutes")
                && Rows("0").Length == 0 && Rows("999").Length == 0 && options.Rows("2h").Single().Detail.StartsWith("Until "));
            string[] Menu() => modules.TrayMenu().Select(x => x.Title).ToArray();
            modules.Search("caffeine 30m").Single().Run();
            var ends = Menu()[0];
            modules.TrayMenu().Single(x => x.Title == "Extend 30 minutes").Run!();
            var extended = Menu()[0];
            modules.Search("caffeine forever").Single().Run();
            var forever = Menu();
            modules.TrayMenu().Last().Run!();
            byte[] dark = Tray.Draw(16, false), light = Tray.Draw(16, true);
            Check("caffeine.statusItem", ends.Contains("On until") && extended.Contains("On until") && extended != ends
                && forever.SequenceEqual(["Caffeine  ·  On indefinitely", "Turn off"]) && Has("caffeine", "Turn on Caffeine")
                && Enumerable.Range(0, 256).Any(i => dark[i * 4 + 3] > 200 && dark[i * 4] == 255 && light[i * 4 + 3] > 200 && light[i * 4] == 0));
            Check("darkMode.module", Has("dark","Dark mode"));
            Check("darkMode.toggle", Has("light","Light mode") && !Has("dark","Light mode"));
            // Never run these rows. They act on the real computer.
            Check("power.restart", Has("restart", "Restart computer") && Has("reboot", "Restart computer"));
            Check("power.shutDown", Has("shut down", "Shut down computer") && Has("shutdown", "Shut down computer"));
            Check("power.signOut", Has("sign out", "Sign out") && Has("log out", "Sign out"));
            Check("power.sleep", Has("sleep", "Sleep"));
            Check("power.lock", Has("lock", "Lock"));
            string[] power = ["Restart computer", "Shut down computer", "Sign out", "Sleep", "Lock"];
            Require(!new[] { "re", "sh", "lo", "start", "down", "out", "computer", "off", "clock", "restart jump" }.Any(x => modules.Search(x).Any(row => power.Contains(row.Title))), "partial matches never offer power commands");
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
            Require(modules.PrepareScript(entry with { Labels = ["?Optional"] }, _ => null, _ => true) is null, "cancelling an optional prompt stops the script");
            Require(modules.PrepareScript(entry with { Labels = ["?Optional"] }, _ => "", _ => true) != null, "an optional prompt can be empty");
            File.Delete(file);
            Check("core.reloadScripts", !modules.Search("script fixture").Any());
        }
        finally { directory.Delete(true); }
        var cache = Directory.CreateTempSubdirectory("jump-index-");
        try { CheckCatalog(cache.FullName); }
        finally { cache.Delete(true); }
        Require(fixture.ToString() == "Jump Fixture", "rows announce their title");
        var window = new MainWindow(preview:true);
        var settings = window.Settings().Select(x => x.Title).ToArray();
        Check("core.module", settings.Contains("Appearance"));
        Check("core.settings", window.Search("settings").Any(x => x.Title == "Jump Settings"));
        Check("core.reloadApplications", settings.Contains("Reload applications"));
        Check("core.restart", settings.Contains("Restart Jump"));
        Check("core.quit", settings.Contains("Quit Jump"));
        Require(new[] { "it", "ui", "qu", "jump", "art" }.All(q => !window.Search(q).Any(x => x.Title is "Quit Jump" or "Restart Jump")), "partial matches never offer to close Jump");
        Require(window.Search("quit").Any(x => x.Title == "Quit Jump") && window.Search("restart").Any(x => x.Title == "Restart Jump"), "deliberate queries still work");
        var calc = window.Search("1250*4").ToArray();
        Check("calculator.module", calc.Length == 2 && !window.Search("1/0").Any());
        Check("calculator.copyFormatted", calc[0].Title == "5,000" && calc[0].Detail == "Copy result");
        Check("calculator.copyRaw", calc[1].Title == "5000" && calc[1].Detail == "Copy raw value");
        window.Close();
        Console.WriteLine($"{Passed.Count} Windows command and behavior checks passed.");
    }
}
