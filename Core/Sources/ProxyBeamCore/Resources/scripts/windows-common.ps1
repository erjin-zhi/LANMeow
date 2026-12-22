$PbKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
$PbDir = Join-Path $env:LOCALAPPDATA 'proxy-beam'
$PbBackup = Join-Path $PbDir 'backup.json'

# 通过 WinINet 的官方接口修改「当前用户 / 局域网连接」的代理设置，并通知已打开的程序立即生效。
if (-not ('ProxyBeam.SysProxy' -as [type])) {
  Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace ProxyBeam {
  public static class SysProxy {
    [StructLayout(LayoutKind.Explicit)]
    struct OptionValue {
      [FieldOffset(0)] public int dwValue;
      [FieldOffset(0)] public IntPtr pszValue;
      [FieldOffset(0)] public System.Runtime.InteropServices.ComTypes.FILETIME ftValue;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct Option { public int dwOption; public OptionValue Value; }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct OptionList { public int dwSize; public IntPtr pszConnection; public int dwOptionCount; public int dwOptionError; public IntPtr pOptions; }

    [DllImport("wininet.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern bool InternetSetOption(IntPtr hInternet, int dwOption, IntPtr lpBuffer, int dwBufferLength);

    // flags: 1 = 直连，2 = 手动代理，4 = 自动配置脚本（PAC），可以相加
    public static bool Apply(int flags, string server, string bypass, string pacUrl) {
      Option[] options = new Option[4];
      options[0].dwOption = 1; options[0].Value.dwValue = flags;
      options[1].dwOption = 2; options[1].Value.pszValue = Marshal.StringToHGlobalUni(server ?? "");
      options[2].dwOption = 3; options[2].Value.pszValue = Marshal.StringToHGlobalUni(bypass ?? "");
      options[3].dwOption = 4; options[3].Value.pszValue = Marshal.StringToHGlobalUni(pacUrl ?? "");
      int optionSize = Marshal.SizeOf(typeof(Option));
      IntPtr buffer = Marshal.AllocCoTaskMem(optionSize * options.Length);
      for (int i = 0; i < options.Length; i++) {
        Marshal.StructureToPtr(options[i], new IntPtr(buffer.ToInt64() + i * optionSize), false);
      }
      OptionList list = new OptionList();
      list.dwSize = Marshal.SizeOf(typeof(OptionList));
      list.pszConnection = IntPtr.Zero;
      list.dwOptionCount = options.Length;
      list.dwOptionError = 0;
      list.pOptions = buffer;
      IntPtr listPointer = Marshal.AllocCoTaskMem(list.dwSize);
      Marshal.StructureToPtr(list, listPointer, false);
      bool ok = InternetSetOption(IntPtr.Zero, 75, listPointer, list.dwSize);
      Marshal.FreeCoTaskMem(listPointer);
      Marshal.FreeCoTaskMem(buffer);
      for (int i = 1; i < options.Length; i++) { Marshal.FreeHGlobal(options[i].Value.pszValue); }
      InternetSetOption(IntPtr.Zero, 39, IntPtr.Zero, 0);
      InternetSetOption(IntPtr.Zero, 37, IntPtr.Zero, 0);
      return ok;
    }
  }
}
'@
}

function Get-PbCurrent {
  $item = Get-ItemProperty -Path $PbKey -ErrorAction SilentlyContinue
  [ordered]@{
    ProxyEnable   = if ($null -ne $item.ProxyEnable) { [int]$item.ProxyEnable } else { 0 }
    ProxyServer   = [string]$item.ProxyServer
    ProxyOverride = [string]$item.ProxyOverride
    AutoConfigURL = [string]$item.AutoConfigURL
  }
}

function Set-PbProxy($state) {
  $flags = 1
  if ($state.ProxyEnable -eq 1) { $flags += 2 }
  if ($state.AutoConfigURL) { $flags += 4 }
  [ProxyBeam.SysProxy]::Apply($flags, $state.ProxyServer, $state.ProxyOverride, $state.AutoConfigURL)
}
