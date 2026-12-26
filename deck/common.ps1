# Android Stream Deck - server.ps1 / editor.ps1 共通処理 (キー入力・アイコン取得・アプリ解決)

if (-not ('DeckWin' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Threading;

public static class DeckInput {
    [StructLayout(LayoutKind.Sequential)] struct MOUSEINPUT { public int dx; public int dy; public uint mouseData; public uint dwFlags; public uint time; public IntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Sequential)] struct KEYBDINPUT { public ushort wVk; public ushort wScan; public uint dwFlags; public uint time; public IntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Explicit)] struct U { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; }
    [StructLayout(LayoutKind.Sequential)] struct INPUT { public uint type; public U u; }
    [DllImport("user32.dll", SetLastError = true)] static extern uint SendInput(uint n, INPUT[] inputs, int cb);

    const uint EXT = 1, KEYUP = 2, UNICODE = 4;

    static readonly Dictionary<string, ushort> Map = new Dictionary<string, ushort>(StringComparer.OrdinalIgnoreCase) {
        {"ctrl",0x11},{"control",0x11},{"shift",0x10},{"alt",0x12},{"win",0x5B},
        {"enter",0x0D},{"return",0x0D},{"esc",0x1B},{"escape",0x1B},{"tab",0x09},{"space",0x20},
        {"backspace",0x08},{"delete",0x2E},{"del",0x2E},{"insert",0x2D},{"ins",0x2D},
        {"home",0x24},{"end",0x23},{"pageup",0x21},{"pgup",0x21},{"pagedown",0x22},{"pgdn",0x22},
        {"left",0x25},{"up",0x26},{"right",0x27},{"down",0x28},
        {"printscreen",0x2C},{"prtsc",0x2C},{"capslock",0x14},
        {"plus",0xBB},{"minus",0xBD},{"comma",0xBC},{"period",0xBE},
        {"volume_mute",0xAD},{"volume_down",0xAE},{"volume_up",0xAF},
        {"media_next",0xB0},{"media_prev",0xB1},{"media_stop",0xB2},{"media_play_pause",0xB3}
    };
    static readonly HashSet<ushort> Extended = new HashSet<ushort> {
        0x21,0x22,0x23,0x24,0x25,0x26,0x27,0x28,0x2C,0x2D,0x2E,0x5B
    };

    static INPUT Key(ushort vk, bool up) {
        var i = new INPUT(); i.type = 1; i.u.ki.wVk = vk;
        i.u.ki.dwFlags = (up ? KEYUP : 0) | (Extended.Contains(vk) ? EXT : 0);
        return i;
    }

    public static ushort VkOf(string name) { return Vk(name.Trim()); }
    static ushort Vk(string name) {
        ushort v;
        if (Map.TryGetValue(name, out v)) return v;
        if (name.Length == 1) {
            char c = char.ToUpperInvariant(name[0]);
            if ((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) return (ushort)c;
        }
        int n;
        if (name.Length >= 2 && (name[0] == 'f' || name[0] == 'F') && int.TryParse(name.Substring(1), out n) && n >= 1 && n <= 24)
            return (ushort)(0x6F + n);
        // 名前の無いキーは仮想キーコードで: "vk186" (記号キーや日本語入力のキーなど。マクロ記録で使う)
        if (name.Length > 2 && name.StartsWith("vk", StringComparison.OrdinalIgnoreCase) && int.TryParse(name.Substring(2), out n) && n > 0 && n < 255)
            return (ushort)n;
        throw new ArgumentException("unknown key: " + name);
    }

    // "ctrl+shift+m"、スペース区切りで連続入力 ("ctrl+c ctrl+v")
    public static void Keys(string spec) {
        foreach (var combo in spec.Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries)) {
            var vks = new List<ushort>();
            foreach (var n in combo.Split('+')) vks.Add(Vk(n.Trim()));
            var seq = new List<INPUT>();
            foreach (var v in vks) seq.Add(Key(v, false));
            for (int k = vks.Count - 1; k >= 0; k--) seq.Add(Key(vks[k], true));
            Send(seq);
            Thread.Sleep(30);
        }
    }

    public static void Text(string s) {
        var seq = new List<INPUT>();
        foreach (char c in s) {
            if (c == '\r') continue;
            if (c == '\n') { seq.Add(Key(0x0D, false)); seq.Add(Key(0x0D, true)); continue; }
            for (int up = 0; up < 2; up++) {
                var i = new INPUT(); i.type = 1; i.u.ki.wScan = c;
                i.u.ki.dwFlags = UNICODE | (up == 1 ? KEYUP : 0);
                seq.Add(i);
            }
        }
        Send(seq);
    }

    // ---- トラックパッド (端末のトラックパッドページ) ----
    static INPUT Mouse(uint flags, int dx, int dy, int data) {
        var i = new INPUT(); i.type = 0; i.u.mi.dwFlags = flags; i.u.mi.dx = dx; i.u.mi.dy = dy; i.u.mi.mouseData = (uint)data;
        return i;
    }
    // 相対移動だと Windows の「ポインターの精度を高める」の加速が重なって飛びすぎるので、今の位置 + 移動量を絶対座標で送る
    [StructLayout(LayoutKind.Sequential)] struct PT { public int x, y; }
    [DllImport("user32.dll")] static extern bool GetCursorPos(out PT p);
    [DllImport("user32.dll")] static extern int GetSystemMetrics(int i);
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr ctx);
    public static void MouseMove(int dx, int dy) {
        IntPtr old = IntPtr.Zero;
        try { old = SetThreadDpiAwarenessContext((IntPtr)(-4) /* PER_MONITOR_AWARE_V2: 拡大率の違うモニターでも実際のピクセルで計算 */); } catch { }
        try { MoveAbs(dx, dy); }
        finally { if (old != IntPtr.Zero) SetThreadDpiAwarenessContext(old); }
    }
    static void MoveAbs(int dx, int dy) {
        PT c;
        if (!GetCursorPos(out c)) { Send(new List<INPUT> { Mouse(0x0001, dx, dy, 0) }); return; }
        int vx = GetSystemMetrics(76), vy = GetSystemMetrics(77), vw = GetSystemMetrics(78), vh = GetSystemMetrics(79);   // 仮想画面 (全モニター)
        int x = Math.Max(vx, Math.Min(vx + vw - 1, c.x + dx)), y = Math.Max(vy, Math.Min(vy + vh - 1, c.y + dy));
        // 絶対座標の SendInput はペンタブレット扱いになり、環境によってカーソルが描かれなくなる
        //   → SetCursorPos で位置を決め、普通のマウスと同じ相対移動 (0, 0) を送ってアプリに動きを知らせる
        if (!SetCursorPos(x, y)) {
            int ax = (int)Math.Round((x - vx) * 65535.0 / Math.Max(1, vw - 1)), ay = (int)Math.Round((y - vy) * 65535.0 / Math.Max(1, vh - 1));
            Send(new List<INPUT> { Mouse(0x0001 | 0x8000 | 0x4000 /* MOVE | ABSOLUTE | VIRTUALDESK */, ax, ay, 0) });
            return;
        }
        Send(new List<INPUT> { Mouse(0x0001, 0, 0, 0) });
    }
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    // b: l / r / m、op: down / up / click / dbl
    public static void MouseButton(string b, string op) {
        uint down = b == "r" ? 0x0008u : b == "m" ? 0x0020u : 0x0002u, up = down << 1;
        var seq = new List<INPUT>();
        for (int k = 0; k < (op == "dbl" ? 2 : 1); k++) {
            if (op != "up") seq.Add(Mouse(down, 0, 0, 0));
            if (op != "down") seq.Add(Mouse(up, 0, 0, 0));
        }
        Send(seq);
    }
    // ホイール: v = 縦 (正で上へ)、h = 横 (正で右へ)。120 で 1 目盛り (細かい値で滑らかに)
    public static void Wheel(int v, int h) {
        var seq = new List<INPUT>();
        if (v != 0) seq.Add(Mouse(0x0800, 0, 0, v));
        if (h != 0) seq.Add(Mouse(0x1000, 0, 0, h));
        if (seq.Count > 0) Send(seq);
    }
    // ピンチ = Ctrl + ホイール (ブラウザ・画像ビューアなどの拡大縮小)
    public static void Zoom(int v) {
        bool held = (GetAsyncKeyState(0x11) & 0x8000) != 0;
        var seq = new List<INPUT>();
        if (!held) seq.Add(Key(0x11, false));
        seq.Add(Mouse(0x0800, 0, 0, v));
        if (!held) seq.Add(Key(0x11, true));
        Send(seq);
    }
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int vk);
    public static void KeyHold(string name, bool up) { Send(new List<INPUT> { Key(Vk(name.Trim()), up) }); }

    // ローマ字を日本語入力 (IME) にそのまま打ち込む (端末のフリック入力。変換は PC の IME で)
    [DllImport("user32.dll")] static extern short VkKeyScanW(char c);
    public static void Romaji(string s) {
        var seq = new List<INPUT>();
        foreach (char c in s) {
            short r = VkKeyScanW(c);
            if (r == -1) continue;
            ushort vk = (ushort)(r & 0xFF); bool sh = (r & 0x100) != 0;
            if (sh) seq.Add(Key(0x10, false));
            seq.Add(Key(vk, false)); seq.Add(Key(vk, true));
            if (sh) seq.Add(Key(0x10, true));
        }
        if (seq.Count > 0) Send(seq);
    }
    [StructLayout(LayoutKind.Sequential)] struct RECTX { public int l, t, r, b; }
    [StructLayout(LayoutKind.Sequential)] struct GUITHREADINFO { public int cbSize, flags; public IntPtr active, focus, capture, menuOwner, moveSize, caret; public RECTX rc; }
    [DllImport("user32.dll")] static extern bool GetGUIThreadInfo(uint tid, ref GUITHREADINFO gi);
    [DllImport("imm32.dll")] static extern IntPtr ImmGetDefaultIMEWnd(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr SendMessageTimeout(IntPtr h, uint msg, IntPtr w, IntPtr l, uint flags, uint timeout, out IntPtr res);
    static IntPtr ImeCtl(IntPtr ime, int cmd, int val) {
        IntPtr r;
        SendMessageTimeout(ime, 0x283 /* WM_IME_CONTROL */, (IntPtr)cmd, (IntPtr)val, 2 /* ABORTIFHUNG */, 200, out r);
        return r;
    }
    // 前面のアプリの日本語入力をオン (ひらがな) にする。オンにできたら true
    public static bool ImeOn() {
        IntPtr fg = GetForegroundWindow();
        var gi = new GUITHREADINFO(); gi.cbSize = Marshal.SizeOf(typeof(GUITHREADINFO));
        IntPtr target = GetGUIThreadInfo(GetWindowThreadProcessId(fg, IntPtr.Zero), ref gi) && gi.focus != IntPtr.Zero ? gi.focus : fg;
        IntPtr ime = ImmGetDefaultIMEWnd(target);
        if (ime == IntPtr.Zero) return false;
        if (ImeCtl(ime, 5 /* GETOPENSTATUS */, 0) == IntPtr.Zero) ImeCtl(ime, 6 /* SETOPENSTATUS */, 1);
        int cm = (int)ImeCtl(ime, 1 /* GETCONVERSIONMODE */, 0);
        if ((cm & 1) == 0) ImeCtl(ime, 2 /* SETCONVERSIONMODE */, 0x19);   // 半角英数 → ひらがな (ローマ字入力)
        return true;
    }

    static void Send(List<INPUT> seq) {
        var a = seq.ToArray();
        uint r = SendInput((uint)a.Length, a, Marshal.SizeOf(typeof(INPUT)));
        if (r != a.Length) throw new InvalidOperationException("SendInput failed (" + Marshal.GetLastWin32Error() + ")");
    }

    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr h);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, IntPtr pid);
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint a, uint b, bool attach);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("user32.dll", EntryPoint = "GetWindowThreadProcessId")] static extern uint GetWindowPid(IntPtr h, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, System.Text.StringBuilder sb, int n);

    // 前面ウィンドウの情報 (Smart Profiles 用)
    public static IntPtr Foreground() { return GetForegroundWindow(); }
    public static uint ProcessOf(IntPtr h) { uint pid; GetWindowPid(h, out pid); return pid; }
    public static string Title(IntPtr h) { var sb = new System.Text.StringBuilder(512); GetWindowText(h, sb, sb.Capacity); return sb.ToString(); }

    // 指定ウィンドウを前面に出す (最小化なら元に戻す)。成功したら true
    public static bool Focus(IntPtr h) {
        if (IsIconic(h)) ShowWindow(h, 9 /* SW_RESTORE */);
        if (GetForegroundWindow() == h) return true;
        // 「最後の入力を受けたプロセス」扱いになるよう、無害なマウス移動 (0,0) を送る
        var m = new INPUT(); m.type = 0; m.u.mi.dwFlags = 0x0001;
        Send(new List<INPUT> { m });
        uint fg = GetWindowThreadProcessId(GetForegroundWindow(), IntPtr.Zero), me = GetCurrentThreadId();
        bool attached = fg != 0 && fg != me && AttachThreadInput(me, fg, true);
        BringWindowToTop(h);
        SetForegroundWindow(h);
        if (attached) AttachThreadInput(me, fg, false);
        for (int i = 0; i < 20 && GetForegroundWindow() != h; i++) Thread.Sleep(25);
        return GetForegroundWindow() == h;
    }
}

