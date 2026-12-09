# cswap.ps1  -  run several Claude desktop instances side by side, one per account.
#
#   .\cswap.ps1 -Setup            # once: icons, profile folders (copied history), shortcuts
#   .\cswap.ps1 -Launch "Work"    # open (or focus) one profile; the shortcuts call this
#
# Profiles are listed in profiles.json next to this script (copy profiles.example.json).
#
# HOW IT WORKS
# Claude desktop is an Electron app. Electron keeps everything (sign-in, settings,
# session lists, worktree list) in one "user data" folder and allows only ONE running
# copy per folder. Starting it with --user-data-dir=<folder> gives a profile its own
# folder, so each profile signs in separately and all of them can run at once.
#
# HISTORY
# Claude stores the session lists of EVERY account you have ever used inside the one
# default folder, filed by account ID (claude-code-sessions\<accountId>\...). So:
#   - the default profile simply uses the original default folder, untouched;
#   - the other profiles start as a COPY of that folder. Once you sign in to the right
#     account in a window, that window shows that account's old sessions.
# Conversation transcripts and worktrees live in ~\.claude and in your project folders,
# which all instances share, so nothing there is duplicated or lost.
#
# TASKBAR
# Windows groups windows on the taskbar by an "AppUserModelID" (AUMID): a per-app ID
# string. All Claude windows share one by default, so they stack under a single icon.
# After launch this script gives each profile's windows their own AUMID, and stamps the
# same AUMID on that profile's Start Menu shortcut; the taskbar then shows the
# shortcut's icon on that profile's button.
#
# TWO WINDOWS TRAPS (both found the hard way, 2026-11-18)
# 1. The Store (MSIX) build of Claude has "package identity": for its windows the taskbar
#    takes icons from the package and draws a blank page for any other AUMID. So profiles
#    run from a plain copy of the app folder (synced from the Store install on launch).
# 2. Anything started from inside Claude (like Claude Code's shell) has its writes to
#    AppData silently redirected into Claude's private sandbox, invisible to Explorer and
#    to shortcuts. So CSwap keeps its data in %USERPROFILE%\.cswap, never under AppData.

param(
    [switch]$Setup,
    [string]$Launch,
    [switch]$ImportLogins
)

$ErrorActionPreference = 'Stop'   # stop on the first error instead of carrying on

# ---- Profiles -----------------------------------------------------------------
# Read from profiles.json next to this script, so the script itself holds no personal
# data and can be shared as is. Each profile: name, label (1-2 characters drawn on the
# icon badge), color (#RRGGBB; avoid orange so it is not mistaken for Claude's own icon)
# and default. default = true means "use Claude's original data folder" (exactly one
# profile). While that profile runs, the normal Claude app cannot (they share the
# folder), so open it from its CSwap shortcut instead of the normal Claude icon.
$ProfilesFile = Join-Path $PSScriptRoot 'profiles.json'
if (-not (Test-Path $ProfilesFile)) {
    throw "profiles.json not found next to cswap.ps1. Copy profiles.example.json to profiles.json and edit it."
}
# @(...) keeps $Profiles an array even when the file lists a single profile.
$Profiles = @((Get-Content $ProfilesFile -Raw | ConvertFrom-Json).profiles)
foreach ($p in $Profiles) {
    foreach ($key in 'name', 'label', 'color', 'default') {
        if ($null -eq $p.$key) { throw "profiles.json: a profile is missing '$key'." }
    }
    if ($p.color -notmatch '^#[0-9A-Fa-f]{6}$') { throw "profiles.json: '$($p.name)' color must look like #1C7ED6." }
}
if (@($Profiles | Where-Object { $_.default -eq $true }).Count -ne 1) {
    throw 'profiles.json: exactly one profile must have "default": true.'
}
# Slugs name folders, icons and taskbar IDs, so two names that differ only in spaces or
# punctuation would collide.
$slugs = $Profiles | ForEach-Object { $_.name -replace '[^A-Za-z0-9]', '' }
if (@($slugs | Select-Object -Unique).Count -ne $Profiles.Count) {
    throw 'profiles.json: profile names must stay different after removing spaces and punctuation.'
}
# --------------------------------------------------------------------------------

