// Opens a GPU with Direct3D 11 and asks which video decoders it has. Used by
// Set-VMGpu.ps1 in the guest: the device's status is OK even when the
// driver files are missing or do not fit, but opening it then fails.
// Compiled by Add-Type in Windows PowerShell 5.1, so C# 5 only.
using System;
using System.Runtime.InteropServices;

public static class VMGpuProbe
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct AdapterDesc
    {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Description;
        public uint VendorId, DeviceId, SubSysId, Revision;
        public UIntPtr DedicatedVideoMemory, DedicatedSystemMemory, SharedSystemMemory;
        public long Luid;
    }

    [DllImport("dxgi.dll")]
    static extern int CreateDXGIFactory1(ref Guid iid, out IntPtr factory);
    [DllImport("d3d11.dll")]
    static extern int D3D11CreateDevice(IntPtr adapter, int driverType, IntPtr software, uint flags,
        IntPtr levels, uint levelCount, uint sdkVersion, out IntPtr device, out int level, out IntPtr context);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int EnumAdapters(IntPtr self, uint index, out IntPtr adapter);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int GetDesc(IntPtr self, out AdapterDesc desc);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int CheckVideoDecoderFormat(IntPtr self, ref Guid profile, int format, out int supported);

    // The method at a position of a COM object's table.
    static T Method<T>(IntPtr self, int index) where T : class
    {
        IntPtr entry = Marshal.ReadIntPtr(Marshal.ReadIntPtr(self), index * IntPtr.Size);
        return (T)(object)Marshal.GetDelegateForFunctionPointer(entry, typeof(T));
    }

    static bool Decodes(IntPtr video, string profile)
    {
        Guid id = new Guid(profile);
        int supported;
        const int NV12 = 103;
        return Method<CheckVideoDecoderFormat>(video, 13)(video, ref id, NV12, out supported) >= 0 && supported != 0;
    }

    // "OK: <name>, decodes H.264, H.265", or what failed.
    public static string Run(uint vendorId)
    {
        Guid factoryId = new Guid("770aae78-f26f-4dba-a829-253c83d1b387");
        IntPtr factory;
        int result = CreateDXGIFactory1(ref factoryId, out factory);
        if (result < 0) return string.Format("DXGI does not start (0x{0:X8})", result);
        try
        {
            IntPtr adapter;
            for (uint i = 0; Method<EnumAdapters>(factory, 7)(factory, i, out adapter) >= 0; i++)
            {
                try
                {
                    AdapterDesc desc;
                    if (Method<GetDesc>(adapter, 8)(adapter, out desc) < 0 || desc.VendorId != vendorId) continue;
                    return Open(adapter, desc.Description);
                }
                finally { Marshal.Release(adapter); }
            }
            return "Direct3D does not list the GPU";
        }
        finally { Marshal.Release(factory); }
    }

    static string Open(IntPtr adapter, string name)
    {
        IntPtr device, context, video;
        int level;
        int result = D3D11CreateDevice(adapter, 0, IntPtr.Zero, 0, IntPtr.Zero, 0, 7, out device, out level, out context);
        if (result < 0) return string.Format("Direct3D 11 cannot open {0} (0x{1:X8})", name, result);
        try
        {
            Guid videoId = new Guid("10ec4d5b-975a-4689-b9e4-d0aac30fe333");
            if (Marshal.QueryInterface(device, ref videoId, out video) < 0) return name + " offers no video decoding";
            try
            {
                bool h264 = Decodes(video, "1b81be68-a0c7-11d3-b984-00c04f2e73c5");
                bool h265 = Decodes(video, "5b11d51b-2f4c-4452-bcc3-09f2a1160cc0");
                if (!h264 && !h265) return name + " decodes neither H.264 nor H.265";
                return "OK: " + name + ", decodes " + (h264 ? "H.264" : "") + (h264 && h265 ? " and " : "") + (h265 ? "H.265" : "");
            }
            finally { Marshal.Release(video); }
        }
        finally { Marshal.Release(context); Marshal.Release(device); }
    }
}
