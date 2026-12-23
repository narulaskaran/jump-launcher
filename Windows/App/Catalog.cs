using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace Jump;

// Index file: magic, count, then title, id, target, administrator flag and icon flag per app, followed by
// one fixed-size premultiplied BGRA block for each flagged app.
internal static class Indexer
{
    internal const int Side = 64, IconBytes = Side * Side * 4, Magic = 0x324A584A;

    [DllImport("user32.dll")] static extern nint SetThreadDpiAwarenessContext(nint context);

    internal static int Run(string output)
    {
        int code = 1;
        var thread = new Thread(() =>
        {
            // Windows keeps a separate icon cache for DPI-aware threads that can hold stale placeholders.
            SetThreadDpiAwarenessContext(-1);
            try { Write(output, Discover().Select(a => (a.Title, a.Id, a.Target, a.Admin, IconFor(@"shell:AppsFolder\" + a.Id) ?? IconFor(a.Target)))); code = 0; }
            catch (Exception e) { Program.Log("index", e); }
        });
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        thread.Join();
        return code;
    }

    internal static void Write(string output, IEnumerable<(string Title, string Id, string? Target, bool Admin, byte[]? Icon)> source)
    {
        var apps = source.ToArray();
        using var file = new BinaryWriter(File.Create(output), Encoding.UTF8);
        file.Write(Magic);
        file.Write(apps.Length);
        foreach (var app in apps)
        {
            file.Write(app.Title); file.Write(app.Id); file.Write(app.Target ?? ""); file.Write(app.Admin); file.Write(app.Icon != null);
        }
        foreach (var app in apps) if (app.Icon != null) file.Write(app.Icon);
    }

    // Desktop programs can be elevated. Store apps, documents and links cannot.
    // Host environment 2 is a packaged desktop app such as Terminal, which has no target path.
    internal static bool CanElevate(string? target, int host) => host == 2 ||
        Path.GetExtension(target)?.ToLowerInvariant() is ".exe" or ".msc" or ".bat" or ".cmd" or ".com";

    static (string Title, string Id, string? Target, bool Admin)[] Discover()
    {
        // Windows already merges per-user and common Start shortcuts with packaged apps in AppsFolder.
        dynamic shell = Activator.CreateInstance(Type.GetTypeFromProgID("Shell.Application", true)!)!;
        dynamic items = shell.NameSpace("shell:AppsFolder").Items();
        var found = new Dictionary<string, (string Title, string Id, string? Target, bool Admin)>(StringComparer.OrdinalIgnoreCase);
        int count = items.Count;
        for (int i = 0; i < count; i++)
        {
            try
            {
                dynamic item = items.Item(i);
                if (item is null) continue;
                string? title = item.Name, id = item.Path;
                if (string.IsNullOrWhiteSpace(title) || string.IsNullOrWhiteSpace(id)) continue;
                string? target = item.ExtendedProperty("System.Link.TargetParsingPath") as string;
                if (target == null || !Path.IsPathFullyQualified(target)) target = null;
                object? host = item.ExtendedProperty("System.AppUserModel.HostEnvironment");
                found.TryAdd(id, (title, id, target, CanElevate(target, host == null ? 0 : Convert.ToInt32(host))));
            }
            catch (COMException) { /* A stale shortcut must not invalidate the rest. */ }
        }
        if (found.Count == 0) throw new InvalidOperationException("Windows returned no applications.");
        return found.Values.OrderBy(a => a.Title, StringComparer.CurrentCultureIgnoreCase).ToArray();
    }

    [ComImport, Guid("bcc18b79-ba16-442f-80c4-8a59c30c463b"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IImageFactory
    {
        [PreserveSig] int GetImage(NativeSize size, uint flags, out nint bitmap);
    }
    [StructLayout(LayoutKind.Sequential)] struct NativeSize { public int Width, Height; }
    [StructLayout(LayoutKind.Sequential)] struct Bitmap { public int Type, Width, Height, Stride; public short Planes, Bits; public nint Data; }
    [StructLayout(LayoutKind.Sequential)] struct Header { public int Size, Width, Height; public short Planes, Bits; public int Compression, ImageSize, X, Y, Used, Important; }
    [DllImport("shell32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    static extern int SHCreateItemFromParsingName(string name, nint bind, ref Guid iid, [MarshalAs(UnmanagedType.Interface)] out IImageFactory factory);
    [DllImport("gdi32.dll")] static extern bool DeleteObject(nint obj);
    [DllImport("gdi32.dll")] static extern int GetObject(nint obj, int size, out Bitmap info);
    [DllImport("gdi32.dll")] static extern int GetDIBits(nint dc, nint bitmap, int start, int lines, byte[] bits, ref Header header, uint usage);
    [DllImport("user32.dll")] static extern nint GetDC(nint hwnd);
    [DllImport("user32.dll")] static extern int ReleaseDC(nint hwnd, nint dc);

    static byte[]? IconFor(string? name)
    {
        if (name == null) return null;
        var iid = typeof(IImageFactory).GUID;
        if (SHCreateItemFromParsingName(name, 0, ref iid, out var factory) != 0) return null;
        nint bitmap = 0, dc = GetDC(0);
        try
        {
            if (factory.GetImage(new NativeSize { Width = Side, Height = Side }, 4, out bitmap) != 0 || GetObject(bitmap, Marshal.SizeOf<Bitmap>(), out var info) == 0
                || info.Width is < 1 or > Side || info.Height is < 1 or > Side) return null;
            var source = new byte[info.Width * info.Height * 4];
            var header = new Header { Size = Marshal.SizeOf<Header>(), Width = info.Width, Height = -info.Height, Planes = 1, Bits = 32 };
            if (GetDIBits(dc, bitmap, 0, info.Height, source, ref header, 0) == 0) return null;
            return Normalize(source, info.Width, info.Height);
        }
        finally
        {
            ReleaseDC(0, dc);
            if (bitmap != 0) DeleteObject(bitmap);
            Marshal.ReleaseComObject(factory);
        }
    }

    // Shell icons arrive opaque without alpha, with straight alpha or already premultiplied.
    internal static byte[] Normalize(byte[] source, int width, int height)
    {
        bool opaque = true, straight = false;
        for (int i = 0; i < source.Length; i += 4)
        {
            if (source[i + 3] != 0) opaque = false;
            if (Math.Max(source[i], Math.Max(source[i + 1], source[i + 2])) > source[i + 3]) straight = true;
        }
        var icon = new byte[IconBytes];
        int left = (Side - width) / 2, top = (Side - height) / 2;
        for (int y = 0; y < height; y++)
            for (int x = 0; x < width; x++)
            {
                int from = (y * width + x) * 4, to = ((y + top) * Side + x + left) * 4;
                int alpha = opaque ? 255 : source[from + 3];
                for (int c = 0; c < 3; c++) icon[to + c] = (byte)(straight && !opaque ? source[from + c] * alpha / 255 : source[from + c]);
                icon[to + 3] = (byte)alpha;
            }
        return icon;
    }
}

internal sealed record Entry(string Title, string Id, string? Target, bool Admin = false, long Icon = -1)
{
    public string Path => @"shell:AppsFolder\" + Id;
}

// Keeps names in memory and reads icons only for rows that are on screen.
internal sealed class Catalog(string directory)
{
    readonly string index = Path.Combine(directory, "apps.index");
    readonly object gate = new();
    readonly Dictionary<long, ImageSource> icons = [];
    FileStream? file;
    int busy;

    public bool Busy => Volatile.Read(ref busy) == 1;
    public DateTime Updated { get; private set; }

    public Entry[]? Load()
    {
        lock (gate)
        {
            file?.Dispose();
            file = null;
            icons.Clear();
            try
            {
                var stream = File.Open(index, FileMode.Open, FileAccess.Read, FileShare.Read);
                file = stream;
                using var reader = new BinaryReader(stream, Encoding.UTF8, leaveOpen: true);
                if (reader.ReadInt32() != Indexer.Magic) throw new InvalidDataException();
                int count = reader.ReadInt32();
                if (count is < 0 or > 20000) throw new InvalidDataException();
                var rows = new (string Title, string Id, string Target, bool Admin, bool Icon)[count];
                for (int i = 0; i < count; i++) rows[i] = (reader.ReadString(), reader.ReadString(), reader.ReadString(), reader.ReadBoolean(), reader.ReadBoolean());
                long next = stream.Position;
                var entries = new Entry[count];
                for (int i = 0; i < count; i++)
                {
                    entries[i] = new(rows[i].Title, rows[i].Id, rows[i].Target.Length == 0 ? null : rows[i].Target, rows[i].Admin, rows[i].Icon ? next : -1);
                    if (rows[i].Icon) next += Indexer.IconBytes;
                }
                if (next != stream.Length) throw new InvalidDataException();
                return entries;
            }
            catch (Exception e) when (e is IOException or InvalidDataException or UnauthorizedAccessException or FormatException)
            {
                file?.Dispose();
                file = null;
                return null;
            }
        }
    }

    public ImageSource? Icon(long offset)
    {
        if (offset < 0) return null;
        lock (gate)
        {
            if (icons.TryGetValue(offset, out var known)) return known;
            if (file == null || offset + Indexer.IconBytes > file.Length) return null;
            try
            {
                var pixels = new byte[Indexer.IconBytes];
                file.Position = offset;
                file.ReadExactly(pixels);
                var icon = BitmapSource.Create(Indexer.Side, Indexer.Side, 96, 96, PixelFormats.Pbgra32, null, pixels, Indexer.Side * 4);
                icon.Freeze();
                return icons[offset] = icon;
            }
            catch (IOException) { return null; }
        }
    }

    public void Close() { lock (gate) { file?.Dispose(); file = null; icons.Clear(); } }

    public void ReleaseIcons() { lock (gate) icons.Clear(); }

    // Returns false when an update is already running.
    public bool Update(Action<Entry[]?> done)
    {
        if (Interlocked.Exchange(ref busy, 1) == 1) return false;
        Updated = DateTime.UtcNow;
        Task.Run(() =>
        {
            Entry[]? entries = null;
            try
            {
                Directory.CreateDirectory(directory);
                var fresh = index + ".new";
                var info = new ProcessStartInfo(Environment.ProcessPath!) { UseShellExecute = false };
                info.ArgumentList.Add("--index");
                info.ArgumentList.Add(fresh);
                using var child = Process.Start(info)!;
                try { child.PriorityClass = ProcessPriorityClass.BelowNormal; } catch (Exception e) when (e is InvalidOperationException or System.ComponentModel.Win32Exception) { }
                if (!child.WaitForExit(60000)) { child.Kill(); throw new TimeoutException("Application index timed out."); }
                if (child.ExitCode != 0) throw new InvalidOperationException($"Application index failed with {child.ExitCode}.");
                lock (gate)
                {
                    file?.Dispose();
                    file = null;
                    try { File.Move(fresh, index, true); }
                    finally { entries = Load(); }
                }
            }
            catch (Exception e) { Program.Log("catalog", e); }
            finally { Volatile.Write(ref busy, 0); done(entries); }
        });
        return true;
    }
}