# Claude desktop for Windows ships as an MSIX package. Everything machine-specific is
# derived from that package, so the same script works on any PC with it installed.
$Pkg = Get-AppxPackage -Name Claude
if (-not $Pkg) { throw 'Claude desktop (MSIX package "Claude") is not installed for this user.' }
# Claude's own data folder (deliberately outside its sandbox), named after the publisher ID.
$DefaultData = Join-Path $env:LOCALAPPDATA "Claude-Data\claude_$($Pkg.PublisherId)"
# Where Windows redirects AppData writes of processes started inside Claude (trap 2).
$SandboxRoot = Join-Path $env:LOCALAPPDATA "Packages\$($Pkg.PackageFamilyName)\LocalCache"
$CSwapData   = Join-Path $env:USERPROFILE '.cswap'                              # profiles, icons, app copy (NOT under AppData, see trap 2)
$AppCopy     = Join-Path $CSwapData 'app'                                       # plain copy of the Store app folder (trap 1)
$ClaudeExe   = Join-Path $AppCopy 'claude.exe'
$AumidPrefix = 'CSwap2'      # bumped from 'CSwap' so no stale taskbar data from the broken attempts is reused
$ScriptPath  = $MyInvocation.MyCommand.Path

if (-not (Test-Path $DefaultData)) { throw "Claude data folder not found: $DefaultData" }

# Copies the Store install's app folder to $AppCopy when the Store version changed, so
# Store updates reach the CSwap profiles on their next launch. robocopy /MIR makes the
# copy an exact mirror (extra files from the old version are removed).
function Sync-AppCopy {
    $pkg = $Pkg
    $stamp = Join-Path $AppCopy '.cswap-version'
    if ((Test-Path $stamp) -and (Get-Content $stamp -Raw).Trim() -eq $pkg.Version) { return }
    if ((Get-Process claude -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $ClaudeExe })) {
        Write-Warning "Claude updated to $($pkg.Version); close all CSwap windows to apply it. Using the old copy for now."
        return
    }
    robocopy (Join-Path $pkg.InstallLocation 'app') $AppCopy /MIR /XF '.cswap-version' /R:1 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "Copying the Claude app failed (robocopy exit code $LASTEXITCODE)" }
    Set-Content $stamp $pkg.Version
}

function Get-Slug($p)    { $p.Name -replace '[^A-Za-z0-9]', '' }                       # 'Side Project' -> 'SideProject'
function Get-Aumid($p)   { "$AumidPrefix.$(Get-Slug $p)" }

# Shortcuts start the launcher through "conhost --headless" (Windows 11's console host
# with no window), because the launcher stays running as the keeper and a plain
# powershell.exe -WindowStyle Hidden still leaves a console button on the taskbar.
$Conhost = Join-Path $env:SystemRoot 'System32\conhost.exe'
function Get-LaunchArgs($p) {
    "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$ScriptPath`" -Launch `"$($p.Name)`""
}
function Get-DataDir($p) { if ($p.Default) { $DefaultData } else { Join-Path $CSwapData "profiles\$(Get-Slug $p)" } }
# The icon style is part of the file name: Explorer caches icons by path, so a new look
# needs a new path to show up without a reboot. Bump it whenever the drawing changes.
$IconStyle = 'logo2'
function Get-IconPath($p){ Join-Path $CSwapData "icons\$(Get-Slug $p)-$IconStyle.ico" }
function Get-Profile($name) {
    $p = $Profiles | Where-Object { $_.Name -eq $name }
    if (-not $p) { throw "No profile named '$name'. Known: $($Profiles.Name -join ', ')" }
    $p
}

