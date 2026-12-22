using System.Runtime.InteropServices;
using System.Text;

namespace Jump;

internal static class StoreWindows
{
    delegate bool Visit(nint window, nint state);
    [StructLayout(LayoutKind.Sequential)] struct Key { public Guid Format; public uint Id; }
    [StructLayout(LayoutKind.Sequential)] struct Variant { public ushort Type; public ushort A, B, C; public nint Text, More; }
    [ComImport, Guid("886d8eeb-8cf2-4446-8d02-cdba1dbdcf99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPropertyStore
    {
        [PreserveSig] int GetCount(out uint count);
        [PreserveSig] int GetAt(uint index, out Key key);
        [PreserveSig] int GetValue(ref Key key, out Variant value);
    }
    [DllImport("user32.dll")] static extern bool EnumWindows(Visit visit, nint state);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(nint window, StringBuilder name, int size);
    [DllImport("user32.dll")] static extern bool PostMessage(nint window, uint message, nint w, nint l);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(nint window);
    [DllImport("shell32.dll")] static extern int SHGetPropertyStoreForWindow(nint window, ref Guid iid, [MarshalAs(UnmanagedType.Interface)] out IPropertyStore store);
    [DllImport("ole32.dll")] static extern int PropVariantClear(ref Variant value);

    internal static List<nint> For(string id)
    {
        var found = new List<nint>();
        EnumWindows((window, _) =>
        {
            var name = new StringBuilder(64);
            GetClassName(window, name, 64);
            if (name.ToString() == "ApplicationFrameWindow" && IsWindowVisible(window) && string.Equals(Identity(window), id, StringComparison.OrdinalIgnoreCase)) found.Add(window);
            return true;
        }, 0);
        return found;
    }

    static string? Identity(nint window)
    {
        var iid = typeof(IPropertyStore).GUID;
        if (SHGetPropertyStoreForWindow(window, ref iid, out var store) != 0) return null;
        try
        {
            var key = new Key { Format = new Guid("9f4c2855-9f79-4b39-a8d0-e1d42de1d5f3"), Id = 5 };
            if (store.GetValue(ref key, out var value) != 0) return null;
            try { return value.Type == 31 ? Marshal.PtrToStringUni(value.Text) : null; }
            finally { PropVariantClear(ref value); }
        }
        finally { Marshal.ReleaseComObject(store); }
    }

    internal static void Close(nint window) => PostMessage(window, 0x10, 0, 0);
    internal static bool IsOpen(nint window) => IsWindowVisible(window);
}