// 既定のスピーカー / マイクのミュート状態を読み書き (Core Audio)
[ComImport, Guid("5CDF2C82-841E-4546-9722-0CF74078229A"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IAudioEndpointVolume {
    int RegisterControlChangeNotify(IntPtr p); int UnregisterControlChangeNotify(IntPtr p); int GetChannelCount(out uint n);
    int SetMasterVolumeLevel(float f, IntPtr g); int SetMasterVolumeLevelScalar(float f, IntPtr g);
    int GetMasterVolumeLevel(out float f); int GetMasterVolumeLevelScalar(out float f);
    int SetChannelVolumeLevel(uint c, float f, IntPtr g); int SetChannelVolumeLevelScalar(uint c, float f, IntPtr g);
    int GetChannelVolumeLevel(uint c, out float f); int GetChannelVolumeLevelScalar(uint c, out float f);
    int SetMute([MarshalAs(UnmanagedType.Bool)] bool mute, IntPtr eventContext);
    int GetMute([MarshalAs(UnmanagedType.Bool)] out bool mute);
}
[ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDevice { int Activate(ref Guid iid, int ctx, IntPtr p, [MarshalAs(UnmanagedType.IUnknown)] out object o); }
[ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDeviceEnumerator { int EnumAudioEndpoints(int flow, int mask, out IntPtr devs); int GetDefaultAudioEndpoint(int flow, int role, out IMMDevice d); }
[ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] class MMDeviceEnumerator { }

public static class DeckAudio {
    // device: "speaker" (再生) / "mic" (録音)
    static IAudioEndpointVolume Endpoint(string device) {
        var en = (IMMDeviceEnumerator)new MMDeviceEnumerator();
        IMMDevice d;
        int hr = en.GetDefaultAudioEndpoint(device == "mic" ? 1 : 0, 1 /* eMultimedia */, out d);
        if (hr != 0 || d == null) throw new InvalidOperationException(device == "mic" ? "既定のマイクがありません" : "既定のスピーカーがありません");
        var iid = typeof(IAudioEndpointVolume).GUID;
        object o;
        Marshal.ThrowExceptionForHR(d.Activate(ref iid, 23 /* CLSCTX_ALL */, IntPtr.Zero, out o));
        return (IAudioEndpointVolume)o;
    }
    public static bool GetMute(string device) {
        if (device == "allmic") { var l = AllMics(); foreach (var v in l) { bool x; if (v.GetMute(out x) == 0 && !x) return false; } return true; }
        bool m; Marshal.ThrowExceptionForHR(Endpoint(device).GetMute(out m)); return m;
    }
    public static void SetMute(string device, bool mute) {
        if (device == "allmic") { foreach (var v in AllMics()) v.SetMute(mute, IntPtr.Zero); return; }
        Marshal.ThrowExceptionForHR(Endpoint(device).SetMute(mute, IntPtr.Zero));
    }
    // "allmic": 有効なマイクすべて (LINE などの通話アプリが既定以外のマイクを使っていても確実に消す)
    static List<IAudioEndpointVolume> AllMics() {
        var res = new List<IAudioEndpointVolume>();
        IMMDeviceCollectionX c;
        if (((IMMDeviceEnumeratorX)new MMDeviceEnumerator()).EnumAudioEndpoints(1, 1 /* ACTIVE */, out c) == 0 && c != null) {
            uint n; c.GetCount(out n);
            for (uint i = 0; i < n; i++) {
                IMMDeviceX d; object o; var iid = typeof(IAudioEndpointVolume).GUID;
                if (c.Item(i, out d) == 0 && d != null && d.Activate(ref iid, 23, IntPtr.Zero, out o) == 0) res.Add((IAudioEndpointVolume)o);
            }
        }
        if (res.Count == 0) throw new InvalidOperationException("マイクがありません");
        return res;
    }
    // 音量 0〜100
    public static int GetVol(string device) { float f; Marshal.ThrowExceptionForHR(Endpoint(device).GetMasterVolumeLevelScalar(out f)); return (int)Math.Round(f * 100); }
    public static void SetVol(string device, int v) { Marshal.ThrowExceptionForHR(Endpoint(device).SetMasterVolumeLevelScalar(Math.Max(0, Math.Min(100, v)) / 100f, IntPtr.Zero)); }

    // ---- アプリごとの音量 (音量ミキサーと同じ。プロセス名で探す。音を出したことがないアプリは対象なし) ----
    // 既定のスピーカーの音声セッション (pid, セッション)
    static List<KeyValuePair<uint, IAudioSessionControl2>> Sessions() {
        var res = new List<KeyValuePair<uint, IAudioSessionControl2>>();
        var en = (IMMDeviceEnumerator)new MMDeviceEnumerator();
        IMMDevice d;
        if (en.GetDefaultAudioEndpoint(0, 1, out d) != 0 || d == null) return res;
        var iid = typeof(IAudioSessionManager2).GUID;
        object o;
        Marshal.ThrowExceptionForHR(d.Activate(ref iid, 23, IntPtr.Zero, out o));
        IAudioSessionEnumerator se;
        Marshal.ThrowExceptionForHR(((IAudioSessionManager2)o).GetSessionEnumerator(out se));
        int n; se.GetCount(out n);
        for (int i = 0; i < n; i++) {
            IAudioSessionControl2 c;
            if (se.GetSession(i, out c) != 0 || c == null) continue;
            uint pid; c.GetProcessId(out pid);
            if (pid != 0) res.Add(new KeyValuePair<uint, IAudioSessionControl2>(pid, c));
        }
        return res;
    }
    static List<ISimpleAudioVolume> AppSessions(string proc) {
        var pids = new HashSet<uint>();
        foreach (var p in System.Diagnostics.Process.GetProcessesByName(proc)) { pids.Add((uint)p.Id); p.Dispose(); }
        var res = new List<ISimpleAudioVolume>();
        if (pids.Count == 0) return res;
        foreach (var kv in Sessions()) if (pids.Contains(kv.Key)) res.Add((ISimpleAudioVolume)kv.Value);
        return res;
    }
    // 音声のあるアプリのプロセス名 (エディタの候補用)
    public static string[] AppNames() {
        var set = new SortedSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var kv in Sessions()) {
            try { using (var p = System.Diagnostics.Process.GetProcessById((int)kv.Key)) set.Add(p.ProcessName); } catch { }
        }
        var a = new string[set.Count]; set.CopyTo(a); return a;
    }
    // 音量 0〜100。そのアプリの音声が無ければ -1
    public static int GetAppVol(string proc) {
        int best = -1;
        foreach (var s in AppSessions(proc)) { float f; if (s.GetMasterVolume(out f) == 0) best = Math.Max(best, (int)Math.Round(f * 100)); }
        return best;
    }
    public static bool GetAppMute(string proc) {
        foreach (var s in AppSessions(proc)) { bool m; if (s.GetMute(out m) == 0 && !m) return false; }
        return true;
    }
    // 対象の音声があれば true
    public static bool SetAppVol(string proc, int v) {
        var l = AppSessions(proc); var g = Guid.Empty;
        foreach (var s in l) s.SetMasterVolume(Math.Max(0, Math.Min(100, v)) / 100f, ref g);
        return l.Count > 0;
    }
    public static bool SetAppMute(string proc, bool mute) {
        var l = AppSessions(proc); var g = Guid.Empty;
        foreach (var s in l) s.SetMute(mute, ref g);
        return l.Count > 0;
    }
}
// ---- オーディオの出力先・入力先 (既定のデバイス) の一覧と切り替え ----
[ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDeviceEnumeratorX {
    int EnumAudioEndpoints(int flow, int mask, out IMMDeviceCollectionX devs);
    int GetDefaultAudioEndpoint(int flow, int role, out IMMDeviceX d);
}
[ComImport, Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDeviceCollectionX { int GetCount(out uint n); int Item(uint i, out IMMDeviceX d); }
[ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDeviceX {
    int Activate(ref Guid iid, int ctx, IntPtr p, [MarshalAs(UnmanagedType.IUnknown)] out object o);
    int OpenPropertyStore(int access, out IPropertyStoreX ps);
    int GetId([MarshalAs(UnmanagedType.LPWStr)] out string id);
    int GetState(out int st);
}
[StructLayout(LayoutKind.Sequential)] struct PropKeyX { public Guid fmtid; public int pid; }
[StructLayout(LayoutKind.Sequential)] struct PropVarX { public ushort vt; public ushort r1, r2, r3; public IntPtr p; public IntPtr p2; }
[ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IPropertyStoreX {
    int GetCount(out uint n); int GetAt(uint i, out PropKeyX k);
    int GetValue(ref PropKeyX k, out PropVarX v);
}
// Windows のサウンド設定が使っている非公開の IPolicyConfig (Windows 7〜11 で同じ)
[ComImport, Guid("F8679F50-850A-41CF-9C72-430F290290C8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IPolicyConfigX {
    int GetMixFormat(IntPtr a, IntPtr b); int GetDeviceFormat(IntPtr a, int b, IntPtr c); int ResetDeviceFormat(IntPtr a);
    int SetDeviceFormat(IntPtr a, IntPtr b, IntPtr c); int GetProcessingPeriod(IntPtr a, int b, IntPtr c, IntPtr d);
    int SetProcessingPeriod(IntPtr a, IntPtr b); int GetShareMode(IntPtr a, IntPtr b); int SetShareMode(IntPtr a, IntPtr b);
    int GetPropertyValue(IntPtr a, IntPtr b, IntPtr c); int SetPropertyValue(IntPtr a, IntPtr b, IntPtr c);
    int SetDefaultEndpoint([MarshalAs(UnmanagedType.LPWStr)] string id, int role);
    int SetEndpointVisibility(IntPtr a, int b);
}
[ComImport, Guid("870AF99C-171D-4F9E-AF0D-E63DF40C2BC9")] class PolicyConfigClientX { }

public static class DeckAudioDev {
    [DllImport("ole32.dll")] static extern int PropVariantClear(ref PropVarX v);
    static IMMDeviceEnumeratorX En() { return (IMMDeviceEnumeratorX)new MMDeviceEnumerator(); }
    static string Name(IMMDeviceX d) {
        IPropertyStoreX ps;
        if (d.OpenPropertyStore(0 /* STGM_READ */, out ps) != 0 || ps == null) return "";
        var k = new PropKeyX { fmtid = new Guid("A45C254E-DF1C-4EFD-8020-67D146A850E0"), pid = 14 };   // PKEY_Device_FriendlyName
        PropVarX v;
        if (ps.GetValue(ref k, out v) != 0) return "";
        string s = v.vt == 31 /* VT_LPWSTR */ ? Marshal.PtrToStringUni(v.p) : "";
        PropVariantClear(ref v);
        return s ?? "";
    }
    static string Esc(string s) {
        var sb = new System.Text.StringBuilder();
        foreach (char c in s) {
            if (c == '"' || c == '\\') sb.Append('\\').Append(c);
            else if (c < 0x20) sb.AppendFormat("\\u{0:x4}", (int)c);
            else sb.Append(c);
        }
        return sb.ToString();
    }
    // flow: 0 = 出力 (スピーカー等), 1 = 入力 (マイク)
    public static string DefaultId(int flow) {
        IMMDeviceX d; string id;
        if (En().GetDefaultAudioEndpoint(flow, 0 /* eConsole */, out d) != 0 || d == null) return "";
        return d.GetId(out id) == 0 ? id : "";
    }
    // 使える (有効な) デバイスの一覧: [[id, 名前], ...]
    public static List<string[]> Devices(int flow) {
        var res = new List<string[]>();
        IMMDeviceCollectionX c;
        if (En().EnumAudioEndpoints(flow, 1 /* DEVICE_STATE_ACTIVE */, out c) != 0 || c == null) return res;
        uint n; c.GetCount(out n);
        for (uint i = 0; i < n; i++) {
            IMMDeviceX d; string id;
            if (c.Item(i, out d) != 0 || d == null || d.GetId(out id) != 0) continue;
            res.Add(new[] { id, Name(d) });
        }
        return res;
    }
    // エディタ用: [{"id":..,"name":..,"def":true}, ...]
    public static string ListJson(int flow) {
        string def = DefaultId(flow);
        var sb = new System.Text.StringBuilder("[");
        foreach (var x in Devices(flow)) {
            if (sb.Length > 1) sb.Append(',');
            sb.Append("{\"id\":\"").Append(Esc(x[0])).Append("\",\"name\":\"").Append(Esc(x[1])).Append("\",\"def\":").Append(x[0] == def ? "true" : "false").Append('}');
        }
        return sb.Append(']').ToString();
    }
    // 既定のデバイスにする (通常・マルチメディア・通信の 3 つとも)
    public static void SetDefault(string id) {
        var pc = (IPolicyConfigX)new PolicyConfigClientX();
        for (int role = 0; role < 3; role++) Marshal.ThrowExceptionForHR(pc.SetDefaultEndpoint(id, role));
    }
}
[ComImport, Guid("77AA99A0-1BD6-484F-8BC7-2C654C9A9B6F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IAudioSessionManager2 {
    int GetAudioSessionControl(IntPtr g, int f, out IntPtr c); int GetSimpleAudioVolume(IntPtr g, int f, out IntPtr v);
    int GetSessionEnumerator(out IAudioSessionEnumerator e);
}
[ComImport, Guid("E2F5BB11-0570-40CA-ACDD-3AA01277DEE8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IAudioSessionEnumerator { int GetCount(out int n); int GetSession(int i, out IAudioSessionControl2 s); }
[ComImport, Guid("bfb7ff88-7239-4fc9-8fa2-07c950be9c6d"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IAudioSessionControl2 {
    int GetState(out int s); int GetDisplayName(out IntPtr n); int SetDisplayName(IntPtr n, IntPtr g); int GetIconPath(out IntPtr p); int SetIconPath(IntPtr p, IntPtr g);
    int GetGroupingParam(out Guid g); int SetGroupingParam(ref Guid g, IntPtr c); int RegisterAudioSessionNotification(IntPtr n); int UnregisterAudioSessionNotification(IntPtr n);
    int GetSessionIdentifier(out IntPtr s); int GetSessionInstanceIdentifier(out IntPtr s); int GetProcessId(out uint pid);
}
[ComImport, Guid("87CE5498-68D6-44E5-9215-6DA47EF883D8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface ISimpleAudioVolume {
    int SetMasterVolume(float v, ref Guid ctx); int GetMasterVolume(out float v);
    int SetMute([MarshalAs(UnmanagedType.Bool)] bool m, ref Guid ctx); int GetMute([MarshalAs(UnmanagedType.Bool)] out bool m);
}

// OBS Studio との連携 (OBS 内蔵の obs-websocket v5 に接続。切れたら 3 秒ごとに再接続)
public static class DeckObs {
    static readonly System.Web.Script.Serialization.JavaScriptSerializer J = new System.Web.Script.Serialization.JavaScriptSerializer();
    static System.Net.WebSockets.ClientWebSocket ws;
    static readonly object sendLock = new object();
    static Thread th;
    static string url = "ws://127.0.0.1:4455", password = "";
    static int reqId;
    public static volatile bool Connected, Streaming, Recording;
    public static volatile string Scene = "", LastError = "";
    static List<string> scenes = new List<string>(), inputs = new List<string>();
    static readonly Dictionary<string, bool> muted = new Dictionary<string, bool>();
    static readonly HashSet<string> watching = new HashSet<string>();
    static readonly Dictionary<string, string> muteReq = new Dictionary<string, string>();   // requestId → 入力名

    public static void Start(string u, string pw) {
        url = u; password = pw ?? "";
        if (th != null) return;
        th = new Thread(Loop);
        th.IsBackground = true;
        th.Start();
    }

    static void Loop() {
        while (true) {
            try { Session(); }
            catch (Exception e) { var x = e; while (x.InnerException != null) x = x.InnerException; LastError = x.Message; }
            Connected = false;
            try { if (ws != null) ws.Dispose(); } catch { }
            Thread.Sleep(3000);
        }
    }

    static Dictionary<string, object> D(object o) { return o as Dictionary<string, object>; }
    static string B64Sha(string s) {
        using (var h = System.Security.Cryptography.SHA256.Create())
            return Convert.ToBase64String(h.ComputeHash(System.Text.Encoding.UTF8.GetBytes(s)));
    }

    static void Session() {
        ws = new System.Net.WebSockets.ClientWebSocket();
        if (!ws.ConnectAsync(new Uri(url), CancellationToken.None).Wait(3000)) throw new TimeoutException("OBS に接続できません");
        var hello = Recv();
        var hd = D(hello["d"]);
        var ident = new Dictionary<string, object> { { "rpcVersion", 1 }, { "eventSubscriptions", 4 | 8 | 64 } };   // Scenes | Inputs | Outputs
        if (hd != null && hd.ContainsKey("authentication")) {
            var a = D(hd["authentication"]);
            ident["authentication"] = B64Sha(B64Sha(password + a["salt"]) + a["challenge"]);
        }
        SendRaw(new Dictionary<string, object> { { "op", 1 }, { "d", ident } });
        var idm = Recv();
        if (Convert.ToInt32(idm["op"]) != 2) throw new Exception("OBS の認証に失敗しました");
        Connected = true;
        LastError = "";
        Request("GetStreamStatus", null);
        Request("GetRecordStatus", null);
        Request("GetSceneList", null);
        Request("GetInputList", null);
        string[] w; lock (watching) { w = new string[watching.Count]; watching.CopyTo(w); }
        foreach (var n in w) RequestMute(n);
        while (ws.State == System.Net.WebSockets.WebSocketState.Open) Handle(Recv());
    }

    static Dictionary<string, object> Recv() {
        var buf = new byte[65536];
        var ms = new System.IO.MemoryStream();
        while (true) {
            var r = ws.ReceiveAsync(new ArraySegment<byte>(buf), CancellationToken.None).Result;
            if (r.MessageType == System.Net.WebSockets.WebSocketMessageType.Close)
                throw new Exception("OBS が接続を閉じました" + (string.IsNullOrEmpty(ws.CloseStatusDescription) ? "" : ": " + ws.CloseStatusDescription));
            ms.Write(buf, 0, r.Count);
            if (r.EndOfMessage) break;
        }
        return J.Deserialize<Dictionary<string, object>>(System.Text.Encoding.UTF8.GetString(ms.ToArray()));
    }

    static void SendRaw(object o) {
        var bytes = System.Text.Encoding.UTF8.GetBytes(J.Serialize(o));
        lock (sendLock) ws.SendAsync(new ArraySegment<byte>(bytes), System.Net.WebSockets.WebSocketMessageType.Text, true, CancellationToken.None).Wait();
    }

    static string Request(string type, Dictionary<string, object> data) {
        string id = "r" + Interlocked.Increment(ref reqId);
        var d = new Dictionary<string, object> { { "requestType", type }, { "requestId", id } };
        if (data != null) d["requestData"] = data;
        SendRaw(new Dictionary<string, object> { { "op", 6 }, { "d", d } });
        return id;
    }

    static void RequestMute(string input) {
        string id = Request("GetInputMute", new Dictionary<string, object> { { "inputName", input } });
        lock (muteReq) muteReq[id] = input;
    }

    static List<string> Names(object arr, string key, bool reverse) {
        var list = new List<string>();
        var items = arr as System.Collections.IEnumerable;
        if (items == null) return list;
        foreach (var it in items) { var o = D(it); if (o != null && o.ContainsKey(key)) list.Add(o[key] as string); }
        if (reverse) list.Reverse();   // OBS は下から順に返すので、画面の並び (上から) に直す
        return list;
    }

    static void Handle(Dictionary<string, object> m) {
        int op = Convert.ToInt32(m["op"]);
        var d = D(m["d"]);
        if (d == null) return;
        if (op == 5) {
            var e = d.ContainsKey("eventData") ? D(d["eventData"]) : null;
            switch (d["eventType"] as string) {
                case "StreamStateChanged": Streaming = (bool)e["outputActive"]; break;
                case "RecordStateChanged": Recording = (bool)e["outputActive"]; break;
                case "CurrentProgramSceneChanged": Scene = e["sceneName"] as string; break;
                case "SceneListChanged": lock (scenes) scenes = Names(e["scenes"], "sceneName", true); break;
                case "InputMuteStateChanged": lock (muted) muted[(string)e["inputName"]] = (bool)e["inputMuted"]; break;
                case "InputCreated": case "InputRemoved": case "InputNameChanged": Request("GetInputList", null); break;
            }
        } else if (op == 7) {
            var r = d.ContainsKey("responseData") ? D(d["responseData"]) : null;
            if (r == null) return;
            switch (d["requestType"] as string) {
                case "GetStreamStatus": Streaming = (bool)r["outputActive"]; break;
                case "GetRecordStatus": Recording = (bool)r["outputActive"]; break;
                case "GetSceneList":
                    Scene = r["currentProgramSceneName"] as string;
                    lock (scenes) scenes = Names(r["scenes"], "sceneName", true);
                    break;
                case "GetInputList": lock (inputs) inputs = Names(r["inputs"], "inputName", false); break;
                case "GetInputMute": {
                    string id = d["requestId"] as string, name;
                    lock (muteReq) { if (!muteReq.TryGetValue(id, out name)) return; muteReq.Remove(id); }
                    lock (muted) muted[name] = (bool)r["inputMuted"];
                    break;
                }
            }
        }
    }

    static void Need() {
        if (!Connected) throw new InvalidOperationException("OBS に接続できません。OBS を起動し、ツール → WebSocket サーバー設定 で「WebSocket サーバーを有効にする」をオンにしてください");
    }

    // ボタンの操作: stream / record / pause / scene <名前> / mute <入力名>
    public static void Do(string op, string arg) {
        Need();
        switch (op) {
            case "stream": Request("ToggleStream", null); break;
            case "record": Request("ToggleRecord", null); break;
            case "pause": Request("ToggleRecordPause", null); break;
            case "scene": Request("SetCurrentProgramScene", new Dictionary<string, object> { { "sceneName", arg } }); break;
            case "mute": Request("ToggleInputMute", new Dictionary<string, object> { { "inputName", arg } }); break;
            default: throw new ArgumentException("OBS の操作が不明です: " + op);
        }
    }

    // ボタンの表示用の状態: 1 = オン (配信中 / 録画中 / 今のシーン / ミュート中)、0 = オフ、-1 = 不明
    public static int State(string key) {
        if (!Connected) return -1;
        if (key == "stream") return Streaming ? 1 : 0;
        if (key == "record") return Recording ? 1 : 0;
        if (key.StartsWith("scene:")) return Scene == key.Substring(6) ? 1 : 0;
        if (key.StartsWith("mute:")) {
            string n = key.Substring(5);
            bool isNew; lock (watching) isNew = watching.Add(n);
            if (isNew) { try { RequestMute(n); } catch { } }
            bool v; lock (muted) { if (!muted.TryGetValue(n, out v)) return -1; }
            return v ? 1 : 0;
        }
        return -1;
    }

    public static string StatusJson() {
        string[] sc, inp;
        lock (scenes) sc = scenes.ToArray();
        lock (inputs) inp = inputs.ToArray();
        return J.Serialize(new Dictionary<string, object> {
            { "connected", Connected }, { "streaming", Streaming }, { "recording", Recording },
            { "scene", Scene }, { "scenes", sc }, { "inputs", inp }, { "error", LastError } });
    }
}

// 効果音 (MP3 / WAV)。Windows 標準の MCI で再生するので追加のソフトは不要。最大 8 つまで重ねて鳴らせる
public static class DeckSound {
    [DllImport("winmm.dll", CharSet = CharSet.Unicode)]
    static extern int mciSendString(string cmd, System.Text.StringBuilder ret, int len, IntPtr cb);
    [DllImport("winmm.dll", CharSet = CharSet.Unicode)]
    static extern bool mciGetErrorString(int err, System.Text.StringBuilder buf, int len);
    static int n;
    static readonly object lk = new object();

    static void Mci(string cmd) {
        int r = mciSendString(cmd, null, 0, IntPtr.Zero);
        if (r != 0) {
            var sb = new System.Text.StringBuilder(256);
            mciGetErrorString(r, sb, sb.Capacity);
            throw new InvalidOperationException(sb.ToString());
        }
    }

    public static void Play(string path, int volume) {
        lock (lk) {
            string a = "deck" + (n++ % 8);
            mciSendString("close " + a, null, 0, IntPtr.Zero);
            Mci("open \"" + path + "\" type mpegvideo alias " + a);
            mciSendString("setaudio " + a + " volume to " + Math.Max(0, Math.Min(1000, volume * 10)), null, 0, IntPtr.Zero);
            Mci("play " + a);
        }
    }

    public static void StopAll() {
        lock (lk) { for (int i = 0; i < 8; i++) mciSendString("close deck" + i, null, 0, IntPtr.Zero); }
    }
}

// CPU / メモリ使用率 (ライブ表示用。言語に左右されないよう Win32 API で直接読む)
public static class DeckSys {
    [StructLayout(LayoutKind.Sequential)] struct FILETIME { public uint lo; public uint hi; }
    [DllImport("kernel32.dll")] static extern bool GetSystemTimes(out FILETIME idle, out FILETIME kernel, out FILETIME user);
    [StructLayout(LayoutKind.Sequential)] class MEMSTAT {
        public uint len = 64; public uint load;
        public ulong total, avail, totalPage, availPage, totalVirt, availVirt, availExt;
    }
    [DllImport("kernel32.dll")] static extern bool GlobalMemoryStatusEx([In, Out] MEMSTAT m);
    static ulong prevIdle, prevTotal;
    static ulong U(FILETIME f) { return ((ulong)f.hi << 32) | f.lo; }
    // 前回呼んだ時からの CPU 使用率 (%)
    public static int Cpu() {
        FILETIME i, k, u;
        if (!GetSystemTimes(out i, out k, out u)) return 0;
        ulong idle = U(i), total = U(k) + U(u);   // kernel 時間には idle も含まれる
        int r = 0;
        if (prevTotal != 0 && total > prevTotal) r = (int)Math.Round(100.0 * (1.0 - (double)(idle - prevIdle) / (total - prevTotal)));
        prevIdle = idle; prevTotal = total;
        return Math.Max(0, Math.Min(100, r));
    }
    public static int Mem() { var m = new MEMSTAT(); return GlobalMemoryStatusEx(m) ? (int)m.load : 0; }

    // ソケット等のハンドルを子プロセスに引き継がせない (adb のデーモンなどがポートを握ったまま残るのを防ぐ)
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool SetHandleInformation(IntPtr h, uint mask, uint flags);
    public static void NoInherit(IntPtr h) { SetHandleInformation(h, 1 /* HANDLE_FLAG_INHERIT */, 0); }

    // クリップボード: 変わるたびに増える番号 (安く変化を調べられる) と、文字の書き込み (どのスレッドからでも)
    [DllImport("user32.dll")] static extern uint GetClipboardSequenceNumber();
    public static uint ClipSeq() { return GetClipboardSequenceNumber(); }
    public static void SetClipText(string s) {
        Exception err = null;
        var t = new Thread(() => { try { System.Windows.Forms.Clipboard.SetText(s); } catch (Exception e) { err = e; } });
        t.SetApartmentState(ApartmentState.STA);
        t.Start(); t.Join(3000);
        if (err != null) throw err;
    }
}

// PC 全体で効くホットキー (RegisterHotKey)。登録したスレッドで Poll() する
public static class DeckHotkey {
    [StructLayout(LayoutKind.Sequential)] struct MSG { public IntPtr hwnd; public uint message; public IntPtr wParam; public IntPtr lParam; public uint time; public int x; public int y; }
    [DllImport("user32.dll", SetLastError = true)] static extern bool RegisterHotKey(IntPtr h, int id, uint mods, uint vk);
    [DllImport("user32.dll")] static extern bool UnregisterHotKey(IntPtr h, int id);
    [DllImport("user32.dll")] static extern bool PeekMessage(out MSG m, IntPtr h, uint min, uint max, uint remove);
    static readonly List<int> ids = new List<int>();

    // "ctrl+alt+1" を登録。成功なら null、失敗なら理由
    public static string Register(int id, string combo) {
        uint mods = 0; ushort vk = 0; int keys = 0;
        foreach (var raw in combo.Split('+')) {
            var n = raw.Trim().ToLowerInvariant();
            if (n == "") continue;
            if (n == "ctrl" || n == "control") mods |= 2;
            else if (n == "alt") mods |= 1;
            else if (n == "shift") mods |= 4;
            else if (n == "win") mods |= 8;
            else {
                try { vk = DeckInput.VkOf(n); } catch { return "知らないキー: " + n; }
                keys++;
            }
        }
        if (keys != 1) return "キーを 1 つ含めてください (例: ctrl+alt+1)";
        if (mods == 0 && !(vk >= 0x70 && vk <= 0x87)) return "ctrl / alt / shift / win と組み合わせてください (F1〜F24 は単独でも可)";
        if (!RegisterHotKey(IntPtr.Zero, id, mods | 0x4000 /* MOD_NOREPEAT */, vk)) return "使えません (ほかのアプリか Windows が使用中)";
        ids.Add(id);
        return null;
    }
    public static void Clear() { foreach (var id in ids) UnregisterHotKey(IntPtr.Zero, id); ids.Clear(); }
    // 押されたホットキーの id
    public static int[] Poll() {
        var res = new List<int>();
        MSG m;
        while (PeekMessage(out m, IntPtr.Zero, 0x0312 /* WM_HOTKEY */, 0x0312, 1 /* PM_REMOVE */)) res.Add(m.wParam.ToInt32());
        return res.ToArray();
    }
}

// 起動中アプリのウィンドウ探し (タスクバーに出るような普通のウィンドウ。ストアアプリは ApplicationFrameHost の枠ごと)
public static class DeckWin {
    delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, EnumProc f, IntPtr l);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint cmd);
    [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int idx);
    [DllImport("user32.dll")] static extern int GetWindowTextLength(IntPtr h);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, System.Text.StringBuilder sb, int n);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int attr, out int v, int size);

    static string Cls(IntPtr h) { var sb = new System.Text.StringBuilder(128); GetClassName(h, sb, sb.Capacity); return sb.ToString(); }
    static uint Pid(IntPtr h) { uint p; GetWindowThreadProcessId(h, out p); return p; }

    // pids のプロセスのウィンドウ (手前から順)。無ければ空
    public static IntPtr[] Find(int[] pids) {
        var set = new HashSet<uint>(); foreach (var p in pids) set.Add((uint)p);
        var res = new List<IntPtr>();
        EnumWindows((h, l) => {
            if (!IsWindowVisible(h) || GetWindow(h, 4 /* GW_OWNER */) != IntPtr.Zero) return true;
            if ((GetWindowLong(h, -20 /* GWL_EXSTYLE */) & 0x80 /* WS_EX_TOOLWINDOW */) != 0) return true;
            int cloaked; if (DwmGetWindowAttribute(h, 14 /* DWMWA_CLOAKED */, out cloaked, 4) == 0 && cloaked != 0) return true;
            if (GetWindowTextLength(h) == 0) return true;
            if (set.Contains(Pid(h))) { res.Add(h); return true; }
            if (Cls(h) == "ApplicationFrameWindow") {
                bool hit = false;
                EnumChildWindows(h, (c, l2) => { if (set.Contains(Pid(c))) { hit = true; return false; } return true; }, IntPtr.Zero);
                if (hit) res.Add(h);
            }
            return true;
        }, IntPtr.Zero);
        return res.ToArray();
    }

    // そのファイルを開いているらしいウィンドウ (一番手前のもの)。タイトルにファイル名を含む、
    // または「拡張子なしの名前 - アプリ名」(Word などは拡張子を出さない) で始まる。無ければ Zero
    public static IntPtr FindByTitle(string file, string stem) {
        IntPtr found = IntPtr.Zero;
        var cmp = StringComparison.OrdinalIgnoreCase;
        EnumWindows((h, l) => {
            if (!IsWindowVisible(h) || GetWindow(h, 4 /* GW_OWNER */) != IntPtr.Zero) return true;
            if ((GetWindowLong(h, -20) & 0x80) != 0) return true;
            int cloaked; if (DwmGetWindowAttribute(h, 14, out cloaked, 4) == 0 && cloaked != 0) return true;
            if (GetWindowTextLength(h) == 0) return true;
            string t = DeckInput.Title(h).TrimStart('*', ' ');   // 未保存の印 (*) は無視
            bool hit = t.IndexOf(file, cmp) >= 0;
            if (!hit && stem.Length >= 2)
                foreach (var sep in new[] { " - ", " – ", " — " }) if (t.StartsWith(stem + sep, cmp)) { hit = true; break; }
            if (hit) { found = h; return false; }
            return true;
        }, IntPtr.Zero);
        return found;
    }
}

// マクロ記録: エディタで「記録開始」してから押したキーを覚える (最大 60 秒・2000 件。メモリだけで、ファイルには書かない)
//   自分 (Stream Deck) が送ったキーは記録しない
public static class DeckRec {
    delegate IntPtr HookProc(int code, IntPtr w, IntPtr l);
    [DllImport("user32.dll", SetLastError = true)] static extern IntPtr SetWindowsHookEx(int id, HookProc f, IntPtr mod, uint tid);
    [DllImport("user32.dll")] static extern bool UnhookWindowsHookEx(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr h, int c, IntPtr w, IntPtr l);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr GetModuleHandle(string n);
    [StructLayout(LayoutKind.Sequential)] struct RMSG { public IntPtr hwnd; public uint message; public IntPtr wParam; public IntPtr lParam; public uint time; public int x; public int y; }
    [DllImport("user32.dll")] static extern int GetMessage(out RMSG m, IntPtr h, uint a, uint b);
    [DllImport("user32.dll")] static extern bool PostThreadMessage(uint tid, uint msg, IntPtr w, IntPtr l);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [StructLayout(LayoutKind.Sequential)] struct KBD { public uint vk, scan, flags, time; public IntPtr extra; }

    static readonly object gate = new object();
    static List<int[]> ev = new List<int[]>();   // [仮想キー, 1 = 押した / 0 = 離した, 記録開始からのミリ秒]
    static HashSet<int> down = new HashSet<int>();
    static HookProc keep;
    static Thread th;
    static uint tid;
    static System.Diagnostics.Stopwatch sw;
    static volatile int state;   // 0 = 停止, 1 = 開始待ち, 2 = 記録中
    static int maxMs;
    const int MaxEvents = 2000;

    public static int State { get { return state; } }
    public static int Count { get { lock (gate) return ev.Count; } }
    static int delay;
    // 開始待ちの残り (負の値) か、記録の残り (ミリ秒)
    public static int Left {
        get {
            var s = sw; if (s == null) return 0;
            long e = s.ElapsedMilliseconds;
            return state == 1 ? -(int)Math.Max(1, delay - e) : state == 2 ? (int)Math.Max(0, maxMs - e) : 0;
        }
    }

    public static void Start(int delayMs, int maxSec) {
        Stop();
        lock (gate) { ev.Clear(); down.Clear(); }
        maxMs = Math.Max(1, Math.Min(60, maxSec)) * 1000;
        delay = Math.Max(0, Math.Min(10000, delayMs));
        sw = System.Diagnostics.Stopwatch.StartNew();
        state = 1;
        th = new Thread(Run);
        th.IsBackground = true;
        th.Start();
    }

    static void Run() {
        while (state == 1 && sw.ElapsedMilliseconds < delay) Thread.Sleep(50);   // アプリに切り替える時間
        if (state != 1) return;
        tid = GetCurrentThreadId();
        keep = Hook;
        IntPtr h = SetWindowsHookEx(13 /* WH_KEYBOARD_LL */, keep, GetModuleHandle(null), 0);
        if (h == IntPtr.Zero) { state = 0; return; }
        sw = System.Diagnostics.Stopwatch.StartNew();
        state = 2;
        var timer = new Timer(_ => { if (state == 2) { state = 0; PostThreadMessage(tid, 0x12 /* WM_QUIT */, IntPtr.Zero, IntPtr.Zero); } }, null, maxMs, Timeout.Infinite);
        RMSG m;
        while (GetMessage(out m, IntPtr.Zero, 0, 0) > 0) { }
        timer.Dispose();
        UnhookWindowsHookEx(h);
        state = 0;
    }

    static IntPtr Hook(int code, IntPtr w, IntPtr l) {
        if (code >= 0 && state == 2) {
            var k = (KBD)Marshal.PtrToStructure(l, typeof(KBD));
            int msg = w.ToInt32();
            bool isDown = msg == 0x100 || msg == 0x104, isUp = msg == 0x101 || msg == 0x105;
            if ((k.flags & 0x10) == 0 && (isDown || isUp)) {   // 0x10 = LLKHF_INJECTED (プログラムが送ったキー)
                int vk = (int)k.vk;
                lock (gate) {
                    bool repeat = isDown && down.Contains(vk);   // 押しっぱなしの連打は 1 回に
                    if (isDown) down.Add(vk); else down.Remove(vk);
                    if (!repeat && ev.Count < MaxEvents) ev.Add(new[] { vk, isDown ? 1 : 0, (int)sw.ElapsedMilliseconds });
                }
            }
        }
        return CallNextHookEx(IntPtr.Zero, code, w, l);
    }

    public static void Stop() {
        if (state == 2 && tid != 0) PostThreadMessage(tid, 0x12, IntPtr.Zero, IntPtr.Zero);
        state = 0;
        var t = th;
        if (t != null && t != Thread.CurrentThread) t.Join(2000);
        th = null;
    }

    // 記録した内容 (JSON の配列)
    public static string Events() {
        lock (gate) {
            var sb = new System.Text.StringBuilder("[");
            for (int i = 0; i < ev.Count; i++) { if (i > 0) sb.Append(','); sb.Append('[').Append(ev[i][0]).Append(',').Append(ev[i][1]).Append(',').Append(ev[i][2]).Append(']'); }
            return sb.Append(']').ToString();
        }
    }

    public static void Clear() { lock (gate) { ev.Clear(); down.Clear(); } }
}

// ライブ表示: GPU 使用率 (タスク マネージャーと同じ「3D」エンジンの値) とネットワーク速度
public static class DeckStat {
    [DllImport("pdh.dll", CharSet = CharSet.Unicode)] static extern int PdhOpenQuery(string src, IntPtr user, out IntPtr q);
    [DllImport("pdh.dll", CharSet = CharSet.Unicode)] static extern int PdhAddEnglishCounter(IntPtr q, string path, IntPtr user, out IntPtr c);
    [DllImport("pdh.dll")] static extern int PdhCollectQueryData(IntPtr q);
    [DllImport("pdh.dll", CharSet = CharSet.Unicode)] static extern int PdhGetFormattedCounterArray(IntPtr c, uint fmt, ref uint size, out uint count, IntPtr buf);
    [StructLayout(LayoutKind.Sequential)] struct VAL { public uint status; public double v; }
    [StructLayout(LayoutKind.Sequential)] struct ITEM { public IntPtr name; public VAL value; }
    static IntPtr q, c;
    static bool tried;
    static readonly object gate = new object();

    // 0〜100 (まだ測れていない / 使えない時は -1)
    public static int Gpu() {
        lock (gate) {
            if (!tried) {
                tried = true;
                if (PdhOpenQuery(null, IntPtr.Zero, out q) != 0) { q = IntPtr.Zero; return -1; }
                if (PdhAddEnglishCounter(q, @"\GPU Engine(*engtype_3D)\Utilization Percentage", IntPtr.Zero, out c) != 0) { q = IntPtr.Zero; return -1; }
                PdhCollectQueryData(q);
                return -1;
            }
            if (q == IntPtr.Zero || PdhCollectQueryData(q) != 0) return -1;
            uint size = 0, count;
            PdhGetFormattedCounterArray(c, 0x8200 /* DOUBLE | NOCAP100 */, ref size, out count, IntPtr.Zero);
            if (size == 0) return 0;
            IntPtr buf = Marshal.AllocHGlobal((int)size);
            try {
                if (PdhGetFormattedCounterArray(c, 0x8200, ref size, out count, buf) != 0) return -1;
                // プロセスごとの値を、GPU のエンジンごとに合計して一番忙しいエンジンの値にする
                var sum = new Dictionary<string, double>();
                int sz = Marshal.SizeOf(typeof(ITEM));
                for (int k = 0; k < count; k++) {
                    var it = (ITEM)Marshal.PtrToStructure(new IntPtr(buf.ToInt64() + (long)k * sz), typeof(ITEM));
                    if (it.value.status > 1) continue;
                    string n = Marshal.PtrToStringUni(it.name) ?? "";
                    int i = n.IndexOf("luid_"), j = n.IndexOf("_engtype");
                    string key = (i >= 0 && j > i) ? n.Substring(i, j - i) : n;
                    double s; sum.TryGetValue(key, out s); sum[key] = s + it.value.v;
                }
                double mx = 0; foreach (var v in sum.Values) mx = Math.Max(mx, v);
                return (int)Math.Round(Math.Max(0, Math.Min(100, mx)));
            } finally { Marshal.FreeHGlobal(buf); }
        }
    }

    static long lastRx = -1, lastTx;
    static System.Diagnostics.Stopwatch netSw;
    // 受信・送信 (バイト/秒)。初回は 0
    public static long[] Net() {
        long rx = 0, tx = 0;
        foreach (var ni in System.Net.NetworkInformation.NetworkInterface.GetAllNetworkInterfaces()) {
            if (ni.OperationalStatus != System.Net.NetworkInformation.OperationalStatus.Up) continue;
            var t = ni.NetworkInterfaceType;
            if (t == System.Net.NetworkInformation.NetworkInterfaceType.Loopback || t == System.Net.NetworkInformation.NetworkInterfaceType.Tunnel) continue;
            string d = ni.Description ?? "";
            if (d.IndexOf("Virtual", StringComparison.OrdinalIgnoreCase) >= 0 || d.IndexOf("Loopback", StringComparison.OrdinalIgnoreCase) >= 0) continue;   // WSL などの仮想アダプターは数えない (二重になる)
            try { var s = ni.GetIPStatistics(); rx += s.BytesReceived; tx += s.BytesSent; } catch { }
        }
        lock (gate) {
            long[] res = new long[] { 0, 0 };
            if (lastRx >= 0 && netSw != null) {
                double sec = netSw.Elapsed.TotalSeconds;
                if (sec > 0.2) { res[0] = (long)(Math.Max(0, rx - lastRx) / sec); res[1] = (long)(Math.Max(0, tx - lastTx) / sec); }
            }
            lastRx = rx; lastTx = tx;
            netSw = System.Diagnostics.Stopwatch.StartNew();
            return res;
        }
    }
}

// ウィンドウ配置: 左半分・右半分・最大化・別モニターへ など (位置はモニターの作業領域 = タスクバーを除いた範囲に対する割合)
public static class DeckPlace {
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
    [StructLayout(LayoutKind.Sequential)] struct MONITORINFO { public int cbSize; public RECT rcMonitor; public RECT rcWork; public uint dwFlags; }
    delegate bool MonProc(IntPtr m, IntPtr dc, ref RECT r, IntPtr l);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr h, uint f);
    [DllImport("user32.dll")] static extern IntPtr MonitorFromWindow(IntPtr h, uint f);
    [DllImport("user32.dll")] static extern bool GetMonitorInfo(IntPtr m, ref MONITORINFO mi);
    [DllImport("user32.dll")] static extern bool EnumDisplayMonitors(IntPtr dc, IntPtr clip, MonProc f, IntPtr l);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int a, out RECT r, int size);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] static extern bool IsZoomed(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsWindow(IntPtr h);
    [DllImport("user32.dll", SetLastError = true)] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int hh, uint f);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, System.Text.StringBuilder sb, int n);
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr c);
    [DllImport("user32.dll")] static extern IntPtr GetWindowDpiAwarenessContext(IntPtr h);
    [DllImport("user32.dll")] static extern int GetAwarenessFromDpiAwarenessContext(IntPtr c);
    [ThreadStatic] static bool physFrame;   // 対象が高 DPI 対応 (モニターごと) なら DWM の枠 (実ピクセル) を使う

    // 前面のウィンドウ (デスクトップ・タスクバーは対象外)
    public static IntPtr Foreground() {
        IntPtr h = GetForegroundWindow();
        if (h == IntPtr.Zero) return h;
        h = GetAncestor(h, 2 /* GA_ROOT */);
        var sb = new System.Text.StringBuilder(64); GetClassName(h, sb, 64);
        string c = sb.ToString();
        if (c == "Progman" || c == "WorkerW" || c == "Shell_TrayWnd" || c == "Shell_SecondaryTrayWnd") return IntPtr.Zero;
        return h;
    }

    static List<RECT> Monitors() {
        var res = new List<RECT>();
        var hs = new List<IntPtr>();
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (IntPtr m, IntPtr dc, ref RECT r, IntPtr l) => { hs.Add(m); return true; }, IntPtr.Zero);
        foreach (var m in hs) res.Add(Work(m));
        res.Sort((a, b) => a.L != b.L ? a.L.CompareTo(b.L) : a.T.CompareTo(b.T));   // 左のモニターから 1, 2, …
        return res;
    }
    static RECT Work(IntPtr mon) { var mi = new MONITORINFO(); mi.cbSize = Marshal.SizeOf(mi); GetMonitorInfo(mon, ref mi); return mi.rcWork; }
    static int IndexOf(List<RECT> ms, RECT w) { for (int i = 0; i < ms.Count; i++) if (ms[i].L == w.L && ms[i].T == w.T && ms[i].R == w.R && ms[i].B == w.B) return i; return 0; }

    // 見えている枠 (Windows 10 以降の見えない縁を除く)
    static RECT Frame(IntPtr h) { RECT r; if (!physFrame) { GetWindowRect(h, out r); return r; } if (DwmGetWindowAttribute(h, 9 /* DWMWA_EXTENDED_FRAME_BOUNDS */, out r, Marshal.SizeOf(typeof(RECT))) != 0) GetWindowRect(h, out r); return r; }

    static void MoveFrame(IntPtr h, int x, int y, int w, int hh) {
        RECT win, fr; GetWindowRect(h, out win); fr = Frame(h);
        int dl = fr.L - win.L, dt = fr.T - win.T, dr = win.R - fr.R, db = win.B - fr.B;
        if (!SetWindowPos(h, IntPtr.Zero, x - dl, y - dt, w + dl + dr, hh + dt + db, 0x0014 /* NOZORDER | NOACTIVATE */))
            throw new Exception("ウィンドウを動かせませんでした (管理者として実行中のアプリは動かせません)");
    }

    // op: left/right/top/bottom/tl/tr/bl/br/max/min/restore/center/nextmon/prevmon/custom
    // mon: 0 = 今のモニター、1〜 = 左から何番目のモニター。x,y,w,h は custom の割合 (0〜1)
    public static void Do(IntPtr h, string op, int mon, double x, double y, double w, double hh) {
        if (h == IntPtr.Zero || !IsWindow(h)) throw new Exception("動かすウィンドウがありません");
        // 座標の数え方を対象のウィンドウに合わせる (高 DPI 非対応の古いアプリは Windows が拡大した座標で扱う)
        IntPtr old = IntPtr.Zero;
        physFrame = true;
        try {
            IntPtr ctx = GetWindowDpiAwarenessContext(h);
            physFrame = GetAwarenessFromDpiAwarenessContext(ctx) == 2;
            old = SetThreadDpiAwarenessContext(physFrame ? new IntPtr(-4) /* PER_MONITOR_AWARE_V2 */ : ctx);
        } catch (EntryPointNotFoundException) { physFrame = false; }
        try {
            var ms = Monitors();
            int cur = IndexOf(ms, Work(MonitorFromWindow(h, 2 /* NEAREST */)));
            int ti = (mon >= 1 && mon <= ms.Count) ? mon - 1 : cur;
            if (mon > ms.Count) throw new Exception("モニター " + mon + " がありません (今は " + ms.Count + " 台)");
            RECT a = ms[ti];
            int aw = a.R - a.L, ah = a.B - a.T;
            switch (op) {
                case "min": ShowWindow(h, 6); return;
                case "restore": ShowWindow(h, 9); return;
                case "max":
                    if (IsZoomed(h) && ti == cur) { ShowWindow(h, 9); return; }   // 最大化中ならもう一度で元のサイズ
                    if (IsZoomed(h) || IsIconic(h)) ShowWindow(h, 9);
                    if (ti != cur) { RECT f0 = Frame(h); MoveFrame(h, a.L + 20, a.T + 20, Math.Min(f0.R - f0.L, aw - 40), Math.Min(f0.B - f0.T, ah - 40)); }
                    ShowWindow(h, 3); return;
                case "nextmon":
                case "prevmon": {
                    if (ms.Count < 2) throw new Exception("モニターが 1 台だけです");
                    int ni = ((cur + (op == "nextmon" ? 1 : -1)) % ms.Count + ms.Count) % ms.Count;
                    bool zoomed = IsZoomed(h);
                    if (zoomed || IsIconic(h)) ShowWindow(h, 9);
                    RECT f = Frame(h), s = ms[cur], d = ms[ni];
                    double sw = s.R - s.L, sh = s.B - s.T, dw = d.R - d.L, dh = d.B - d.T;
                    int nw = (int)Math.Min(dw, (f.R - f.L) * dw / sw), nh = (int)Math.Min(dh, (f.B - f.T) * dh / sh);
                    int nx = d.L + (int)((f.L - s.L) * dw / sw), ny = d.T + (int)((f.T - s.T) * dh / sh);
                    nx = Math.Max(d.L, Math.Min(nx, d.R - nw)); ny = Math.Max(d.T, Math.Min(ny, d.B - nh));
                    MoveFrame(h, nx, ny, nw, nh);
                    if (zoomed) ShowWindow(h, 3);
                    return;
                }
            }
            if (IsZoomed(h) || IsIconic(h)) ShowWindow(h, 9);
            double fx, fy, fw, fh;
            switch (op) {
                case "left": fx = 0; fy = 0; fw = .5; fh = 1; break;
                case "right": fx = .5; fy = 0; fw = .5; fh = 1; break;
                case "top": fx = 0; fy = 0; fw = 1; fh = .5; break;
                case "bottom": fx = 0; fy = .5; fw = 1; fh = .5; break;
                case "tl": fx = 0; fy = 0; fw = .5; fh = .5; break;
                case "tr": fx = .5; fy = 0; fw = .5; fh = .5; break;
                case "bl": fx = 0; fy = .5; fw = .5; fh = .5; break;
                case "br": fx = .5; fy = .5; fw = .5; fh = .5; break;
                case "center": {
                    RECT f = Frame(h);
                    int cw = Math.Min(f.R - f.L, aw), ch = Math.Min(f.B - f.T, ah);
                    MoveFrame(h, a.L + (aw - cw) / 2, a.T + (ah - ch) / 2, cw, ch);
                    return;
                }
                case "custom": fx = x; fy = y; fw = w; fh = hh; break;
                default: throw new Exception("未対応の配置: " + op);
            }
            fx = Math.Max(0, Math.Min(1, fx)); fy = Math.Max(0, Math.Min(1, fy));
            fw = Math.Max(0.05, Math.Min(1 - fx, fw)); fh = Math.Max(0.05, Math.Min(1 - fy, fh));
            int px = a.L + (int)Math.Round(fx * aw), py = a.T + (int)Math.Round(fy * ah);
            MoveFrame(h, px, py, a.L + (int)Math.Round((fx + fw) * aw) - px, a.T + (int)Math.Round((fy + fh) * ah) - py);
        } finally {
            if (old != IntPtr.Zero) try { SetThreadDpiAwarenessContext(old); } catch { }
        }
    }
}

// Windows のシェルからアプリ/ファイルのアイコンを PNG で取り出す
public static class DeckIcon {
    [ComImport, Guid("bcc18b79-ba16-442f-80c4-8a59c30c463b"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IShellItemImageFactory { [PreserveSig] int GetImage(SIZE size, int flags, out IntPtr phbm); }
    [StructLayout(LayoutKind.Sequential)] struct SIZE { public int cx; public int cy; }
    [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
    static extern void SHCreateItemFromParsingName(string path, IntPtr pbc, [MarshalAs(UnmanagedType.LPStruct)] Guid riid,
        [MarshalAs(UnmanagedType.Interface)] out IShellItemImageFactory ppv);
    [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr h);

    public static byte[] Png(string parsingName, int size) {
        IShellItemImageFactory f;
        SHCreateItemFromParsingName(parsingName, IntPtr.Zero, typeof(IShellItemImageFactory).GUID, out f);
        SIZE s; s.cx = size; s.cy = size;
        IntPtr h;
        int hr = f.GetImage(s, 0x4 /* SIIGBF_ICONONLY */, out h);
        if (hr != 0) Marshal.ThrowExceptionForHR(hr);
        try {
            using (var src = System.Drawing.Image.FromHbitmap(h)) {
                var rect = new System.Drawing.Rectangle(0, 0, src.Width, src.Height);
                var d = src.LockBits(rect, System.Drawing.Imaging.ImageLockMode.ReadOnly, src.PixelFormat);
                try {
                    using (var wrap = new System.Drawing.Bitmap(d.Width, d.Height, d.Stride, System.Drawing.Imaging.PixelFormat.Format32bppPArgb, d.Scan0))
                    using (var outBmp = new System.Drawing.Bitmap(d.Width, d.Height, System.Drawing.Imaging.PixelFormat.Format32bppArgb)) {
                        using (var g = System.Drawing.Graphics.FromImage(outBmp)) g.DrawImage(wrap, 0, 0, d.Width, d.Height);
                        using (var ms = new System.IO.MemoryStream()) {
                            outBmp.Save(ms, System.Drawing.Imaging.ImageFormat.Png);
                            return ms.ToArray();
                        }
                    }
                } finally { src.UnlockBits(d); }
            }
        } finally { DeleteObject(h); }
    }
}

// ---- モニターページ: PC の画面 (1 枚) を JPEG にして端末へ送り続け、端末のタッチでその画面を操作する ----
//   端末 → "HELLO 幅 高さ 画面" (画面: auto / \\.\DISPLAYn / 番号)、その後 "T d|m|u x y" "TR x y" "TW 量" (x, y は 0〜65535)
//   PC → [4 バイトの長さ (ビッグエンディアン)][JPEG] を変わった時だけ (最大 15 コマ/秒)
public static class DeckScreen {
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr ctx);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [StructLayout(LayoutKind.Sequential)] struct RECT { public int l, t, r, b; }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] struct MONITORINFOEX { public int cbSize; public RECT rcMonitor, rcWork; public uint dwFlags; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string szDevice; }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] struct DISPLAY_DEVICE { public int cb; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string DeviceName; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceString; public int StateFlags; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceID; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceKey; }
    delegate bool MonEnum(IntPtr h, IntPtr dc, ref RECT r, IntPtr p);
    [DllImport("user32.dll")] static extern bool EnumDisplayMonitors(IntPtr dc, IntPtr clip, MonEnum f, IntPtr p);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool GetMonitorInfo(IntPtr h, ref MONITORINFOEX mi);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool EnumDisplayDevices(string dev, uint i, ref DISPLAY_DEVICE dd, uint flags);
    [StructLayout(LayoutKind.Sequential)] struct CURSORINFO { public int cbSize, flags; public IntPtr h; public int x, y; }
    [DllImport("user32.dll")] static extern bool GetCursorInfo(ref CURSORINFO c);
    [StructLayout(LayoutKind.Sequential)] struct ICONINFO { public bool fIcon; public int xHot, yHot; public IntPtr mask, color; }
    [DllImport("user32.dll")] static extern bool GetIconInfo(IntPtr h, out ICONINFO i);
    [DllImport("user32.dll")] static extern bool DrawIconEx(IntPtr dc, int x, int y, IntPtr icon, int w, int h, int step, IntPtr brush, int flags);
    [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr h);

    public class Mon { public string Name, Adapter; public System.Drawing.Rectangle B; public bool Primary; }
    // 物理ピクセルで全モニターを列挙 (呼ぶスレッドを拡大率対応にしてから)
    public static List<Mon> Monitors() {
        var list = new List<Mon>();
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (IntPtr h, IntPtr dc, ref RECT r, IntPtr p) => {
            var mi = new MONITORINFOEX(); mi.cbSize = Marshal.SizeOf(typeof(MONITORINFOEX));
            if (GetMonitorInfo(h, ref mi)) {
                var dd = new DISPLAY_DEVICE(); dd.cb = Marshal.SizeOf(typeof(DISPLAY_DEVICE));
                string ad = "";
                for (uint i = 0; EnumDisplayDevices(null, i, ref dd, 0); i++) { if (dd.DeviceName == mi.szDevice) { ad = dd.DeviceString; break; } dd.cb = Marshal.SizeOf(typeof(DISPLAY_DEVICE)); }
                list.Add(new Mon { Name = mi.szDevice, Adapter = ad, Primary = (mi.dwFlags & 1) != 0,
                    B = new System.Drawing.Rectangle(mi.rcMonitor.l, mi.rcMonitor.t, mi.rcMonitor.r - mi.rcMonitor.l, mi.rcMonitor.b - mi.rcMonitor.t) });
            }
            return true;
        }, IntPtr.Zero);
        return list;
    }
    public static string ListText() {
        IntPtr old = SetThreadDpiAwarenessContext((IntPtr)(-4));
        try { var sb = new System.Text.StringBuilder(); int k = 1; foreach (var m in Monitors()) sb.AppendLine(k++ + ": " + m.Name + " " + m.B + (m.Primary ? " (メイン)" : "") + " [" + m.Adapter + "]"); return sb.ToString(); }
        finally { if (old != IntPtr.Zero) SetThreadDpiAwarenessContext(old); }
    }
    // auto: 仮想ディスプレイ (アダプター名に Virtual / IddSample / Parsec など) → なければメイン以外で一番小さいもの → メイン
    static Mon Pick(string spec) {
        var all = Monitors();
        if (all.Count == 0) return null;
        int n;
        if (int.TryParse(spec, out n) && n >= 1 && n <= all.Count) return all[n - 1];
        foreach (var m in all) if (string.Equals(m.Name, spec, StringComparison.OrdinalIgnoreCase)) return m;
        foreach (var m in all) { string a = m.Adapter.ToLowerInvariant(); if (a.Contains("virtual") || a.Contains("idd") || a.Contains("parsec") || a.Contains("spacedesk")) return m; }
        Mon best = null;
        foreach (var m in all) if (!m.Primary && (best == null || m.B.Width * m.B.Height < best.B.Width * best.B.Height)) best = m;
        return best ?? all[0];
    }

    static Thread th;
    public static string LastInfo = "";
    public static void Start(int port) {
        if (th != null) return;
        th = new Thread(() => {
            SetThreadDpiAwarenessContext((IntPtr)(-4));
            var lis = new System.Net.Sockets.TcpListener(System.Net.IPAddress.Loopback, port);
            lis.Start();
            while (true) {
                System.Net.Sockets.TcpClient c = null;
                try { c = lis.AcceptTcpClient(); Serve(c); }
                catch (Exception e) { LastInfo = "切断: " + e.Message; }
                finally { if (c != null) c.Close(); if (leftDown) { DeckInput.MouseButton("l", "up"); leftDown = false; } }
            }
        });
        th.IsBackground = true;
        th.Start();
    }

    static volatile bool leftDown;
    static System.Drawing.Rectangle cur;   // 映している画面 (物理ピクセル)

    static void Serve(System.Net.Sockets.TcpClient c) {
        c.NoDelay = true;
        var st = c.GetStream();
        st.ReadTimeout = 15000;
        var rd = new System.IO.StreamReader(st, new System.Text.UTF8Encoding(false));
        string hello = rd.ReadLine();
        if (hello == null || !hello.StartsWith("HELLO ")) return;
        var hp = hello.Split(' ');
        int maxW = 1024, maxH = 600; string spec = "auto";
        if (hp.Length > 2) { int.TryParse(hp[1], out maxW); int.TryParse(hp[2], out maxH); }
        if (hp.Length > 3) spec = hp[3];
        maxW = Math.Max(160, Math.Min(4096, maxW)); maxH = Math.Max(120, Math.Min(4096, maxH));
        var mon = Pick(spec);
        if (mon == null) return;
        cur = mon.B;
        LastInfo = "表示中: " + mon.Name + " " + mon.B + " → 端末 " + maxW + "x" + maxH;
        bool alive = true;
        // 端末からのタッチ (別スレッド)
        var inTh = new Thread(() => {
            try {
                SetThreadDpiAwarenessContext((IntPtr)(-4));
                st.ReadTimeout = System.Threading.Timeout.Infinite;
                string line;
                while (alive && (line = rd.ReadLine()) != null) Touch(line);
            } catch { }
            alive = false;
        });
        inTh.IsBackground = true;
        inTh.Start();

        var enc = GetJpeg();
        var ep = new System.Drawing.Imaging.EncoderParameters(1);
        ep.Param[0] = new System.Drawing.Imaging.EncoderParameter(System.Drawing.Imaging.Encoder.Quality, 70L);
        System.Drawing.Bitmap shot = null, small = null;
        int[] px = null;
        long lastHash = 0; DateTime lastSend = DateTime.MinValue;
        var hdr = new byte[4];
        try {
            while (alive) {
                var t0 = DateTime.UtcNow;
                var B = cur;
                double sc = Math.Min(1.0, Math.Min((double)maxW / B.Width, (double)maxH / B.Height));
                int ow = Math.Max(1, (int)(B.Width * sc)), oh = Math.Max(1, (int)(B.Height * sc));
                if (shot == null || shot.Width != B.Width || shot.Height != B.Height) { if (shot != null) shot.Dispose(); shot = new System.Drawing.Bitmap(B.Width, B.Height, System.Drawing.Imaging.PixelFormat.Format32bppRgb); }
                using (var g = System.Drawing.Graphics.FromImage(shot)) {
                    try { g.CopyFromScreen(B.X, B.Y, 0, 0, B.Size, System.Drawing.CopyPixelOperation.SourceCopy); } catch { }   // ロック画面・UAC の間は失敗する
                    DrawCursor(g, B);
                }
                System.Drawing.Bitmap outBmp = shot;
                if (sc < 1.0) {
                    if (small == null || small.Width != ow || small.Height != oh) { if (small != null) small.Dispose(); small = new System.Drawing.Bitmap(ow, oh, System.Drawing.Imaging.PixelFormat.Format32bppRgb); }
                    using (var g = System.Drawing.Graphics.FromImage(small)) {
                        g.InterpolationMode = System.Drawing.Drawing2D.InterpolationMode.HighQualityBilinear;
                        g.DrawImage(shot, 0, 0, ow, oh);
                    }
                    outBmp = small;
                }
                // 前と同じ画面なら送らない (2 秒に 1 回は送る)
                var bd = outBmp.LockBits(new System.Drawing.Rectangle(0, 0, outBmp.Width, outBmp.Height), System.Drawing.Imaging.ImageLockMode.ReadOnly, System.Drawing.Imaging.PixelFormat.Format32bppRgb);
                int cnt = bd.Stride / 4 * bd.Height;
                if (px == null || px.Length != cnt) px = new int[cnt];
                Marshal.Copy(bd.Scan0, px, 0, cnt);
                outBmp.UnlockBits(bd);
                long hsh = 1469598103934665603L;
                for (int i = 0; i < cnt; i += 3) hsh = (hsh ^ px[i]) * 1099511628211L;
                if (hsh != lastHash || (DateTime.UtcNow - lastSend).TotalSeconds > 2) {
                    using (var ms = new System.IO.MemoryStream()) {
                        outBmp.Save(ms, enc, ep);
                        int len = (int)ms.Length;
                        hdr[0] = (byte)(len >> 24); hdr[1] = (byte)(len >> 16); hdr[2] = (byte)(len >> 8); hdr[3] = (byte)len;
                        st.Write(hdr, 0, 4);
                        st.Write(ms.GetBuffer(), 0, len);
                    }
                    lastHash = hsh; lastSend = DateTime.UtcNow;
                }
                int wait = 66 - (int)(DateTime.UtcNow - t0).TotalMilliseconds;
                Thread.Sleep(Math.Max(5, wait));
            }
        } finally {
            alive = false;
            if (shot != null) shot.Dispose();
            if (small != null) small.Dispose();
        }
    }

    static System.Drawing.Imaging.ImageCodecInfo GetJpeg() {
        foreach (var e in System.Drawing.Imaging.ImageCodecInfo.GetImageEncoders()) if (e.MimeType == "image/jpeg") return e;
        return null;
    }

    static void DrawCursor(System.Drawing.Graphics g, System.Drawing.Rectangle B) {
        var ci = new CURSORINFO(); ci.cbSize = Marshal.SizeOf(typeof(CURSORINFO));
        if (!GetCursorInfo(ref ci) || (ci.flags & 1) == 0 || ci.h == IntPtr.Zero) return;
        if (!B.Contains(ci.x, ci.y)) return;
        ICONINFO ii;
        int hx = 0, hy = 0;
        if (GetIconInfo(ci.h, out ii)) { hx = ii.xHot; hy = ii.yHot; if (ii.mask != IntPtr.Zero) DeleteObject(ii.mask); if (ii.color != IntPtr.Zero) DeleteObject(ii.color); }
        IntPtr dc = g.GetHdc();
        try { DrawIconEx(dc, ci.x - B.X - hx, ci.y - B.Y - hy, ci.h, 0, 0, 0, IntPtr.Zero, 3 /* DI_NORMAL */); }
        finally { g.ReleaseHdc(dc); }
    }

    static void MoveTo(string sx, string sy) {
        int x, y;
        if (!int.TryParse(sx, out x) || !int.TryParse(sy, out y)) return;
        var B = cur;
        x = Math.Max(0, Math.Min(65535, x)); y = Math.Max(0, Math.Min(65535, y));
        SetCursorPos(B.X + (int)((long)x * (B.Width - 1) / 65535), B.Y + (int)((long)y * (B.Height - 1) / 65535));
        DeckInput.MouseMove(0, 0);   // アプリに動きを知らせる
    }

    static void Touch(string line) {
        var p = line.Split(' ');
        try {
            if (p[0] == "T" && p.Length >= 4) {
                MoveTo(p[2], p[3]);
                if (p[1] == "d") { DeckInput.MouseButton("l", "down"); leftDown = true; }
                else if (p[1] == "u" && leftDown) { DeckInput.MouseButton("l", "up"); leftDown = false; }
            } else if (p[0] == "TR" && p.Length >= 3) {
                MoveTo(p[1], p[2]);
                DeckInput.MouseButton("r", "click");
            } else if (p[0] == "TW" && p.Length >= 2) {
                int v; if (int.TryParse(p[1], out v)) DeckInput.Wheel(v, 0);
            }
        } catch { }
    }
}
'@ -ReferencedAssemblies System.Drawing, System.Web.Extensions, System.Windows.Forms
}

$script:StartApps = $null
$script:IconCache = @{}

function Resolve-App([string]$name) {
    if (-not $script:StartApps) { $script:StartApps = @(Get-StartApps) }
    $hit = $script:StartApps | Where-Object { $_.Name -eq $name } | Select-Object -First 1
    if (-not $hit) { $hit = $script:StartApps | Where-Object { $_.Name -like "*$name*" } | Select-Object -First 1 }
    if ($hit) { return $hit.AppID }
    return $null
}

# ボタンのアイコン元: appIcon > action.app の name > action.run の path (絵文字 icon が無い時)
function Get-ButtonIconName($btn) {
    $act = $btn.action
    if ($btn.appIcon) { return [string]$btn.appIcon }
    if ($act -and $act.type -eq 'app') { return [string]$act.name }
    if ($act -and $act.type -in 'run', 'open' -and -not $btn.icon) { return [Environment]::ExpandEnvironmentVariables([string]$act.path) }
    return $null
}

# アプリ名 / exe 名 / ファイルパス → シェルの解析名
function Resolve-IconSource([string]$n) {
    if (-not $n) { return $null }
    if ($n -match '[\\/]' -and (Test-Path -LiteralPath $n)) { return (Resolve-Path -LiteralPath $n).Path }
    if ($n -match '\.(exe|com|msc|cpl)$') {
        $cmd = Get-Command $n -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($cmd) { return $cmd.Source }
    }
    $id = Resolve-App $n
    if ($id) { return "shell:AppsFolder\$id" }
    return $null
}

# OBS の WebSocket サーバー設定 (OBS 自身の設定ファイル) を読んで接続を始める。パスワードは画面に出さない
function Start-DeckObs {
    $f = Join-Path $env:APPDATA 'obs-studio\plugin_config\obs-websocket\config.json'
    $port = 4455; $pw = ''
    if (Test-Path $f) {
        try {
            $j = [IO.File]::ReadAllText($f) | ConvertFrom-Json
            if ($j.server_port) { $port = [int]$j.server_port }
            if ($j.auth_required) { $pw = [string]$j.server_password }
        } catch { }
    }
    [DeckObs]::Start("ws://127.0.0.1:$port", $pw)
}

# ---------------- 自分の画像 (deck\icons) ----------------
# ボタンの "image": "icons/xxx.png" → 実際のファイル。icons フォルダの外は指さない
function Resolve-DeckImage([string]$rel) {
    if ($rel -notmatch '^icons/[^/\\:*?"<>|]+\.png$') { return $null }
    $dir = if ($Here) { $Here } else { $Dir }
    $f = Join-Path $dir ($rel -replace '/', '\')
    if (Test-Path -LiteralPath $f) { return $f }
    return $null
}

# 画像を最大 256px の PNG にして保存し、"icons/名前-ハッシュ.png" を返す
function Save-DeckImage([byte[]]$bytes, [string]$name) {
    Add-Type -AssemblyName System.Drawing
    $dir = if ($Here) { $Here } else { $Dir }
    $src = [Drawing.Image]::FromStream((New-Object IO.MemoryStream (, $bytes)))
    try {
        $scale = [Math]::Min(1.0, 256.0 / [Math]::Max($src.Width, $src.Height))
        $w = [Math]::Max(1, [int][Math]::Round($src.Width * $scale)); $h = [Math]::Max(1, [int][Math]::Round($src.Height * $scale))
        $bmp = New-Object Drawing.Bitmap $w, $h, ([Drawing.Imaging.PixelFormat]::Format32bppArgb)
        $g = [Drawing.Graphics]::FromImage($bmp)
        $g.InterpolationMode = 'HighQualityBicubic'; $g.SmoothingMode = 'HighQuality'; $g.PixelOffsetMode = 'HighQuality'
        $g.DrawImage($src, 0, 0, $w, $h)
        $g.Dispose()
        $out = New-Object IO.MemoryStream
        $bmp.Save($out, [Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
        $png = $out.ToArray()
    } finally { $src.Dispose() }
    $sha = [Security.Cryptography.SHA256]::Create()
    $hash = ([BitConverter]::ToString($sha.ComputeHash($png)) -replace '-', '').Substring(0, 8).ToLower()
    $base = [IO.Path]::GetFileNameWithoutExtension($name)
    $base = ($base -replace '[\\/:*?"<>|\s]+', '_').Trim('_.')
    if (-not $base) { $base = 'image' }
    if ($base.Length -gt 30) { $base = $base.Substring(0, 30) }
    $file = "$base-$hash.png"
    $icons = Join-Path $dir 'icons'
    New-Item -ItemType Directory -Force $icons | Out-Null
    $dest = Join-Path $icons $file
    if (-not (Test-Path -LiteralPath $dest)) { [IO.File]::WriteAllBytes($dest, $png) }
    return "icons/$file"
}

# ---------------- 効果音 (deck\sounds と Windows 標準の音) ----------------
# "sounds/xxx.mp3" = 自分で追加した音、"win:tada.wav" = C:\Windows\Media の音
function Resolve-DeckSound([string]$ref) {
    if ($ref -match '^win:([^\\/:*?"<>|]+\.wav)$') {
        $f = Join-Path $env:SystemRoot "Media\$($Matches[1])"
    } elseif ($ref -match '^sounds/[^/\\:*?"<>|]+\.(mp3|wav|wma|m4a)$') {
        $dir = if ($Here) { $Here } else { $Dir }
        $f = Join-Path $dir ($ref -replace '/', '\')
    } else { return $null }
    if (Test-Path -LiteralPath $f) { return $f }
    return $null
}

function Get-DeckSounds {
    $dir = if ($Here) { $Here } else { $Dir }
    $mine = @(Get-ChildItem (Join-Path $dir 'sounds') -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -match '^\.(mp3|wav|wma|m4a)$' } | Sort-Object Name | ForEach-Object { "sounds/$($_.Name)" })
    $win = @(Get-ChildItem (Join-Path $env:SystemRoot 'Media') -Filter *.wav -File -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object { "win:$($_.Name)" })
    return @{ mine = $mine; windows = $win }
}

function Save-DeckSound([byte[]]$bytes, [string]$name) {
    $ext = [IO.Path]::GetExtension($name).ToLower()
    if ($ext -notin '.mp3', '.wav', '.wma', '.m4a') { throw 'MP3 / WAV / WMA / M4A のみ' }
    $dir = if ($Here) { $Here } else { $Dir }
    $sha = [Security.Cryptography.SHA256]::Create()
    $hash = ([BitConverter]::ToString($sha.ComputeHash($bytes)) -replace '-', '').Substring(0, 8).ToLower()
    $base = ([IO.Path]::GetFileNameWithoutExtension($name) -replace '[\\/:*?"<>|\s]+', '_').Trim('_.')
    if (-not $base) { $base = 'sound' }
    if ($base.Length -gt 30) { $base = $base.Substring(0, 30) }
    $folder = Join-Path $dir 'sounds'
    New-Item -ItemType Directory -Force $folder | Out-Null
    $file = "$base-$hash$ext"
    $dest = Join-Path $folder $file
    if (-not (Test-Path -LiteralPath $dest)) { [IO.File]::WriteAllBytes($dest, $bytes) }
    return "sounds/$file"
}

function Invoke-DeckSound([string]$ref, $volume) {
    $f = Resolve-DeckSound $ref
    if (-not $f) { throw "音が見つかりません: $ref" }
    $v = if ($null -eq $volume -or "$volume" -eq '') { 100 } else { [int]$volume }
    [DeckSound]::Play($f, $v)
}

# ---------------- 設定の書き出し・読み込み (zip) ----------------
# 中身: deck.json、profiles\*.json、icons\*.png、sounds\*、shortcuts\* と manifest.json
$script:BundleEntryRule = '^(deck\.json|hotkeys\.json|profiles/[^/]+\.json|icons/[^/]+\.png|sounds/[^/]+\.(mp3|wav|wma|m4a)|shortcuts/[^/]+\.(lnk|url))$'

function Export-DeckBundle([string]$dir) {
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $ms = New-Object IO.MemoryStream
    $zip = New-Object IO.Compression.ZipArchive($ms, [IO.Compression.ZipArchiveMode]::Create, $true)
    try {
        $files = @(Get-Item -LiteralPath (Join-Path $dir 'deck.json'))
        $files += @(Get-Item -LiteralPath (Join-Path $dir 'hotkeys.json') -ErrorAction SilentlyContinue)
        foreach ($sub in 'profiles', 'icons', 'sounds', 'shortcuts') {
            $files += @(Get-ChildItem -LiteralPath (Join-Path $dir $sub) -File -ErrorAction SilentlyContinue)
        }
        $n = 0
        foreach ($f in $files) {
            $rel = $f.FullName.Substring($dir.TrimEnd('\').Length + 1).Replace('\', '/')
            if ($rel -notmatch $script:BundleEntryRule) { continue }
            [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $f.FullName, $rel)
            $n++
        }
        $man = $zip.CreateEntry('manifest.json')
        $w = New-Object IO.StreamWriter($man.Open(), (New-Object Text.UTF8Encoding $false))
        $w.Write((ConvertTo-Json -InputObject ([ordered]@{ app = 'ha006-deck'; version = 1; exportedAt = (Get-Date).ToString('s'); deckDir = $dir; files = $n }) -Compress))
        $w.Dispose()
    } finally { $zip.Dispose() }
    return $ms.ToArray()
}

# 安全確認をしてから取り込む。読み込む前に今の状態を backups に保存。結果の件数を返す
function Import-DeckBundle([byte[]]$bytes, [string]$dir) {
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $zip = New-Object IO.Compression.ZipArchive((New-Object IO.MemoryStream (, $bytes)), [IO.Compression.ZipArchiveMode]::Read)
    try {
        $manEntry = $zip.GetEntry('manifest.json')
        if (-not $manEntry) { throw 'このデッキの書き出しファイルではありません (manifest.json がありません)' }
        $man = (New-Object IO.StreamReader($manEntry.Open(), [Text.Encoding]::UTF8)).ReadToEnd() | ConvertFrom-Json
        if ($man.app -ne 'ha006-deck') { throw 'このデッキの書き出しファイルではありません' }
        # まず全部を確認 (1 つでもおかしければ何も書かない)
        $plan = New-Object System.Collections.ArrayList
        $total = 0
        foreach ($e in $zip.Entries) {
            if ($e.FullName -eq 'manifest.json' -or $e.FullName.EndsWith('/')) { continue }
            $name = $e.FullName.Replace('\', '/')
            if ($name -notmatch $script:BundleEntryRule -or $name -match '\.\.') { throw "受け付けないファイルが入っています: $name" }
            if ($name -like 'profiles/*' -and -not (Test-DeckProfileName ([IO.Path]::GetFileNameWithoutExtension($name)))) { throw "プロファイル名に使えない文字があります: $name" }
            $total += $e.Length
            if ($total -gt 200MB) { throw '中身が大きすぎます (200MB まで)' }
            $ms = New-Object IO.MemoryStream; $s = $e.Open(); $s.CopyTo($ms); $s.Dispose()
            $data = $ms.ToArray()
            if ($name -like '*.json') {
                $text = [Text.Encoding]::UTF8.GetString($data).TrimStart([char]0xFEFF)
                # 書き出した PC とフォルダの場所が違う時は、ショートカット等のパスを今のフォルダに直す
                if ($man.deckDir -and $man.deckDir -ne $dir) {
                    $text = $text.Replace(([string]$man.deckDir).Replace('\', '\\'), $dir.Replace('\', '\\'))
                }
                try { $null = $text | ConvertFrom-Json } catch { throw "設定ファイルが壊れています: $name" }
                $data = (New-Object Text.UTF8Encoding $false).GetBytes($text)
            }
            [void]$plan.Add(@{ Name = $name; Data = $data })
        }
        if (-not $plan.Count) { throw '取り込むファイルがありません' }
    } finally { $zip.Dispose() }

    # 今の状態を保存してから書く
    $bk = Join-Path $dir 'backups'
    New-Item -ItemType Directory -Force $bk | Out-Null
    $backup = Join-Path $bk ("before-import-{0}.zip" -f (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
    [IO.File]::WriteAllBytes($backup, (Export-DeckBundle $dir))
    $count = @{ profiles = 0; icons = 0; sounds = 0; shortcuts = 0; hotkeys = 0 }
    foreach ($p in $plan) {
        $dest = Join-Path $dir ($p.Name.Replace('/', '\'))
        New-Item -ItemType Directory -Force (Split-Path $dest) | Out-Null
        [IO.File]::WriteAllBytes($dest, $p.Data)
        $kind = if ($p.Name -eq 'deck.json' -or $p.Name -like 'profiles/*') { 'profiles' } elseif ($p.Name -eq 'hotkeys.json') { 'hotkeys' } else { $p.Name.Split('/')[0] }
        $count[$kind]++
    }
    return @{ counts = $count; backup = "backups/" + (Split-Path $backup -Leaf) }
}

# ---------------- プロファイル (配置セット) ----------------
# 「メイン」= deck.json、ほかは profiles\<名前>.json。端末に表示中の名前は active-profile.txt に保存
$script:MainProfile = 'メイン'

function Test-DeckProfileName([string]$n) {
    return [bool]($n -and $n.Length -le 40 -and $n -notmatch '[\\/:*?"<>|\r\n\t]' -and $n.Trim() -eq $n -and $n -notin '.', '..')
}

# 初めて起動した時: ボタン配置 (deck.json) が無ければ見本 (deck.sample.json) から作る
#   deck.json は自分専用の配置なので Git には入れない (.gitignore)
function Initialize-DeckConfig([string]$dir) {
    $cfg = Join-Path $dir 'deck.json'
    if (Test-Path -LiteralPath $cfg) { return }
    $sample = Join-Path $dir 'deck.sample.json'
    if (Test-Path -LiteralPath $sample) {
        Copy-Item -LiteralPath $sample -Destination $cfg
        Write-Host '[設定] 見本の配置 (deck.sample.json) から deck.json を作りました。エディタで自由に変えてください' -ForegroundColor Yellow
    } else {
        [IO.File]::WriteAllText($cfg, '{"columns":5,"rows":3,"pages":[{"name":"main","buttons":[]}]}', (New-Object Text.UTF8Encoding $false))
    }
}

function Get-DeckProfilePath([string]$dir, [string]$name) {
    if (-not $name -or $name -eq $script:MainProfile) { return Join-Path $dir 'deck.json' }
    return Join-Path (Join-Path $dir 'profiles') "$name.json"
}

function Get-DeckProfiles([string]$dir) {
    $others = @(Get-ChildItem (Join-Path $dir 'profiles') -Filter *.json -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object { $_.BaseName })
    return @($script:MainProfile) + $others
}

function Get-ActiveProfile([string]$dir) {
    $f = Join-Path $dir 'active-profile.txt'
    if (Test-Path $f) {
        $n = ([IO.File]::ReadAllText($f, [Text.Encoding]::UTF8)).Trim()
        if ((Test-DeckProfileName $n) -and (Test-Path (Get-DeckProfilePath $dir $n))) { return $n }
    }
    return $script:MainProfile
}

function Set-ActiveProfile([string]$dir, [string]$name) {
    [IO.File]::WriteAllText((Join-Path $dir 'active-profile.txt'), $name, (New-Object Text.UTF8Encoding $false))
}

# server.ps1 (端末とのやり取り) と editor.ps1 (HTTP / YouTube 拡張) で共有するデータ
function New-DeckShared {
    [hashtable]::Synchronized(@{
            YtCmds   = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'  # 端末 → YouTube の操作
            Thumbs   = [hashtable]::Synchronized(@{})   # 動画 ID → サムネイル (base64 JPEG)
            YtJson   = $null                            # 最新の再生状態 (JSON)
            YtIds    = @()
            YtVer    = 0
            YtTab    = $null
            YtSeen   = [DateTime]::MinValue
            YtPaused = $true
            ActiveProfile = $null                        # 端末に表示するプロファイル (エディタから切り替え)
            UsageClear = $false                          # エディタの「記録を消去」
            HotkeyStatus = '[]'                          # ホットキーの登録結果 (JSON。エディタに表示)
            MediaJson  = $null                           # 再生中の曲 (media.ps1 が更新)
            MediaArtId = ''
            MediaArt   = $null                           # ジャケット (base64 JPEG)
            Clips      = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))   # コピーした文字 (新しい順、最大 20。メモリだけ)
            ClipIgnore = $null                           # 履歴から貼り付けた時の文字 (履歴の順番を変えない)
            DeviceOn   = $false                          # 端末アプリがつながっているか
            Approvals  = [hashtable]::Synchronized(@{})  # AI の承認待ち: id → 'wait' / 'allow' / 'deny'
            AskOut     = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'   # 端末へ送る承認の表示・取り消し
        })
}

function Get-IconPng([string]$name) {
    if (-not $script:IconCache.ContainsKey($name)) {
        $png = $null
        $src = Resolve-IconSource $name
        if ($src) {
            try { $png = [DeckIcon]::Png($src, 128) }
            catch { Write-Warning "アイコン取得に失敗: $name ($($_.Exception.Message))" }
        } else { Write-Warning "アイコンが見つかりません: $name" }
        $script:IconCache[$name] = $png
    }
    $script:IconCache[$name]
}


# ---------------- ボタンの動作を実行 (server.ps1 と、複数手順を裏で動かすスレッドで共用) ----------------
# 送り先アプリ名 → プロセス名 (exe 名) の推定
function Get-TargetProcessName([string]$t) {
    $id = Resolve-App $t
    if ($id -and $id -match '([^\\.]+)\.exe(\.\d+)?$') { return $Matches[1] }
    if ($t -match '([^\\.]+)\.exe$') { return $Matches[1] }
    return $t
}

# ---- 起動中アプリ (起動中の印 / 起動中ならタップで前面へ) ----
$script:ProcCache = @{}    # 動作のキー → @{ Name = プロセス名; Packaged = ストアアプリか } / $false (分からない)
$script:AppTargets = $null # スタートメニューの AppID → 実体のパス (shell:AppsFolder から)
$script:ProcAlias = @{ LineLauncher = 'LINE' }   # 起動用の exe と本体の exe が違うもの
$script:NoTrackProcs ='explorer', 'rundll32', 'cmd', 'powershell', 'pwsh', 'wscript', 'cscript', 'conhost', 'mmc', 'control'

function Get-AppTargetPath([string]$id) {
    if ($null -eq $script:AppTargets) {
        $script:AppTargets = @{}
        try {
            foreach ($it in (New-Object -ComObject Shell.Application).NameSpace('shell:AppsFolder').Items()) {
                $t = [string]$it.ExtendedProperty('System.Link.TargetParsingPath')
                if ($t) { $script:AppTargets[[string]$it.Path] = $t }
            }
        } catch { }
    }
    return $script:AppTargets[$id]
}

# ボタンの動作 (app / run) → 起動中か調べるプロセス。分からない・対象外なら $null
#   btn.process を書けばそれを優先 (exe 名、.exe は省略可)
function Get-ActionProcess($btn) {
    $a = $btn.action
    if (-not $a -or $a.type -notin 'app', 'run') { return $null }
    if ($a.type -eq 'run' -and $a.args) { return $null }   # 引数付き (ファイルを開く等) は対象外
    if ($btn.process) { return @{ Name = ([string]$btn.process -replace '\.exe$', ''); Packaged = $false } }
    $key = "$($a.type)|$($a.name)$($a.path)"
    if ($script:ProcCache.ContainsKey($key)) { $r = $script:ProcCache[$key]; if ($r) { return $r } else { return $null } }
    $exe = $null; $pk = $false
    try {
        if ($a.type -eq 'run') {
            $p = [string]$a.path
            if ($p -match '\.lnk$' -and (Test-Path -LiteralPath $p)) { $p = (New-Object -ComObject WScript.Shell).CreateShortcut($p).TargetPath }
            if ($p -match '\.exe$') { $exe = $p }
        } else {
            $id = Resolve-App ([string]$a.name)
            if ($id -match '\.exe$') { $exe = $id }
            elseif ($id) {
                $t = Get-AppTargetPath $id
                if ($t -match '\.exe$') { $exe = $t }
                elseif ($id -match '^([^!]+)!(.+)$') {
                    # ストアアプリ: パッケージの説明書 (AppxManifest.xml) から exe 名
                    $fam = $Matches[1]; $app = $Matches[2]
                    $pkg = Get-AppxPackage -Name ($fam -replace '_[^_]+$', '') | Where-Object { $_.PackageFamilyName -eq $fam } | Select-Object -First 1
                    if ($pkg) {
                        $m = [xml](Get-Content -LiteralPath (Join-Path $pkg.InstallLocation 'AppxManifest.xml') -Raw -Encoding UTF8)
                        $exe = [string](@($m.Package.Applications.Application) | Where-Object { $_.Id -eq $app } | Select-Object -First 1).Executable
                        $pk = $true
                    }
                }
            }
        }
    } catch { }
    $r = $false
    if ($exe -and $exe -notmatch '\$') {
        $n = [IO.Path]::GetFileNameWithoutExtension($exe)
        if ($script:ProcAlias[$n]) { $n = $script:ProcAlias[$n] }
        if ($n -and $n -notin $script:NoTrackProcs) { $r = @{ Name = $n; Packaged = $pk } }
    }
    $script:ProcCache[$key] = $r
    if ($r) { return $r } else { return $null }
}

# そのファイル / フォルダを開いているウィンドウ。無ければ Zero
#   フォルダ: エクスプローラーの開いている場所で正確に探す / ファイル: ウィンドウのタイトルで探す
function Find-OpenWindow([string]$full) {
    if (Test-Path -LiteralPath $full -PathType Container) {
        $want = $full.TrimEnd('\')
        try {
            foreach ($w in @((New-Object -ComObject Shell.Application).Windows())) {
                $wp = $null
                try { $wp = [string]$w.Document.Folder.Self.Path } catch { }
                if ($wp -and $wp.TrimEnd('\') -ieq $want) { return [IntPtr][long]$w.HWND }
            }
        } catch { }
        return [IntPtr]::Zero
    }
    return [DeckWin]::FindByTitle([IO.Path]::GetFileName($full), [IO.Path]::GetFileNameWithoutExtension($full))
}

# オーディオデバイスの一覧 ([id, 名前] の並び) から、ボタンに保存した id (なければ名前) で探す
function Find-AudioDev($all, $want) {
    foreach ($d in $all) { if ($want.id -and $d[0] -eq $want.id) { return , $d } }
    foreach ($d in $all) { if ($want.name -and $d[1] -eq $want.name) { return , $d } }
    # ドライバーの入れ直しなどで id が変わり、名前に「2- 」のような番号が付くことがある → 番号を除いて比べる
    if ($want.name) {
        $norm = { param($s) ($s -replace '\(\d+-\s*', '(').Trim() }
        $w = & $norm $want.name
        foreach ($d in $all) { if ((& $norm $d[1]) -eq $w) { return , $d } }
    }
    return $null
}

# プロセス名 → そのウィンドウ (手前から順)
function Find-ProcWindows([string]$name, $procs) {
    if (-not $procs) { $procs = [Diagnostics.Process]::GetProcesses() }
    $ids = @($procs | Where-Object { $_.ProcessName -eq $name } | ForEach-Object { $_.Id })
    if (-not $ids.Count) { return @() }
    return @([DeckWin]::Find([int[]]$ids))
}

# 起動中ならウィンドウを前面へ (もう前面なら同じアプリの次のウィンドウへ)。出せたら $true
function Show-RunningApp($proc) {
    $wins = Find-ProcWindows $proc.Name
    if (-not $wins.Count) { return $false }
    $fg = [DeckInput]::Foreground()
    $h = $wins[0]
    if ($wins.Count -gt 1 -and $fg -eq $wins[0]) { $h = $wins[$wins.Count - 1] }   # 一番奥のウィンドウを手前へ = 順に切り替わる
    return [DeckInput]::Focus($h)
}

function Find-TargetWindow([string]$t) {
    $pn = Get-TargetProcessName $t
    $procs = @(Get-Process | Where-Object { $_.MainWindowHandle -ne 0 })
    $p = $procs | Where-Object { $_.ProcessName -eq $pn } | Select-Object -First 1
    if (-not $p) { $p = $procs | Where-Object { $_.MainWindowTitle -like "*$t*" } | Select-Object -First 1 }
    return $p
}

# キー/文字を送る前に対象アプリを前面へ (launch=true なら未起動時に起動して待つ)
function Enter-TargetApp([string]$t, [bool]$launch) {
    $p = Find-TargetWindow $t
    if (-not $p) {
        if (-not $launch) { throw "$t が起動していません" }
        Invoke-DeckAction ([pscustomobject]@{ type = 'app'; name = $t })
        for ($i = 0; $i -lt 50 -and -not $p; $i++) { Start-Sleep -Milliseconds 300; $p = Find-TargetWindow $t }
        if (-not $p) { throw "$t のウィンドウが見つかりません" }
        Start-Sleep -Milliseconds 800
    }
    if (-not [DeckInput]::Focus($p.MainWindowHandle)) { throw "$t を前面にできませんでした" }
    Start-Sleep -Milliseconds 120
}

# ---- 音量 (action.type = volume。device: speaker (既定) / mic / app、app: プロセス名) ----
function Get-DeckVolume($a) {
    if ($a.device -eq 'app') {
        $n = ([string]$a.app) -replace '\.exe$', ''
        $v = [DeckAudio]::GetAppVol($n)
        return @{ Level = $v; Mute = ($v -ge 0 -and [DeckAudio]::GetAppMute($n)) }
    }
    $d = if ($a.device -eq 'mic') { 'mic' } else { 'speaker' }
    return @{ Level = [DeckAudio]::GetVol($d); Mute = [DeckAudio]::GetMute($d) }
}
function Set-DeckVolume($a, [int]$level) {
    if ($a.device -eq 'app') { [void][DeckAudio]::SetAppVol((([string]$a.app) -replace '\.exe$', ''), $level); return }
    [DeckAudio]::SetVol($(if ($a.device -eq 'mic') { 'mic' } else { 'speaker' }), $level)
}
function Set-DeckMute($a, [bool]$mute) {
    if ($a.device -eq 'app') { [void][DeckAudio]::SetAppMute((([string]$a.app) -replace '\.exe$', ''), $mute); return }
    [DeckAudio]::SetMute($(if ($a.device -eq 'mic') { 'mic' } else { 'speaker' }), $mute)
}

function Invoke-DeckAction($a) {
    if ($null -eq $a) { throw 'action がありません' }
    if ($a.target -and $a.type -in 'keys', 'text') { Enter-TargetApp ([string]$a.target) ([bool]$a.launch) }
    switch ([string]$a.type) {
        'keys' { [DeckInput]::Keys([string]$a.keys) }
        'text' { [DeckInput]::Text([string]$a.text) }
        'run' {
            if ($a.args) { Start-Process -FilePath $a.path -ArgumentList $a.args }
            else { Start-Process -FilePath $a.path }
        }
        'url' { Start-Process ([string]$a.url) }
        'open' {
            # ファイル・フォルダを開く。すでに開いていれば (reuse: false 以外) そのウィンドウを前面に出す
            $p = [Environment]::ExpandEnvironmentVariables([string]$a.path).Trim().Trim('"')
            if (-not $p) { throw '開くファイル・フォルダが指定されていません' }
            if (-not (Test-Path -LiteralPath $p)) { throw "見つかりません: $p" }
            $full = (Resolve-Path -LiteralPath $p).ProviderPath
            if ($a.reuse -ne $false) {
                $h = Find-OpenWindow $full
                if ($h -ne [IntPtr]::Zero -and [DeckInput]::Focus($h)) { Write-Host '  → 開いているウィンドウを前面に出しました'; return }
            }
            Start-Process -FilePath $full
        }
        'audiodev' {
            # オーディオの出力先 / 入力先 (既定のデバイス) を切り替える
            #   mode: set (決まったデバイスにする、既定) / cycle (list の中で順番に。list が空なら全部)
            $flow = if ($a.flow -eq 'in') { 1 } else { 0 }
            $what = if ($flow) { '入力' } else { '出力' }
            $all = [DeckAudioDev]::Devices($flow)
            if ($a.mode -eq 'cycle') {
                $cands = New-Object System.Collections.ArrayList
                if (@($a.list).Count) {
                    foreach ($w in @($a.list)) { $d = Find-AudioDev $all $w; if ($d) { [void]$cands.Add($d) } }
                } else { foreach ($d in $all) { [void]$cands.Add($d) } }
                if (-not $cands.Count) { throw "切り替え先の${what}デバイスが見つかりません" }
                $cur = [DeckAudioDev]::DefaultId($flow)
                $idx = -1
                for ($k = 0; $k -lt $cands.Count; $k++) { if ($cands[$k][0] -eq $cur) { $idx = $k } }
                $next = $cands[($idx + 1) % $cands.Count]
            } else {
                $next = Find-AudioDev $all $a
                if (-not $next) { throw "${what}デバイスが見つかりません: $($a.name) (接続されていないか、無効になっています)" }
            }
            [DeckAudioDev]::SetDefault($next[0])
            Write-Host "  → ${what}: $($next[1])"
            if ($a.mode -eq 'cycle') { [pscustomobject]@{ DeckShow = "${what}: $($next[1])" } }
        }
        'mute' {
            # device: speaker / mic / allmic (すべてのマイク)、mode: toggle (既定) / on / off
            $dev = if ($a.device -in 'mic', 'allmic') { [string]$a.device } else { 'speaker' }
            $want = switch ([string]$a.mode) { 'on' { $true } 'off' { $false } default { -not [DeckAudio]::GetMute($dev) } }
            [DeckAudio]::SetMute($dev, $want)
        }
        'app' {
            $id = Resolve-App ([string]$a.name)
            if (-not $id) { throw "アプリが見つかりません: $($a.name)" }
            Start-Process explorer.exe "shell:AppsFolder\$id"
        }
        'powershell' {
            $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes([string]$a.command))
            Start-Process powershell.exe -WindowStyle Hidden -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $enc
        }
        'volume' {
            # 音量スライダー: 端末でドラッグ = 音量 (VOL)、タップ = ミュート切り替え。level があればその音量にする
            if ($null -ne $a.level -and "$($a.level)" -ne '') { Set-DeckVolume $a ([int]$a.level) }
            else {
                $st = Get-DeckVolume $a
                if ($st.Level -lt 0) { throw "$($a.app) の音声がありません (音を出したことがあるアプリだけ調整できます)" }
                Set-DeckMute $a (-not $st.Mute)
            }
        }
        'clip' {
            # クリップボード履歴: n 番目に新しくコピーした文字を貼り付け (paste: false ならコピーだけ)
            $n = [Math]::Max(1, [int]$a.n)
            if ($Shared.Clips.Count -lt $n) { throw "履歴 $n はまだありません (PC で文字をコピーすると増えます)" }
            $t = [string]$Shared.Clips[$n - 1]
            $Shared.ClipIgnore = $t
            [DeckSys]::SetClipText($t)
            if ($a.paste -ne $false) { Start-Sleep -Milliseconds 80; [DeckInput]::Keys('ctrl+v') }
        }
        'window' {
            # ウィンドウ配置: op (left/right/max/nextmon/custom など)、app = 動かすアプリのプロセス名 (空 = 前面のウィンドウ)、mon = モニター番号 (0 / 空 = 今のモニター)
            $h = [IntPtr]::Zero
            if ($a.app) {
                $n = ([string]$a.app) -replace '\.exe$', ''
                $w = @(Find-ProcWindows $n)
                if (-not $w.Count) { throw "$n のウィンドウがありません (起動していないか、ウィンドウを開いていません)" }
                $h = $w[0]
            } else { $h = [DeckPlace]::Foreground() }
            if ($h -eq [IntPtr]::Zero) { throw '動かすウィンドウがありません (デスクトップやタスクバーは動かせません)' }
            $pct = { param($v, $d) if ($null -eq $v -or "$v" -eq '') { $d } else { [Math]::Max(0, [Math]::Min(100, [double]$v)) / 100 } }
            [DeckPlace]::Do($h, $(if ($a.op) { [string]$a.op } else { 'left' }), [int]$a.mon,
                (& $pct $a.x 0), (& $pct $a.y 0), (& $pct $a.w 0.5), (& $pct $a.h 1))
        }
        'http' {
            # Webhook / HTTP リクエスト: url, method (GET/POST/PUT/PATCH/DELETE), body, headers ("名前: 値" を 1 行ずつ), show = 応答を端末に表示
            $u = ([string]$a.url).Trim()
            if ($u -notmatch '^https?://[^\s/]+') { throw 'URL は http:// か https:// で始めてください' }
            [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
            $m = if ($a.method) { ([string]$a.method).ToUpper() } else { 'GET' }
            if ($m -notin 'GET', 'POST', 'PUT', 'PATCH', 'DELETE') { throw "未対応のメソッド: $m" }
            $hd = @{}; $ct = $null
            foreach ($ln in ([string]$a.headers) -split "`r?`n") {
                if ($ln -notmatch '^\s*([!#$%&''*+.^_`|~0-9A-Za-z-]+)\s*:\s*(.*?)\s*$') { continue }
                if ($Matches[1] -eq 'Content-Type') { $ct = $Matches[2] } else { $hd[$Matches[1]] = $Matches[2] }
            }
            $p = @{ Uri = $u; Method = $m; UseBasicParsing = $true; TimeoutSec = 15; Headers = $hd }
            $body = [string]$a.body
            if ($m -ne 'GET' -and $body) {
                if (-not $ct) { $ct = if ($body.TrimStart() -match '^[\[{]') { 'application/json; charset=utf-8' } else { 'text/plain; charset=utf-8' } }
                $p.Body = [Text.Encoding]::UTF8.GetBytes($body)
                $p.ContentType = $ct
            }
            try { $r = Invoke-WebRequest @p }
            catch {
                $resp = $_.Exception.Response
                if ($resp -and $resp.StatusCode) { throw "HTTP $([int]$resp.StatusCode) ($($resp.StatusDescription))" }
                throw "送れませんでした: $($_.Exception.Message)"
            }
            if ($a.show) {
                # 応答の本文 (UTF-8 として読む。長い時は先頭だけ)
                $txt = ''
                try { $txt = [Text.Encoding]::UTF8.GetString($r.RawContentStream.ToArray()) } catch { $txt = [string]$r.Content }
                $txt = ($txt -replace '\s+', ' ').Trim()
                if ($txt.Length -gt 120) { $txt = $txt.Substring(0, 120) + '…' }
                [pscustomobject]@{ DeckShow = "$([int]$r.StatusCode) $txt".Trim() }
            }
        }
        'none' { }   # 何もしない (ライブ表示だけのボタンなど)
        'sound' {
            # 効果音: file = "sounds/..." か "win:..."、volume 0〜100、stop = 鳴っている音を全部止める
            if ($a.stop) { [DeckSound]::StopAll() }
            else { Invoke-DeckSound ([string]$a.file) $a.volume }
        }
        'timer' { }   # タイマーは端末が数える (終わった時は TIMER で音を鳴らす)
        'folder' { }  # フォルダは端末が開く
        'profile' { throw 'プロファイルの切り替えは、複数の手順の中では使えません' }   # 通常はサーバーが直接処理する
        'obs' {
            # OBS: op = stream (配信) / record (録画) / pause (録画の一時停止) / scene (シーン切替) / mute (音声のミュート)
            $arg = switch ([string]$a.op) { 'scene' { [string]$a.scene } 'mute' { [string]$a.input } default { '' } }
            if ($a.op -in 'scene', 'mute' -and -not $arg) { throw "OBS の$(if ($a.op -eq 'scene') { 'シーン名' } else { '音声の名前' })が空です" }
            [DeckObs]::Do([string]$a.op, $arg)
        }
        'wait' {
            # 複数の手順の途中で待つ (最大 60 秒)
            Start-Sleep -Milliseconds ([Math]::Min(60000, [Math]::Max(0, [int]$a.ms)))
        }
        'multi' {
            $n = 0
            foreach ($x in @($a.actions)) {
                $n++
                if ($null -eq $x) { continue }
                if ($x.type -eq 'multi') { throw "手順 ${n}: 複数の手順の中に、さらに複数の手順は入れられません" }
                try { Invoke-DeckAction $x }
                catch { throw "手順 ${n} ($($x.type)): $($_.Exception.Message)" }
                if ($a.delay) { Start-Sleep -Milliseconds ([int]$a.delay) }   # 手順の間の共通の間隔 (任意)
            }
        }
        default { throw "未対応の action type: $($a.type)" }
    }
}