# ---- Icon drawing ----------------------------------------------------------------
# Writes a real multi-size .ico by hand. (.NET's Icon.Save() is NOT used: for icons
# made from a bitmap it writes a 16-colour file with no size info, which Windows
# shows as a blank page.) An .ico is a 6-byte header, one 16-byte directory entry per
# image, then the images.
#
# Look: the Claude logo, with a coloured badge carrying the profile label in the top
# right corner. The logo comes from the Store install's tile image, which has wide
# transparent margins (the logo fills the middle half), so only that middle is used.
function New-ProfileIcon($p) {
    Add-Type -AssemblyName System.Drawing
    $logoFile = Join-Path $Pkg.InstallLocation 'Assets\Square310x310Logo.scale-400.png'
    if (-not (Test-Path $logoFile)) { throw "Claude logo not found: $logoFile" }
    $logo = [System.Drawing.Image]::FromFile($logoFile)
    $crop = New-Object System.Drawing.RectangleF ($logo.Width * 0.24), ($logo.Height * 0.24), ($logo.Width * 0.52), ($logo.Height * 0.52)
    $badgeBrush = New-Object System.Drawing.SolidBrush ([System.Drawing.ColorTranslator]::FromHtml($p.Color))

    $sizes = @(256, 64, 48, 40, 32, 24, 20, 16)   # in-between sizes are what the taskbar uses at 125/150% scaling
    $pngs  = New-Object 'System.Collections.Generic.List[byte[]]'
    foreach ($s in $sizes) {
        $bmp = New-Object System.Drawing.Bitmap $s, $s
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.SmoothingMode = 'AntiAlias'; $g.TextRenderingHint = 'AntiAliasGridFit'; $g.InterpolationMode = 'HighQualityBicubic'
        $g.ScaleTransform($s / 256, $s / 256)                   # draw on a 256 grid, scaled to $s

        # Logo, nudged down-left so the badge has room in the top-right corner.
        $g.DrawImage($logo, (New-Object System.Drawing.RectangleF 0, 52, 204, 204), $crop, [System.Drawing.GraphicsUnit]::Pixel)

        # Badge: white ring (so it stays readable on the orange logo and on dark taskbars),
        # then the coloured disc, then the label. Large on purpose: the taskbar shows the
        # icon at about 24 px, where a small badge's text is unreadable.
        $g.FillEllipse([System.Drawing.Brushes]::White, 100, 0, 156, 156)
        $g.FillEllipse($badgeBrush, 110, 10, 136, 136)
        $fontPx = if ($p.Label.Length -le 1) { 100 } else { 74 }   # shrink text for 2-character labels
        $font = New-Object System.Drawing.Font 'Segoe UI', $fontPx, ([System.Drawing.FontStyle]::Bold), ([System.Drawing.GraphicsUnit]::Pixel)
        $fmt = New-Object System.Drawing.StringFormat; $fmt.Alignment = 'Center'; $fmt.LineAlignment = 'Center'
        $g.DrawString($p.Label, $font, [System.Drawing.Brushes]::White, (New-Object System.Drawing.RectangleF 104, 14, 148, 136), $fmt)
        $g.Dispose()
        & {
            # Every size uses the classic bitmap (DIB) format. Tested 2026-11-18: with PNG
            # entries the taskbar drew the icon as a blank page, although LoadImage and
            # ExtractIconEx both accepted the file.
            # Layout: 40-byte BITMAPINFOHEADER (height doubled, a quirk of .ico), the
            # 32-bit BGRA pixels bottom row first, then a 1-bit transparency mask (all
            # zero here because the alpha channel already carries transparency).
            $rect = New-Object System.Drawing.Rectangle 0, 0, $s, $s
            $data = $bmp.LockBits($rect, 'ReadOnly', [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
            $pixels = New-Object byte[] ($s * $s * 4)
            [System.Runtime.InteropServices.Marshal]::Copy($data.Scan0, $pixels, 0, $pixels.Length)  # rows top-down, BGRA
            $bmp.UnlockBits($data)
            $maskRow = [int]([Math]::Ceiling($s / 32) * 4)                   # mask rows padded to 4 bytes
            $ms = New-Object System.IO.MemoryStream
            $bw = New-Object System.IO.BinaryWriter $ms
            $bw.Write([uint32]40); $bw.Write([int32]$s); $bw.Write([int32]($s * 2))   # header size, width, height x2
            $bw.Write([uint16]1); $bw.Write([uint16]32); $bw.Write([uint32]0)          # planes, bits per pixel, no compression
            $bw.Write([uint32]($pixels.Length + $maskRow * $s))                       # image size
            $bw.Write([int32]0); $bw.Write([int32]0); $bw.Write([uint32]0); $bw.Write([uint32]0)
            for ($row = $s - 1; $row -ge 0; $row--) { $bw.Write($pixels, $row * $s * 4, $s * 4) }  # flip to bottom-up
            $bw.Write((New-Object byte[] ($maskRow * $s)))
            $bw.Flush()
            $pngs.Add($ms.ToArray())                                          # list name kept: holds any image bytes
        }
        $bmp.Dispose()
    }

    $path = Get-IconPath $p
    New-Item -ItemType Directory -Force (Split-Path $path) | Out-Null
    # Remove this profile's icons in older styles.
    Get-ChildItem (Split-Path $path) -Filter "$(Get-Slug $p)*.ico" | Where-Object { $_.FullName -ne $path } | Remove-Item -Force
    $w = New-Object System.IO.BinaryWriter ([System.IO.File]::Create($path))
    $w.Write([uint16]0); $w.Write([uint16]1); $w.Write([uint16]$sizes.Count)    # header: reserved, type 1 = icon, image count
    $offset = 6 + 16 * $sizes.Count                                             # first image starts after the directory
    for ($i = 0; $i -lt $sizes.Count; $i++) {
        $dim = if ($sizes[$i] -ge 256) { 0 } else { $sizes[$i] }                # 0 means 256 in the .ico format
        $w.Write([byte]$dim); $w.Write([byte]$dim); $w.Write([byte]0); $w.Write([byte]0)  # width, height, palette, reserved
        $w.Write([uint16]1); $w.Write([uint16]32)                               # colour planes, bits per pixel
        $w.Write([uint32]$pngs[$i].Length); $w.Write([uint32]$offset)           # image size, image position
        $offset += $pngs[$i].Length
    }
    foreach ($png in $pngs) { $w.Write($png) }
    $w.Close()
    $logo.Dispose()
}

# ---- Scratch-session path repair ---------------------------------------------------
# Sessions started with "no folder" run in <data folder>\scratch-workspaces\... and Claude
# shows them as "No folder" only when that path is inside ITS OWN data folder. Copied
# session files still point into the original folder, so the copy lists every scratch
# workspace as a separate project folder. This rewrites those paths to the copy.
# Only plain JSON files are touched (session files and the worktree list), never the
# browser databases.
function Repair-ScratchPaths($p) {
    if ($p.Default) { return }
    if ((Get-MainPids $p).Count -gt 0) { throw "Close '$($p.Name)' first: it would overwrite the repaired files when it exits." }
    $dir = Get-DataDir $p
    # Older sessions point at where Claude kept its data before it moved to Claude-Data:
    # %APPDATA%\Claude, or the same folder as seen inside the Store-app sandbox. Those
    # scratch folders were moved into the current data folder, so all three map to the copy.
    $oldRoots = @(
        $DefaultData,
        (Join-Path $env:APPDATA 'Claude'),
        (Join-Path $SandboxRoot 'Roaming\Claude'),
        # Where this copy lived before CSwap moved out of AppData (trap 2), in both spellings.
        (Join-Path $env:LOCALAPPDATA "CSwap\profiles\$(Get-Slug $p)"),
        (Join-Path $SandboxRoot "Local\CSwap\profiles\$(Get-Slug $p)")
    )
    # Inside JSON a backslash is written as two, so match the escaped form.
    $froms = $oldRoots | ForEach-Object { ($_ + '\scratch-workspaces\').Replace('\', '\\') }
    $to    = ($dir + '\scratch-workspaces\').Replace('\', '\\')
    $files = @(Get-ChildItem (Join-Path $dir 'claude-code-sessions'), (Join-Path $dir 'local-agent-mode-sessions') -Recurse -File -Filter *.json) +
             @(Get-Item (Join-Path $dir 'git-worktrees.json') -ErrorAction SilentlyContinue)
    $utf8 = New-Object System.Text.UTF8Encoding $false            # write back without a byte-order mark, like Claude does
    $changed = 0
    foreach ($f in $files) {
        $text = [System.IO.File]::ReadAllText($f.FullName)
        $new = $text
        foreach ($from in $froms) {
            $new = [regex]::Replace($new, [regex]::Escape($from), $to.Replace('$', '$$'), 'IgnoreCase')
        }
        if ($new -ceq $text) { continue }                          # nothing to fix in this file
        [System.IO.File]::WriteAllText($f.FullName, $new, $utf8)
        $changed++
    }
    Write-Host "[$($p.Name)] scratch paths repaired in $changed file(s)"
}

# ---- Win32 helper: per-window taskbar identity ------------------------------------
# C# compiled on the fly. It sets four window properties through the Windows Shell
# property store: relaunch command, relaunch icon, relaunch name, and the AUMID.
# It also swaps the window's own icon (WM_SETICON) so the running button shows ours.
$TaskbarCs = @'
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public static class CSwapTaskbar {
    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    public struct PROPERTYKEY { public Guid fmtid; public uint pid; }

    // PROPVARIANT is 24 bytes on 64-bit; we only use the "string pointer" variant.
    [StructLayout(LayoutKind.Explicit, Size = 24)]
    public struct PROPVARIANT { [FieldOffset(0)] public ushort vt; [FieldOffset(8)] public IntPtr p; }

    [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPropertyStore {
        int GetCount(out uint c);
        int GetAt(uint i, out PROPERTYKEY k);
        int GetValue(ref PROPERTYKEY k, out PROPVARIANT v);
        int SetValue(ref PROPERTYKEY k, ref PROPVARIANT v);
        int Commit();
    }

    [DllImport("shell32.dll")] static extern int SHGetPropertyStoreForWindow(IntPtr hwnd, ref Guid iid, out IPropertyStore store);
    delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr l);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern int GetWindowTextLength(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr LoadImage(IntPtr inst, string name, uint type, int cx, int cy, uint flags);

    static readonly Guid AppUserModelFmt = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3");

    static void SetString(IPropertyStore s, uint pid, string value) {
        var key = new PROPERTYKEY { fmtid = AppUserModelFmt, pid = pid };
        var pv = new PROPVARIANT { vt = 31 /* VT_LPWSTR */, p = Marshal.StringToCoTaskMemUni(value) };
        int hr = s.SetValue(ref key, ref pv);
        Marshal.FreeCoTaskMem(pv.p);
        if (hr != 0) throw new Exception("SetValue failed, HRESULT 0x" + hr.ToString("X"));
    }

    // Visible, titled top-level windows owned by the given process IDs.
    public static IntPtr[] FindWindows(uint[] pids) {
        var set = new HashSet<uint>(pids);
        var found = new List<IntPtr>();
        EnumWindows((h, l) => {
            uint pid; GetWindowThreadProcessId(h, out pid);
            if (set.Contains(pid) && IsWindowVisible(h) && GetWindowTextLength(h) > 0) found.Add(h);
            return true;
        }, IntPtr.Zero);
        return found.ToArray();
    }

    // Reads a string property of the window's store; null when it is not set.
    static string GetString(IPropertyStore s, uint pid) {
        var key = new PROPERTYKEY { fmtid = AppUserModelFmt, pid = pid };
        PROPVARIANT pv;
        if (s.GetValue(ref key, out pv) != 0) return null;
        string value = pv.vt == 31 /* VT_LPWSTR */ ? Marshal.PtrToStringUni(pv.p) : null;
        PropVariantClear(ref pv);                     // GetValue hands us a copy; free it (the keeper calls this every 15 s)
        return value;
    }
    [DllImport("ole32.dll")] static extern int PropVariantClear(ref PROPVARIANT pv);

    // ITaskbarList: the shell's interface for adding and removing taskbar buttons.
    [ComImport, Guid("56FDF342-FD6D-11d0-958A-006097C9A090"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface ITaskbarList { void HrInit(); void AddTab(IntPtr h); void DeleteTab(IntPtr h); void ActivateTab(IntPtr h); void SetActiveAlt(IntPtr h); }
    [ComImport, Guid("56FDF344-FD6D-11d0-958A-006097C9A090")] class TaskbarListClass {}

    public static void Apply(IntPtr hwnd, string aumid, string relaunchCmd, string displayName, string iconPath) {
        Guid iid = typeof(IPropertyStore).GUID;
        IPropertyStore store;
        int hr = SHGetPropertyStoreForWindow(hwnd, ref iid, out store);
        if (hr != 0) throw new Exception("SHGetPropertyStoreForWindow failed, HRESULT 0x" + hr.ToString("X"));
        bool newTag = GetString(store, 5) != aumid;    // first time this window gets our AUMID
        if (newTag) {
            // Relaunch properties first; Windows reads them together with the AUMID.
            SetString(store, 2, relaunchCmd);          // PKEY_AppUserModel_RelaunchCommand
            SetString(store, 3, iconPath + ",0");      // PKEY_AppUserModel_RelaunchIconResource ("file,index")
            SetString(store, 4, displayName);          // PKEY_AppUserModel_RelaunchDisplayNameResource
            SetString(store, 5, aumid);                // PKEY_AppUserModel_ID  -> separate taskbar group
            store.Commit();
        }
        Marshal.ReleaseComObject(store);

        // The window was already on the taskbar before it had our AUMID, and the taskbar
        // picks its button at that moment. Changing the AUMID afterwards does not always
        // move it: a cold-started window of one profile once stayed on another profile's button
        // for good. Removing and re-adding the button makes the taskbar group it again by
        // the AUMID it has now. Done once per window, since the button blinks.
        if (newTag) {
            var taskbar = (ITaskbarList)new TaskbarListClass();
            taskbar.HrInit();
            taskbar.DeleteTab(hwnd);
            taskbar.AddTab(hwnd);
            Marshal.ReleaseComObject(taskbar);
        }

        // Window icon (what Alt+Tab and the window's title bar show).
        SendMessage(hwnd, 0x80 /* WM_SETICON */, (IntPtr)1 /* ICON_BIG */,   GetIcon(iconPath, 256));
        SendMessage(hwnd, 0x80,                  (IntPtr)0 /* ICON_SMALL */, GetIcon(iconPath, 32));
    }

    // Icon handles die with the process that loaded them, so load each one once and
    // keep it; the launcher stays running while its profile is open.
    static readonly Dictionary<string, IntPtr> icons = new Dictionary<string, IntPtr>();
    static IntPtr GetIcon(string path, int size) {
        string key = path + "|" + size;
        IntPtr h;
        if (icons.TryGetValue(key, out h)) return h;
        h = LoadImage(IntPtr.Zero, path, 1 /* IMAGE_ICON */, size, size, 0x10 /* LR_LOADFROMFILE */);
        if (h == IntPtr.Zero) throw new Exception("Could not load icon " + path);
        icons[key] = h;
        return h;
    }

    // ---- Tray (notification area) icon ----
    // Electron's tray icon belongs to a hidden window of class Electron_NotifyIconHostWindow.
    // The shell identifies a tray icon by (window, numeric id), so anyone who knows both
    // can change its picture and hover text with NIM_MODIFY. Claude's id is small (3 when
    // tested), so we try 0..39 and keep the ones the shell accepts.
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct NOTIFYICONDATA {
        public int cbSize; public IntPtr hWnd; public uint uID; public uint uFlags; public uint uCallbackMessage; public IntPtr hIcon;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string szTip;
        public uint dwState; public uint dwStateMask;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string szInfo;
        public uint uVersion;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)] public string szInfoTitle;
        public uint dwInfoFlags; public Guid guidItem; public IntPtr hBalloonIcon;
    }
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] static extern bool Shell_NotifyIconW(uint msg, ref NOTIFYICONDATA d);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);

    public static int ApplyTray(uint[] pids, string tip, string iconPath) {
        var set = new HashSet<uint>(pids);
        var hosts = new List<IntPtr>();
        EnumWindows((h, l) => {
            uint pid; GetWindowThreadProcessId(h, out pid);
            if (!set.Contains(pid)) return true;
            var sb = new StringBuilder(64); GetClassName(h, sb, 64);
            if (sb.ToString() == "Electron_NotifyIconHostWindow") hosts.Add(h);
            return true;
        }, IntPtr.Zero);

        int matched = 0;
        foreach (var host in hosts) {
            for (uint id = 0; id < 40; id++) {
                var d = new NOTIFYICONDATA();
                d.cbSize = Marshal.SizeOf(typeof(NOTIFYICONDATA));
                d.hWnd = host; d.uID = id;
                d.uFlags = 0x2 | 0x4 | 0x80;       // NIF_ICON | NIF_TIP | NIF_SHOWTIP
                d.hIcon = GetIcon(iconPath, 32);
                d.szTip = tip;
                if (Shell_NotifyIconW(1 /* NIM_MODIFY */, ref d)) matched++;
            }
        }
        return matched;
    }

    // Stamp the same AUMID onto a .lnk shortcut. The taskbar looks up the Start Menu
    // shortcut carrying a window's AUMID to get that button's icon and name, and pins
    // through it, so this is what makes the custom icon stick.
    [ComImport, Guid("00021401-0000-0000-C000-000000000046")] class ShellLink {}
    [ComImport, Guid("0000010b-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPersistFile {
        void GetClassID(out Guid c);
        [PreserveSig] int IsDirty();
        void Load([MarshalAs(UnmanagedType.LPWStr)] string file, uint mode);
        void Save([MarshalAs(UnmanagedType.LPWStr)] string file, bool remember);
        void SaveCompleted([MarshalAs(UnmanagedType.LPWStr)] string file);
        void GetCurFile(out IntPtr file);
    }

    public static void SetShortcutAumid(string lnkPath, string aumid) {
        object link = new ShellLink();
        var file = (IPersistFile)link;
        file.Load(lnkPath, 2 /* STGM_READWRITE */);
        var store = (IPropertyStore)link;
        SetString(store, 5, aumid);                // PKEY_AppUserModel_ID
        store.Commit();
        file.Save(lnkPath, true);
        Marshal.ReleaseComObject(link);
    }
}
'@

function Initialize-Native { if (-not ('CSwapTaskbar' -as [type])) { Add-Type -TypeDefinition $TaskbarCs } }

# Main Electron process of a profile = our app copy's claude.exe, without "--type="
# (helper processes have it), whose command line names the profile's data folder.
# Matching the exe path also skips the Store app and Claude Code's CLI (also claude.exe).
function Get-MainPids($p) {
    $dir = Get-DataDir $p
    @(Get-CimInstance Win32_Process -Filter "Name='claude.exe'" |
      Where-Object { $_.ExecutablePath -eq $ClaudeExe -and $_.CommandLine -notmatch '--type=' -and $_.CommandLine -like "*$dir*" } |
      ForEach-Object { [uint32]$_.ProcessId })
}

# True while the normal (Store) Claude app is open. It uses the same data folder as the
# default profile, so the two cannot run together.
function Test-StoreClaudeRunning {
    [bool](Get-CimInstance Win32_Process -Filter "Name='claude.exe'" |
           Where-Object { $_.ExecutablePath -like '*\WindowsApps\Claude_*' -and $_.CommandLine -notmatch '--type=' })
}

# Tags every visible window and the tray icon of a profile. Returns $false when the
# profile has no window yet.
function Set-ProfileMarks($p) {
    Initialize-Native
    $pids = Get-MainPids $p
    if ($pids.Count -eq 0) { return $false }
    $wins = [CSwapTaskbar]::FindWindows([uint32[]]$pids)
    if ($wins.Count -eq 0) { return $false }
    $relaunch = "`"$Conhost`" $(Get-LaunchArgs $p)"
    foreach ($w in $wins) { [CSwapTaskbar]::Apply($w, (Get-Aumid $p), $relaunch, "Claude - $($p.Name)", (Get-IconPath $p)) }
    [CSwapTaskbar]::ApplyTray([uint32[]]$pids, "Claude - $($p.Name)", (Get-IconPath $p)) | Out-Null
    return $true
}

# Waits for the profile's window, tags it, then keeps re-applying every 15 s while the
# profile runs: Claude can reset its tray icon (status changes, Explorer restarts) and can
# open new windows. Only one keeper per profile runs; a named mutex (a system-wide lock
# with a name) stops a second launch from starting another.
function Start-ProfileKeeper($p) {
    $created = $false
    $mutex = [System.Threading.Mutex]::new($true, "Local\CSwap.Keeper.$(Get-Slug $p)", [ref]$created)
    for ($i = 0; $i -lt 60 -and -not (Set-ProfileMarks $p); $i++) { Start-Sleep -Seconds 1 }   # cold start can take a while
    if ($i -ge 60) { throw "No window appeared for profile '$($p.Name)' within 60 seconds." }
    if (-not $created) { return }                                  # another keeper already looks after this profile
    try {
        while ((Get-MainPids $p).Count -gt 0) {
            Start-Sleep -Seconds 15
            Set-ProfileMarks $p | Out-Null
        }
    } finally { $mutex.ReleaseMutex(); $mutex.Dispose() }
}

# ---- Setup -------------------------------------------------------------------------
if ($Setup) {
    $shell    = New-Object -ComObject WScript.Shell                       # makes .lnk shortcuts
    $desktop  = [Environment]::GetFolderPath('Desktop')
    $startDir = Join-Path ([Environment]::GetFolderPath('Programs')) 'CSwap'
    New-Item -ItemType Directory -Force $startDir | Out-Null
    Sync-AppCopy

    foreach ($p in $Profiles) {
        New-ProfileIcon $p

        $dir = Get-DataDir $p
        if (-not $p.Default) {
            if (Test-Path $dir) {
                Write-Host "[$($p.Name)] profile folder exists, left as is: $dir"
            } else {
                Write-Host "[$($p.Name)] copying history from the default folder (this takes a minute)..."
                # robocopy: /E all subfolders, /R:0 /W:0 skip locked files instead of retrying,
                # /XD and /XF leave out throwaway browser caches, the running app's lock file, and
                # the sign-in cookies (locked while Claude runs; each profile signs in itself anyway).
                robocopy $DefaultData $dir /E /R:0 /W:0 /NFL /NDL /NJH /NP `
                    /XD 'Cache' 'Code Cache' 'GPUCache' 'DawnGraphiteCache' 'DawnWebGPUCache' 'GrShaderCache' 'ShaderCache' 'GPUPersistentCache' 'Crashpad' 'logs' 'sentry' `
                    /XF 'lockfile' 'Cookies' 'Cookies-journal' | Out-Host
                if ($LASTEXITCODE -ge 8) { throw "robocopy failed for $($p.Name) (exit code $LASTEXITCODE)" }  # 0-7 = success
            }
            Repair-ScratchPaths $p    # safe to re-run: files already repaired are skipped
        }

        foreach ($folder in @($desktop, $startDir)) {
            $lnkPath = Join-Path $folder "Claude - $($p.Name).lnk"
            # Delete first: CreateShortcut on an existing file keeps its old properties (e.g. an AUMID).
            Remove-Item $lnkPath -ErrorAction SilentlyContinue
            $lnk = $shell.CreateShortcut($lnkPath)
            $lnk.TargetPath   = $Conhost
            $lnk.Arguments    = Get-LaunchArgs $p
            $lnk.IconLocation = "$(Get-IconPath $p),0"
            $lnk.Save()
            Initialize-Native
            [CSwapTaskbar]::SetShortcutAumid($lnkPath, (Get-Aumid $p))   # links the taskbar button to this icon
        }
        Write-Host "[$($p.Name)] shortcuts created"
    }
    # Ask Explorer to drop cached icons so the new ones show without a reboot.
    & "$env:SystemRoot\System32\ie4uinit.exe" -show
    return
}

# ---- Import logins from Claude's sandbox -------------------------------------------
# Tools run from Claude Code inside the Store Claude (GitHub CLI, Playwright, claude-mem,
# npm, ...) saved their settings and logins into Claude's sandbox copy of AppData (trap 2).
# CSwap profiles run outside the sandbox and read the real AppData, so this copies those
# folders across. It only adds files missing at the destination and never overwrites
# anything. Windows' own folders (Microsoft) and Claude's own are skipped. Re-run it after
# logging in to a tool from the normal Claude app.
if ($ImportLogins) {
    # Are this process's AppData writes redirected? Checking package identity is NOT enough
    # (Claude Code's shell reports none yet is still redirected), so write a probe file and
    # see whether it lands in the sandbox folder.
    $probeName = "cswap-probe-$([guid]::NewGuid().ToString('N'))"
    $probe = Join-Path $env:LOCALAPPDATA $probeName
    Set-Content $probe 'probe'
    $inSandbox = Test-Path (Join-Path $SandboxRoot "Local\$probeName")
    Remove-Item $probe
    $log = Join-Path $CSwapData 'import-logins.log'

    if ($inSandbox) {
        # Re-run this script through WMI: the WMI service starts the process itself, so it
        # gets no package identity and writes to the real AppData.
        Remove-Item $log -ErrorAction SilentlyContinue
        $cmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$ScriptPath`" -ImportLogins"
        $r = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $cmd }
        if ($r.ReturnValue -ne 0) { throw "Could not start the import outside the sandbox (WMI code $($r.ReturnValue))" }
        Write-Host 'Running outside the sandbox...'
        while (Get-Process -Id $r.ProcessId -ErrorAction SilentlyContinue) { Start-Sleep -Seconds 2 }
        if (-not (Test-Path $log)) { throw 'The import produced no log; it failed before starting.' }
        Get-Content $log
        return
    }

    $sandbox = $SandboxRoot
    $lines = @("Import from $sandbox  ($(Get-Date -Format 'yyyy-MM-dd HH:mm'))")
    try {
        foreach ($root in @(@{ Name = 'Roaming'; Dest = $env:APPDATA }, @{ Name = 'Local'; Dest = $env:LOCALAPPDATA })) {
            Get-ChildItem (Join-Path $sandbox $root.Name) -Directory -Force |
                Where-Object { $_.Name -notin @('Claude', 'Microsoft', 'Google') } |
                ForEach-Object {
                    $dst = Join-Path $root.Dest $_.Name
                    # /XC /XN /XO: skip files that exist at the destination in any version, so only
                    # missing files are copied. /R:0 /W:0: skip locked files instead of waiting.
                    robocopy $_.FullName $dst /E /XC /XN /XO /R:0 /W:0 /NFL /NDL /NJH /NJS /NP | Out-Null
                    $code = $LASTEXITCODE
                    $lines += "{0,-8} {1,-25} {2}" -f $root.Name, $_.Name, $(if ($code -ge 8) { "FAILED (robocopy $code)" } elseif ($code -band 1) { 'copied' } else { 'already there' })
                }
        }
    } catch { $lines += "ERROR: $($_.Exception.Message)" }
    Set-Content $log $lines
    return
}

# ---- Launch ------------------------------------------------------------------------
if ($Launch) {
    $p = Get-Profile $Launch
    if ($p.Default -and (Test-StoreClaudeRunning)) {
        # The launcher runs hidden, so tell the user with a dialog instead of a console error.
        Add-Type -AssemblyName PresentationFramework
        [System.Windows.MessageBox]::Show("The normal Claude app is open and uses the same data as '$($p.Name)'.`n`nQuit it (tray icon > Quit), then open '$($p.Name)' again.", 'CSwap') | Out-Null
        return
    }
    Sync-AppCopy
    Start-Process -FilePath $ClaudeExe -ArgumentList "--user-data-dir=`"$(Get-DataDir $p)`""
    Start-ProfileKeeper $p      # stays running in the background until the profile closes
    return
}

Write-Host 'Usage: .\cswap.ps1 -Setup   |   .\cswap.ps1 -Launch "<profile name>"'
