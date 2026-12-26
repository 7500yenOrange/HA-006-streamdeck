package local.streamdeck;

import android.animation.Animator;
import android.animation.AnimatorListenerAdapter;
import android.animation.ValueAnimator;
import android.app.Activity;
import android.content.Context;
import android.content.SharedPreferences;
import android.content.pm.ActivityInfo;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Canvas;
import android.util.Base64;
import java.util.ArrayList;
import java.util.Calendar;
import java.util.TimeZone;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.Map;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.RectF;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.view.HapticFeedbackConstants;
import android.view.MotionEvent;
import android.view.View;
import android.view.WindowManager;
import android.widget.Toast;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.io.OutputStreamWriter;
import java.io.PrintWriter;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * USB (adb reverse) 経由で PC の server.ps1 と TCP 接続し、
 * 受け取った設定でボタンを描画・押下を PC に送る。
 */
public class MainActivity extends Activity {
    static final int PORT = 8765;

    final Handler ui = new Handler(Looper.getMainLooper());
    final ExecutorService sender = Executors.newSingleThreadExecutor();
    DeckView deck;
    volatile int gen;
    volatile boolean running;
    volatile Socket sock;
    volatile PrintWriter out;

    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                | WindowManager.LayoutParams.FLAG_FULLSCREEN
                | WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
                | WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED
                | WindowManager.LayoutParams.FLAG_DISMISS_KEYGUARD);
        deck = new DeckView(this);
        setContentView(deck);
    }

    @Override
    protected void onResume() {
        super.onResume();
        hideUi();
        running = true;
        lastTouch = SystemClock.uptimeMillis();
        ui.removeCallbacks(dispTick);
        ui.post(dispTick);
        final int g = ++gen;
        new Thread(new Runnable() {
            public void run() { netLoop(g); }
        }, "deck-net").start();
    }

    @Override
    protected void onPause() {
        super.onPause();
        running = false;
        gen++;
        ui.removeCallbacks(dispTick);
        closeSock();
    }

    @Override
    public void onWindowFocusChanged(boolean hasFocus) {
        super.onWindowFocusChanged(hasFocus);
        if (hasFocus) hideUi();
    }

    void hideUi() {
        getWindow().getDecorView().setSystemUiVisibility(
                View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
                        | View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                        | View.SYSTEM_UI_FLAG_FULLSCREEN
                        | View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                        | View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
                        | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN);
    }

    boolean alive(int g) { return running && g == gen; }

    void closeSock() {
        Socket s = sock;
        sock = null;
        out = null;
        if (s != null) try { s.close(); } catch (IOException ignored) { }
    }

    // ---------------- network ----------------

    void netLoop(int g) {
        while (alive(g)) {
            final Socket s = new Socket();
            try {
                s.connect(new InetSocketAddress("127.0.0.1", PORT), 2000);
                s.setSoTimeout(8000);
                s.setTcpNoDelay(true);
                BufferedReader in = new BufferedReader(new InputStreamReader(s.getInputStream(), "UTF-8"));
                final PrintWriter w = new PrintWriter(new OutputStreamWriter(s.getOutputStream(), "UTF-8"), true);
                sock = s;
                out = w;
                w.println("HELLO " + Build.MODEL);
                new Thread(new Runnable() {
                    public void run() {
                        while (sock == s && !s.isClosed()) {
                            w.println("PING");
                            SystemClock.sleep(2000);
                        }
                    }
                }, "deck-ping").start();
                String line;
                while (alive(g) && (line = in.readLine()) != null) handle(line);
            } catch (Exception ignored) {
            } finally {
                try { s.close(); } catch (IOException ignored) { }
                if (sock == s) { sock = null; out = null; }
                ui.post(new Runnable() { public void run() { deck.setConnected(false); closeAllAsks(); } });
            }
            SystemClock.sleep(1000);
        }
    }

    void send(final String msg) {
        sender.execute(new Runnable() {
            public void run() {
                PrintWriter w = out;
                if (w != null) w.println(msg);
            }
        });
    }

    void handle(String line) {
        int sp = line.indexOf(' ');
        final String cmd = sp < 0 ? line : line.substring(0, sp);
        final String arg = sp < 0 ? "" : line.substring(sp + 1);
        ui.post(new Runnable() {
            public void run() {
                if (cmd.equals("CONFIG")) {
                    try {
                        JSONObject c = new JSONObject(arg);
                        deck.setConfig(c);
                        deck.setConnected(true);
                        applyOrientation(c.optString("orientation", "landscape"));
                    } catch (JSONException e) {
                        toast("設定JSONエラー: " + e.getMessage());
                    }
                } else if (cmd.equals("OK") || cmd.equals("ERR")) {
                    String[] p = arg.split(" ", 3);
                    try {
                        int pg = Integer.parseInt(p[0]), i = Integer.parseInt(p[1]);
                        // 成功した時だけトグル状態を進める (2回タップ/長押しの動作では進めない)
                        boolean tap = p.length < 3 || !(p[2].equals("double") || p[2].equals("hold"));
                        if (cmd.equals("OK") && tap) deck.flipState(pg, i);
                        deck.flash(pg, i, cmd.equals("OK"));
                    } catch (Exception ignored) { }
                    if (cmd.equals("ERR") && p.length > 2) toast(p[2]);
                } else if (cmd.equals("YT")) {
                    deck.setYt(arg);
                } else if (cmd.equals("YTIMG")) {
                    int s2 = arg.indexOf(' ');
                    if (s2 > 0) deck.putThumb(arg.substring(0, s2), arg.substring(s2 + 1));
                } else if (cmd.equals("LIVE")) {
                    deck.setLive(arg);
                } else if (cmd.equals("STATE")) {
                    String[] p = arg.split(" ");
                    // "STATE ページ 番号 状態 [フォルダの位置]"
                    try { deck.setStateAt(Integer.parseInt(p[0]), p.length > 3 ? p[3] : "", Integer.parseInt(p[1]), Integer.parseInt(p[2])); }
                    catch (Exception ignored) { }
                } else if (cmd.equals("RUN")) {
                    // "RUN ページ 番号 0|1 [フォルダの位置]": アプリが PC で起動中か
                    String[] p = arg.split(" ");
                    try { deck.setRunning(Integer.parseInt(p[0]), p.length > 3 ? p[3] : "", Integer.parseInt(p[1]), Integer.parseInt(p[2])); }
                    catch (Exception ignored) { }
                } else if (cmd.equals("VOLS")) {
                    // "VOLS ページ 番号 音量 ミュート [フォルダの位置]": 音量スライダーの今の値
                    String[] p = arg.split(" ");
                    try { deck.setVol(Integer.parseInt(p[0]), p.length > 4 ? p[4] : "", Integer.parseInt(p[1]), Integer.parseInt(p[2]), "1".equals(p[3])); }
                    catch (Exception ignored) { }
                } else if (cmd.equals("MEDIAART")) {
                    // "MEDIAART id base64": 再生中の曲のジャケット
                    int s2 = arg.indexOf(' ');
                    if (s2 > 0) deck.setMediaArt(arg.substring(0, s2), arg.substring(s2 + 1));
                } else if (cmd.equals("PAGE")) {
                    // PC のホットキー: "PAGE 番号" / "PAGE +1" / "PAGE -1" / "PAGE ." (画面を点けるだけ)
                    String s = arg.trim();
                    try {
                        if (s.equals("+1")) deck.turnPage(1);
                        else if (s.equals("-1")) deck.turnPage(-1);
                        else if (!s.equals(".")) deck.goPage(Integer.parseInt(s));
                    } catch (NumberFormatException ignored) { }
                    wake();
                } else if (cmd.equals("AUTO")) {
                    try {
                        int n = Integer.parseInt(arg.trim());
                        deck.auto(n);
                        if (n >= 0) wake();   // アプリに合わせてページが変わった時は画面も点ける
                    } catch (NumberFormatException ignored) { }
                } else if (cmd.equals("MSG")) {
                    toast(arg);
                } else if (cmd.equals("ASK")) {
                    showAsk(arg);
                } else if (cmd.equals("ASKEND")) {
                    closeAsk(arg.trim());
                }
            }
        });
    }

    void applyOrientation(String o) {
        int want = "portrait".equals(o) ? ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT
                : "auto".equals(o) ? ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
                : ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE;
        if (getRequestedOrientation() != want) setRequestedOrientation(want);
    }

    void toast(String s) { Toast.makeText(this, s, Toast.LENGTH_SHORT).show(); }

    // ---------------- AI (Claude Code) の承認 ----------------
    // PC の approve-hook.ps1 → サーバー → "ASK {id,title,detail}" で表示し、"ANSWER id allow|deny" で返す
    final HashMap<String, android.app.AlertDialog> asks = new HashMap<String, android.app.AlertDialog>();
    android.media.ToneGenerator askTone;

    void showAsk(String json) {
        final String id;
        String title, detail;
        try {
            JSONObject o = new JSONObject(json);
            id = o.getString("id");
            title = o.optString("title", "AI の確認");
            detail = o.optString("detail", "");
        } catch (JSONException e) { return; }
        if (asks.containsKey(id)) return;
        wake();
        android.widget.TextView tv = new android.widget.TextView(this);
        tv.setText(detail);
        tv.setTextSize(17);
        tv.setTextColor(Color.WHITE);
        tv.setTypeface(android.graphics.Typeface.MONOSPACE);
        tv.setPadding(40, 16, 40, 16);
        android.widget.ScrollView sv = new android.widget.ScrollView(this);
        sv.addView(tv);
        android.app.AlertDialog dlg = new android.app.AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Dialog_Alert)
                .setTitle(title)
                .setView(sv)
                .setPositiveButton("許可", new android.content.DialogInterface.OnClickListener() {
                    public void onClick(android.content.DialogInterface d, int w) { answerAsk(id, "allow"); }
                })
                .setNegativeButton("拒否", new android.content.DialogInterface.OnClickListener() {
                    public void onClick(android.content.DialogInterface d, int w) { answerAsk(id, "deny"); }
                })
                .setCancelable(false)
                .create();
        asks.put(id, dlg);
        dlg.show();
        dlg.getButton(android.app.AlertDialog.BUTTON_POSITIVE).setTextSize(24);
        dlg.getButton(android.app.AlertDialog.BUTTON_NEGATIVE).setTextSize(24);
        try {
            if (askTone == null) askTone = new android.media.ToneGenerator(android.media.AudioManager.STREAM_NOTIFICATION, 80);
            askTone.startTone(android.media.ToneGenerator.TONE_PROP_BEEP2, 300);
        } catch (RuntimeException ignored) { }
    }

    void answerAsk(String id, String d) {
        asks.remove(id);
        if (out == null) toast("PC に接続されていません (PC の画面で答えてください)");
        else send("ANSWER " + id + " " + d);
        hideUi();
    }

    void closeAsk(String id) {
        android.app.AlertDialog d = asks.remove(id);
        if (d != null) d.dismiss();
        hideUi();
    }

    void closeAllAsks() {
        for (android.app.AlertDialog d : asks.values()) d.dismiss();
        asks.clear();
    }

    // ---------------- 画面の明るさ・スリープ ("display" 設定) ----------------
    //  brightness: 通常の明るさ 0〜1 (未指定 = 端末の設定のまま)
    //  dimAfter / dimLevel: 触らずに N 秒で dimLevel の明るさへ減光 (0 = しない)
    //  sleepAfter: 触らずに N 秒で消灯 (黒い画面 + 最低輝度、0 = しない)。最初のタッチは点灯だけ
    //  night: { enabled, from: "23:00", to: "7:00" } の間は 30 秒で消灯 (時刻は PC の時計)
    long lastTouch = SystemClock.uptimeMillis();
    int dispState = 0;               // 0 通常 / 1 減光 / 2 消灯
    boolean swallowTouch;            // 消灯中に触れた一連のタッチは、点灯だけにしてボタンには渡さない
    final Runnable dispTick = new Runnable() {
        public void run() { updateDisplay(); ui.postDelayed(this, 1000); }
    };

    JSONObject dispCfg() {
        JSONObject d = deck == null || deck.cfg == null ? null : deck.cfg.optJSONObject("display");
        return d == null ? new JSONObject() : d;
    }

    static int hm(String s) {
        try { String[] a = s.split(":"); return Integer.parseInt(a[0].trim()) * 60 + Integer.parseInt(a[1].trim()); }
        catch (Exception e) { return 0; }
    }

    boolean isNight(JSONObject d) {
        JSONObject n = d.optJSONObject("night");
        if (n == null || !n.optBoolean("enabled")) return false;
        int from = hm(n.optString("from", "0:00")), to = hm(n.optString("to", "7:00"));
        Calendar c = deck.pcNow();
        int now = c.get(Calendar.HOUR_OF_DAY) * 60 + c.get(Calendar.MINUTE);
        return from <= to ? (now >= from && now < to) : (now >= from || now < to);
    }

    void updateDisplay() {
        JSONObject d = dispCfg();
        long idle = (SystemClock.uptimeMillis() - lastTouch) / 1000;
        int dimAfter = d.optInt("dimAfter", 0), sleepAfter = d.optInt("sleepAfter", 0);
        if (isNight(d)) sleepAfter = sleepAfter > 0 ? Math.min(sleepAfter, 30) : 30;
        setDispState(sleepAfter > 0 && idle >= sleepAfter ? 2 : dimAfter > 0 && idle >= dimAfter ? 1 : 0);
    }

    void setDispState(int st) {
        JSONObject d = dispCfg();
        float full = d.has("brightness") ? (float) d.optDouble("brightness", 1) : WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE;
        float dim = (float) d.optDouble("dimLevel", 0.2);
        float v = st == 0 ? full : st == 1 ? (full >= 0 ? Math.min(full, dim) : dim) : 0f;
        if (v >= 0) v = Math.max(0f, Math.min(1f, v));
        WindowManager.LayoutParams lp = getWindow().getAttributes();
        if (Math.abs(lp.screenBrightness - v) > 0.001f) { lp.screenBrightness = v; getWindow().setAttributes(lp); }
        if (st != dispState) {
            dispState = st;
            deck.sleeping = st == 2;
            deck.invalidate();
        }
    }

    void wake() { lastTouch = SystemClock.uptimeMillis(); setDispState(0); }

    @Override
    public boolean dispatchTouchEvent(MotionEvent e) {
        int act = e.getActionMasked();
        if (act == MotionEvent.ACTION_DOWN) {
            lastTouch = SystemClock.uptimeMillis();
            if (dispState == 2) swallowTouch = true;   // 消灯中: このタッチは点灯だけ
            if (dispState != 0) wake();
        }
        if (swallowTouch) {
            if (act == MotionEvent.ACTION_UP || act == MotionEvent.ACTION_CANCEL) swallowTouch = false;
            return true;
        }
        return super.dispatchTouchEvent(e);
    }

    // ---------------- view ----------------

    // YouTube ページのタップ領域
    static class Hit {
        final RectF r;
        final String cmd;
        Hit(RectF r, String cmd) { this.r = r; this.cmd = cmd; }
    }

    static String fmtTime(double sec) {
        int s = (int) Math.max(0, sec), h = s / 3600, m = (s / 60) % 60;
        return h > 0 ? String.format("%d:%02d:%02d", h, m, s % 60) : String.format("%d:%02d", m, s % 60);
    }

    static int parseColor(String s, int def) {
        if (s == null || s.isEmpty()) return def;
        try { return Color.parseColor(s); } catch (Exception e) { return def; }
    }

    static int darken(int c, float f) {
        return Color.argb(Color.alpha(c), (int) (Color.red(c) * (1 - f)),
                (int) (Color.green(c) * (1 - f)), (int) (Color.blue(c) * (1 - f)));
    }

    class DeckView extends View {
        JSONObject cfg;
        int page;
        boolean connected;
        int cols = 5, rows = 3;
        int pressed = -1;
        float downX, downY;
        long downT;
        int flashIdx = -1;
        boolean flashOk;
        long flashUntil;
        final Paint p = new Paint(Paint.ANTI_ALIAS_FLAG);
        final RectF r = new RectF();
        final RectF ir = new RectF();
        final RectF rr = new RectF();   // 起動中の印
        final Paint bp = new Paint(Paint.ANTI_ALIAS_FLAG | Paint.FILTER_BITMAP_FLAG);
        final HashMap<String, Bitmap> images = new HashMap<String, Bitmap>();

        DeckView(Context c) { super(c); }

        String profileName = null;   // 表示中のプロファイル (配置セット)

        void setConfig(JSONObject c) {
            String np = c.optString("profile", "");
            boolean switched = profileName != null && !np.equals(profileName);
            profileName = np;
            cfg = c;
            running.clear();   // 起動中の印・音量は PC が送り直す
            vols.clear();
            if (switched) {
                // 別のプロファイルに切り替わったら最初のページから
                page = 0;
                autoActive = false;
                candOff = 0;
                folderPath.clear();
                toast("プロファイル: " + np);
            }
            if (page >= pages().length()) page = 0;
            if (!folderValid()) folderPath.clear();   // 設定が変わって開いていたフォルダが無くなった
            images.clear();
            JSONArray ps = pages();
            for (int k = 0; k < ps.length(); k++) {
                JSONObject pg = ps.optJSONObject(k);
                loadImages(pg == null ? null : pg.optJSONArray("buttons"), k, "");
            }
            invalidate();
        }

        // ボタンの画像を読み込む (フォルダの中も)。キーは addr(ページ, フォルダの位置, 番号)
        void loadImages(JSONArray bs, int pg, String path) {
            if (bs == null) return;
            for (int i = 0; i < bs.length(); i++) {
                JSONObject b = bs.optJSONObject(i);
                if (b == null) continue;
                putImage(addr(pg, path, i), b.optString("img", ""));
                JSONObject tg = b.optJSONObject("toggle");
                if (tg != null) putImage(addr(pg, path, i) + ":1", tg.optString("img", ""));
                JSONObject f = b.optJSONObject("folder");
                if (f != null) loadImages(f.optJSONArray("buttons"), pg, path.isEmpty() ? "" + i : path + "." + i);
            }
        }

        // ---- フォルダ ("action": { "type": "folder" }, "folder": { "buttons": [...] }) ----
        final ArrayList<Integer> folderPath = new ArrayList<Integer>();   // 開いているフォルダの位置 (ページ直下からの番号)

        String pathStr() {
            StringBuilder sb = new StringBuilder();
            for (int k = 0; k < folderPath.size(); k++) { if (k > 0) sb.append('.'); sb.append(folderPath.get(k)); }
            return sb.toString();
        }

        String addr(int pg, String path, int i) { return pg + (path.isEmpty() ? "" : "@" + path) + ":" + i; }

        boolean inFolder() { return !folderPath.isEmpty(); }

        JSONArray pageButtons() {
            JSONObject pg = pages().optJSONObject(page);
            JSONArray a = pg == null ? null : pg.optJSONArray("buttons");
            return a == null ? new JSONArray() : a;
        }

        // 開いているフォルダのボタン (フォルダを開いていなければページのボタン)
        JSONObject currentFolderButton() {
            JSONArray a = pageButtons();
            JSONObject b = null;
            for (int idx : folderPath) {
                b = a.optJSONObject(idx);
                JSONObject f = b == null ? null : b.optJSONObject("folder");
                a = f == null ? new JSONArray() : f.optJSONArray("buttons");
                if (a == null) a = new JSONArray();
            }
            return b;
        }

        boolean folderValid() {
            JSONArray a = pageButtons();
            for (int idx : folderPath) {
                JSONObject b = a.optJSONObject(idx);
                JSONObject f = b == null ? null : b.optJSONObject("folder");
                if (f == null) return false;
                a = f.optJSONArray("buttons");
                if (a == null) a = new JSONArray();
            }
            return true;
        }

        void openFolder(int i) { folderPath.add(i); pressed = -1; invalidate(); }

        void closeFolder() { if (!folderPath.isEmpty()) folderPath.remove(folderPath.size() - 1); pressed = -1; invalidate(); }

        // フォルダの中の左上: 「◀ 戻る」とフォルダ名
        void drawBack(Canvas cv, boolean down, float m, float rad) {
            if (down) r.inset(m * 0.03f, m * 0.03f);
            p.setStyle(Paint.Style.FILL);
            p.setColor(down ? 0xFF0F172A : 0xFF334155);
            cv.drawRoundRect(r, rad, rad, p);
            JSONObject fb = currentFolderButton();
            String name = fb == null ? "" : fb.optString("label", "").replace('\n', ' ');
            float cx = r.centerX();
            p.setTextAlign(Paint.Align.CENTER);
            p.setColor(Color.WHITE);
            p.setTextSize(fit("◀ 戻る", r.width() * 0.85f, r.height() * 0.22f));
            drawLines(cv, "◀ 戻る", cx, r.top + r.height() * 0.40f);
            if (!name.isEmpty()) {
                p.setColor(0xFFCBD5E1);
                p.setTextSize(fit(name, r.width() * 0.88f, r.height() * 0.14f));
                drawLines(cv, name, cx, r.top + r.height() * 0.75f);
            }
        }

        void putImage(String key, String img) {
            if (img.isEmpty()) return;
            try {
                byte[] raw = Base64.decode(img, Base64.DEFAULT);
                Bitmap bm = BitmapFactory.decodeByteArray(raw, 0, raw.length);
                if (bm != null) images.put(key, bm);
            } catch (IllegalArgumentException ignored) { }
        }

        // ---- トグル状態 (端末に保存して再起動後も保持) ----
        // トグル状態はプロファイルごとに保存 (メインは以前と同じキー)
        String profPrefix() {
            return profileName == null || profileName.isEmpty() || profileName.equals("メイン") ? "" : profileName + "/";
        }

        // 開いているフォルダの中の番号 i のキー
        String stateKey(int pg, int i) { return stateKeyAt(pg, pathStr(), i); }

        String stateKeyAt(int pg, String path, int i) { return profPrefix() + addr(pg, path, i); }

        int stateOf(int pg, int i) { return getSharedPreferences("toggle", MODE_PRIVATE).getInt(stateKey(pg, i), 0); }

        void flipState(int pg, int i) {
            JSONObject b = pg == page ? buttons().optJSONObject(i) : null;
            if (b == null || b.optJSONObject("toggle") == null) return;
            if (b.has("sync")) return;   // PC の実際の状態に合わせるボタンは STATE で更新される
            setState(pg, i, 1 - stateOf(pg, i));
        }

        void setState(int pg, int i, int s) { setStateAt(pg, pathStr(), i, s); }

        // アプリボタンの起動中の印 (キーは addr)
        final HashMap<String, Integer> running = new HashMap<String, Integer>();

        void setRunning(int pg, String path, int i, int s) {
            Integer old = running.put(addr(pg, path, i), s);
            if (old == null || old != s) invalidate();
        }

        // ---- 音量スライダー ("action": { "type": "volume" }) ----
        final HashMap<String, int[]> vols = new HashMap<String, int[]>();   // addr → { 音量 (-1 = 音声なし), ミュート }
        int volCell = -1, volStart;       // ドラッグ中のボタンと、始めた時の音量
        boolean volDrag;
        long volSentAt, volHoldUntil;     // ドラッグ中〜直後は PC からの値で表示を戻さない
        int volSentLv = -1;

        boolean isVol(JSONObject b) {
            JSONObject a = b == null ? null : b.optJSONObject("action");
            return a != null && "volume".equals(a.optString("type"));
        }

        void setVol(int pg, String path, int i, int lv, boolean mute) {
            String k = addr(pg, path, i);
            if (SystemClock.uptimeMillis() < volHoldUntil && volKey != null && volKey.equals(k)) return;
            vols.put(k, new int[] { lv, mute ? 1 : 0 });
            invalidate();
        }
        String volKey;

        void sendVol(int lv, boolean force) {
            long now = SystemClock.uptimeMillis();
            if (lv == volSentLv || (!force && now - volSentAt < 60)) return;
            volSentAt = now;
            volSentLv = lv;
            String path = pathStr();
            send("VOL " + page + " " + volCell + " " + lv + (path.isEmpty() ? "" : " " + path));
        }

        void drawVol(Canvas cv, JSONObject b, int i, String label, float m, float rad) {
            int[] v = vols.get(addr(page, pathStr(), i));
            int lv = v == null ? -1 : v[0];
            boolean mute = v != null && v[1] == 1;
            JSONObject a = b.optJSONObject("action");
            String dev = a == null ? "" : a.optString("device", "");
            if (lv >= 0) {
                // 下から音量の分だけ塗る (スライダー)
                cv.save();
                cv.clipRect(r.left, r.bottom - r.height() * lv / 100f, r.right, r.bottom);
                p.setColor(mute ? 0x33FFFFFF : 0x6660A5FA);
                cv.drawRoundRect(r, rad, rad, p);
                cv.restore();
            }
            String main = lv < 0 ? "--" : (mute ? "🔇 " : "") + lv + "%";
            String sub = label != null && !label.isEmpty() ? label
                    : dev.equals("mic") ? "マイク" : dev.equals("app") ? a.optString("app", "アプリ") : "音量";
            if (lv < 0 && dev.equals("app")) sub = sub + "\n(音声なし)";
            float cx = r.centerX();
            p.setColor(mute ? 0xFF9CA3AF : Color.WHITE);
            p.setTextAlign(Paint.Align.CENTER);
            p.setFakeBoldText(true);
            p.setTextSize(fit(main, r.width() * 0.88f, r.height() * 0.30f));
            drawLines(cv, main, cx, r.top + r.height() * 0.42f);
            p.setFakeBoldText(false);
            p.setColor(0xCCFFFFFF);
            p.setTextSize(fit(sub, r.width() * 0.9f, r.height() * 0.15f));
            drawLines(cv, sub, cx, r.top + r.height() * 0.72f);
            // 右端の小さな ↕ (ドラッグできる目印)
            p.setColor(0x88FFFFFF);
            p.setTextSize(m * 0.12f);
            cv.drawText("↕", r.right - m * 0.1f, r.top + m * 0.16f, p);
        }

        void setStateAt(int pg, String path, int i, int s) {
            String k = stateKeyAt(pg, path, i);
            SharedPreferences sp = getSharedPreferences("toggle", MODE_PRIVATE);
            if (sp.getInt(k, 0) == s) return;
            sp.edit().putInt(k, s).apply();
            invalidate();
        }

        String str(JSONObject b, JSONObject t, String key) {
            if (t != null && t.has(key)) return t.optString(key, null);
            return b.has(key) ? b.optString(key, null) : null;
        }

        void setConnected(boolean c) {
            if (connected != c) { connected = c; invalidate(); }
        }

        JSONArray pages() {
            JSONArray a = cfg == null ? null : cfg.optJSONArray("pages");
            return a == null ? new JSONArray() : a;
        }

        JSONArray buttons() {
            JSONArray a = pageButtons();
            for (int idx : folderPath) {
                JSONObject b = a.optJSONObject(idx);
                JSONObject f = b == null ? null : b.optJSONObject("folder");
                a = f == null ? null : f.optJSONArray("buttons");
                if (a == null) return new JSONArray();
            }
            return a;
        }

        void layoutGrid() {
            int c = cfg == null ? 5 : Math.max(1, cfg.optInt("columns", 5));
            int rr = cfg == null ? 3 : Math.max(1, cfg.optInt("rows", 3));
            boolean portrait = getHeight() > getWidth();
            if ((portrait && c > rr) || (!portrait && rr > c)) { int t = c; c = rr; rr = t; }
            cols = c;
            rows = rr;
        }

        int cellAt(float x, float y) {
            layoutGrid();
            if (getWidth() == 0 || getHeight() == 0) return -1;
            int cx = (int) (x * cols / getWidth()), cy = (int) (y * rows / getHeight());
            if (cx < 0 || cy < 0 || cx >= cols || cy >= rows) return -1;
            return cy * cols + cx;
        }

        // ---- スワイプでページ切替: 指に付いてページが動く ----
        boolean swiping, snapping;
        float swipeDx;
        Bitmap swCur, swNext, swPrev;
        ValueAnimator swAnim;
        long dotsUntil;   // ページ位置の点を出しておく時刻

        // ページ pg を絵にする (スワイプ中に並べて動かす)
        Bitmap snapPage(int pg) {
            int W = getWidth(), H = getHeight();
            if (W <= 0 || H <= 0) return null;
            Bitmap bm;
            try { bm = Bitmap.createBitmap(W, H, Bitmap.Config.RGB_565); } catch (OutOfMemoryError e) { return null; }
            int sp = page, spr = pressed;
            ArrayList<Integer> fp = new ArrayList<Integer>(folderPath);
            if (pg != sp) { page = pg; folderPath.clear(); }
            pressed = -1;
            snapping = true;
            try { drawContent(new Canvas(bm)); }
            finally {
                snapping = false;
                page = sp; pressed = spr;
                folderPath.clear(); folderPath.addAll(fp);
            }
            return bm;
        }

        void startSwipe() {
            int n = pages().length();
            removeCallbacks(holdRun);
            pressed = -1; secondTap = false; volCell = -1; volDrag = false;
            swCur = snapPage(page);
            swNext = snapPage((page + 1) % n);
            swPrev = n == 2 ? swNext : snapPage((page - 1 + n) % n);
            swiping = swCur != null && swNext != null && swPrev != null;
            if (!swiping) dropSwipe();
        }

        void dropSwipe() {
            swiping = false;
            swCur = swNext = swPrev = null;   // 古い Android でも GC に任せる (描画中の recycle を避ける)
        }

        // 指を離した: 一定以上動かしたか素早く払ったら次 / 前のページへ、それ以外は元に戻す
        void endSwipe(boolean cancel) {
            if (!swiping) return;
            int W = getWidth();
            long dt = SystemClock.uptimeMillis() - downT;
            final int dir = cancel ? 0 : (Math.abs(swipeDx) > W / 4f || (dt < 300 && Math.abs(swipeDx) > W * 0.06f)) ? (swipeDx < 0 ? 1 : -1) : 0;
            final float from = swipeDx, to = dir == 0 ? 0 : -dir * W;
            swAnim = ValueAnimator.ofFloat(0f, 1f);
            swAnim.setDuration((long) Math.max(90, Math.min(220, Math.abs(to - from) / W * 260)));
            swAnim.setInterpolator(new android.view.animation.DecelerateInterpolator());
            swAnim.addUpdateListener(new ValueAnimator.AnimatorUpdateListener() {
                @Override public void onAnimationUpdate(ValueAnimator va) { swipeDx = from + (to - from) * (Float) va.getAnimatedValue(); invalidate(); }
            });
            swAnim.addListener(new AnimatorListenerAdapter() {
                boolean done;
                @Override public void onAnimationEnd(Animator an) {
                    if (done) return; done = true;
                    swAnim = null;
                    dropSwipe();
                    if (dir != 0) turnPage(dir); else invalidate();
                }
            });
            swAnim.start();
        }

        @Override
        protected void onDraw(Canvas cv) {
            if (swiping && !sleeping) {
                int W = getWidth();
                cv.drawBitmap(swCur, swipeDx, 0, null);
                Bitmap nb = swipeDx < 0 ? swNext : swPrev;
                if (swipeDx != 0) cv.drawBitmap(nb, swipeDx < 0 ? swipeDx + W : swipeDx - W, 0, null);
                drawDots(cv, swipeDx < -W / 2f ? 1 : swipeDx > W / 2f ? -1 : 0);
                return;
            }
            drawContent(cv);
            if (!sleeping && SystemClock.uptimeMillis() < dotsUntil) drawDots(cv, 0);
        }

        // ページ位置の点 (下の真ん中)。shift = スワイプ中に半分を越えた側
        void drawDots(Canvas cv, int shift) {
            int n = pages().length();
            if (n < 2 || cfg == null) return;
            int cur = ((page + shift) % n + n) % n;
            float m = Math.min(getWidth(), getHeight());
            float rad = m * 0.011f, step = rad * 3.4f, cy = getHeight() - rad * 3.2f;
            float x0 = getWidth() / 2f - (n - 1) * step / 2f;
            p.setStyle(Paint.Style.FILL);
            p.setColor(0x99000000);
            rr.set(x0 - rad * 2.6f, cy - rad * 2.2f, x0 + (n - 1) * step + rad * 2.6f, cy + rad * 2.2f);
            cv.drawRoundRect(rr, rad * 2.2f, rad * 2.2f, p);
            for (int k = 0; k < n; k++) {
                p.setColor(k == cur ? 0xFFFFFFFF : 0x66FFFFFF);
                cv.drawCircle(x0 + k * step, cy, k == cur ? rad * 1.15f : rad, p);
            }
        }

        void drawContent(Canvas cv) {
            if (sleeping) { cv.drawColor(Color.BLACK); return; }   // 消灯中
            cv.drawColor(parseColor(cfg == null ? null : cfg.optString("background", null), 0xFF0B0C10));
            p.setTextAlign(Paint.Align.CENTER);

            if (cfg == null) {
                p.setStyle(Paint.Style.FILL);
                p.setColor(0xFF9CA3AF);
                p.setTextSize(Math.min(getWidth(), getHeight()) * 0.05f);
                drawLines(cv, "PC からの接続を待っています…\nPC で start.bat を実行してください",
                        getWidth() / 2f, getHeight() / 2f);
                return;
            }

            if (isMon()) { mon().draw(cv); return; }
            if (mon != null && mon.running) mon.stop();   // モニターページから離れたら画面送りを止める
            if (isYt()) { drawYt(cv); return; }
            if (isTp()) { tpad().draw(cv); return; }

            layoutGrid();
            float w = getWidth() / (float) cols, h = getHeight() / (float) rows, m = Math.min(w, h);
            float gap = m * 0.06f, rad = m * 0.14f;
            JSONArray bs = buttons();
            long now = SystemClock.uptimeMillis();

            boolean nav = navOn();
            boolean hasLive = false;
            for (int i = 0; i < cols * rows; i++) {
                float x = (i % cols) * w, y = (i / cols) * h;
                r.set(x + gap, y + gap, x + w - gap, y + h - gap);
                if (nav && isNavCell(i)) {
                    drawNav(cv, i == pressed, m, rad, navNextIndex() < 0 ? 0 : (i == navIndex() ? -1 : 1));
                    continue;
                }
                if (inFolder() && i == 0) { drawBack(cv, i == pressed, m, rad); continue; }   // フォルダの中の左上は「戻る」
                JSONObject b = bs.optJSONObject(i);
                p.setStyle(Paint.Style.FILL);
                if (b == null) {
                    p.setColor(0xFF16181F);
                    cv.drawRoundRect(r, rad, rad, p);
                    continue;
                }
                // トグルボタンは状態 1 のとき toggle 側の見た目 (未指定の項目は通常側を引き継ぐ)
                JSONObject tg = b.optJSONObject("toggle");
                JSONObject t = (tg != null && stateOf(page, i) == 1) ? tg : null;
                int col = parseColor(str(b, t, "color"), 0xFF2B2F3A);
                if (i == pressed) {
                    r.inset(m * 0.03f, m * 0.03f);
                    col = darken(col, 0.35f);
                }
                p.setColor(col);
                cv.drawRoundRect(r, rad, rad, p);

                if (i == flashIdx && now < flashUntil) {
                    p.setStyle(Paint.Style.STROKE);
                    p.setStrokeWidth(m * 0.045f);
                    p.setColor(flashOk ? 0xFF4ADE80 : 0xFFF87171);
                    cv.drawRoundRect(r, rad, rad, p);
                    p.setStyle(Paint.Style.FILL);
                }

                if (armedKey != null && now < armedUntil && armedKey.equals(addr(page, pathStr(), i))) {
                    // 押し間違い防止: 確認待ち (オレンジの枠 + 案内)
                    p.setColor(0xF01F1300);
                    cv.drawRoundRect(r, rad, rad, p);
                    p.setStyle(Paint.Style.STROKE);
                    p.setStrokeWidth(m * 0.05f);
                    p.setColor(0xFFF59E0B);
                    cv.drawRoundRect(r, rad, rad, p);
                    p.setStyle(Paint.Style.FILL);
                    p.setColor(0xFFFDE68A);
                    p.setTextAlign(Paint.Align.CENTER);
                    p.setFakeBoldText(true);
                    String lbl = str(b, null, "label");
                    String msg = (lbl == null || lbl.isEmpty() ? "" : ellipsize(lbl.replace("\n", " "), 8) + "\n") + "もう一度\nタップで実行";
                    p.setTextSize(fit(msg, r.width() * 0.88f, r.height() * 0.17f));
                    drawLines(cv, msg, r.centerX(), r.centerY());
                    p.setFakeBoldText(false);
                    continue;
                }

                // 左上の小さな印: 2回タップ (2×) / 長押し (長) の動作があるボタン
                String marks = (b.optJSONObject("double") != null ? "2× " : "") + (b.optJSONObject("hold") != null ? "長" : "");
                if (!marks.isEmpty()) {
                    p.setColor(0xB3FFFFFF);
                    p.setTextAlign(Paint.Align.LEFT);
                    p.setTextSize(m * 0.1f);
                    cv.drawText(marks.trim(), r.left + m * 0.07f, r.top + m * 0.15f, p);
                    p.setTextAlign(Paint.Align.CENTER);
                }

                if (tg != null) {
                    // 右上の小さな丸: トグル状態の目印 (塗り = 状態2)
                    float dr = m * 0.045f, dx = r.right - m * 0.11f, dy = r.top + m * 0.11f;
                    p.setColor(0xCCFFFFFF);
                    p.setStyle(t != null ? Paint.Style.FILL : Paint.Style.STROKE);
                    p.setStrokeWidth(m * 0.015f);
                    cv.drawCircle(dx, dy, dr, p);
                    p.setStyle(Paint.Style.FILL);
                }

                Integer rs = running.get(addr(page, pathStr(), i));
                if (rs != null && rs == 1) {
                    // 下端の短い線: PC で起動中のアプリ (タスクバーの印と同じ考え方)
                    float bw = m * 0.16f, bh = m * 0.035f, by = r.bottom - m * 0.045f;
                    rr.set(r.centerX() - bw, by - bh, r.centerX() + bw, by);
                    p.setColor(0xFF60A5FA);
                    cv.drawRoundRect(rr, bh / 2, bh / 2, p);
                }

                p.setColor(parseColor(str(b, t, "textColor"), Color.WHITE));
                if (isTimer(b)) { drawTimer(cv, i, b, str(b, t, "label"), m, rad); continue; }
                if (isVol(b)) { drawVol(cv, b, i, str(b, t, "label"), m, rad); continue; }
                if (isClip(b)) { drawClip(cv, b, str(b, t, "label"), m); continue; }
                String liveKind = str(b, t, "live");
                if ("media".equals(liveKind)) { drawMedia(cv, str(b, t, "label"), m, rad); hasLive = true; continue; }
                if (liveKind != null && !liveKind.isEmpty()) {
                    drawLive(cv, liveKind, t != null && t.has("live") ? t : b, str(b, t, "label"), m);
                    hasLive = true;
                    continue;
                }
                String icon = str(b, t, "icon"), label = str(b, t, "label");
                if (icon == null) icon = "";
                if (label == null) label = "";
                float cx = r.centerX();
                Bitmap bm;
                if (t != null) {
                    bm = images.get(addr(page, pathStr(), i) + ":1");
                    if (bm == null && !t.has("icon")) bm = images.get(addr(page, pathStr(), i));
                } else {
                    bm = images.get(addr(page, pathStr(), i));
                }
                // 自分の画像を「ボタン全体に表示」: 角丸に切り抜いて敷き詰め、ラベルは下に重ねる
                JSONObject imgFace = t != null && t.has("image") ? t : b;
                if (bm != null && imgFace.has("image") && imgFace.optBoolean("imageFill")) {
                    cv.save();
                    Path clip = new Path();
                    clip.addRoundRect(r, rad, rad, Path.Direction.CW);
                    cv.clipPath(clip);
                    float sc = Math.max(r.width() / bm.getWidth(), r.height() / bm.getHeight());
                    float dw = bm.getWidth() * sc, dh = bm.getHeight() * sc;
                    ir.set(cx - dw / 2, r.centerY() - dh / 2, cx + dw / 2, r.centerY() + dh / 2);
                    cv.drawBitmap(bm, null, ir, bp);
                    if (i == pressed) { p.setColor(0x66000000); cv.drawRect(r, p); }
                    if (!label.isEmpty()) {
                        p.setColor(0x99000000);
                        cv.drawRect(r.left, r.bottom - r.height() * 0.30f, r.right, r.bottom, p);
                        p.setColor(parseColor(str(b, t, "textColor"), Color.WHITE));
                        p.setTextSize(fit(label, r.width() * 0.9f, r.height() * 0.16f));
                        drawLines(cv, label, cx, r.bottom - r.height() * 0.15f);
                    }
                    cv.restore();
                } else if (bm != null) {
                    float s = r.height() * (label.isEmpty() ? 0.62f : 0.50f);
                    float cy = label.isEmpty() ? r.centerY() : r.top + r.height() * 0.40f;
                    ir.set(cx - s / 2, cy - s / 2, cx + s / 2, cy + s / 2);
                    cv.drawBitmap(bm, null, ir, bp);
                    if (!label.isEmpty()) {
                        p.setTextSize(fit(label, r.width() * 0.9f, r.height() * 0.17f));
                        drawLines(cv, label, cx, r.top + r.height() * 0.82f);
                    }
                } else if (!icon.isEmpty() && !label.isEmpty()) {
                    p.setTextSize(r.height() * 0.36f);
                    drawLines(cv, icon, cx, r.top + r.height() * 0.40f);
                    p.setTextSize(fit(label, r.width() * 0.9f, r.height() * 0.15f));
                    drawLines(cv, label, cx, r.top + r.height() * 0.80f);
                } else if (!icon.isEmpty()) {
                    p.setTextSize(r.height() * 0.45f);
                    drawLines(cv, icon, cx, r.centerY());
                } else {
                    p.setTextSize(fit(label, r.width() * 0.88f, r.height() * 0.2f));
                    drawLines(cv, label, cx, r.centerY());
                }
            }

            if (!connected) {
                p.setStyle(Paint.Style.FILL);
                p.setColor(0xCC000000);
                float bh = m * 0.22f;
                cv.drawRect(0, getHeight() - bh, getWidth(), getHeight(), p);
                p.setColor(0xFFF87171);
                p.setTextSize(bh * 0.45f);
                drawLines(cv, "PC 未接続 — 再接続中…", getWidth() / 2f, getHeight() - bh / 2f);
            }

            if (now < flashUntil) postInvalidateDelayed(flashUntil - now);
            // 時計などがあるページは、次の秒の切り替わりで描き直す
            else if (hasLive) postInvalidateDelayed(1000 - (System.currentTimeMillis() + liveOffset) % 1000 + 20);
        }

        // 左下はページ切替セル (ページが 2 つ以上 & "nav": false でない時)
        boolean navOn() { return cfg != null && cfg.optBoolean("nav", true) && pages().length() > 1; }

        int navIndex() { return (rows - 1) * cols; }

        // 左下の右隣 = ▶ 次のページ (列が 1 つしかない時は使わず、左下 1 マスでタップ/長押し)
        int navNextIndex() { return cols >= 2 ? navIndex() + 1 : -1; }

        boolean isNavCell(int i) { return navOn() && i >= 0 && (i == navIndex() || i == navNextIndex()); }

        // 押したナビのマスで進む向き: ◀ = -1、▶ = +1 (1 マス式は長押しで -1)
        int navDir(int i, long heldMs) {
            if (navNextIndex() < 0) return heldMs > 500 ? -1 : 1;
            return i == navIndex() ? -1 : 1;
        }

        void drawNav(Canvas cv, boolean down, float m, float rad, int dir) {
            if (down) r.inset(m * 0.03f, m * 0.03f);
            p.setStyle(Paint.Style.FILL);
            p.setColor(down ? 0xFF0F172A : 0xFF1E293B);
            cv.drawRoundRect(r, rad, rad, p);
            p.setStyle(Paint.Style.STROKE);
            p.setStrokeWidth(m * 0.02f);
            p.setColor(0xFF475569);
            cv.drawRoundRect(r, rad, rad, p);
            p.setStyle(Paint.Style.FILL);

            JSONArray ps = pages();
            int n = ps.length();
            JSONObject pg = ps.optJSONObject(page);
            String name = pg == null ? "" : pg.optString("name", "");
            float cx = r.centerX();
            if (dir != 0) {
                // 2 マス式: 左 = ◀ 前のページ (下にページ名)、右 = ▶ 次のページ (下に位置の点)
                p.setColor(Color.WHITE);
                p.setTextSize(r.height() * 0.36f);
                drawLines(cv, dir < 0 ? "◀" : "▶", cx, r.top + r.height() * 0.38f);
                float cy = r.top + r.height() * 0.76f;
                if (dir < 0) {
                    p.setColor(0xFFCBD5E1);
                    p.setTextSize(fit(name, r.width() * 0.86f, r.height() * 0.16f));
                    drawLines(cv, name, cx, cy);
                } else if (autoActive) {
                    p.setColor(0xFF67E8F9);
                    p.setTextSize(fit("⚡ 自動切替", r.width() * 0.86f, r.height() * 0.13f));
                    drawLines(cv, "⚡ 自動切替", cx, cy);
                } else if (n <= 8) {
                    float dr = m * 0.028f, step = Math.min(m * 0.09f, r.width() * 0.8f / n);
                    float x0 = cx - step * (n - 1) / 2f;
                    for (int k = 0; k < n; k++) {
                        p.setColor(k == page ? Color.WHITE : 0xFF64748B);
                        cv.drawCircle(x0 + k * step, cy, k == page ? dr * 1.25f : dr, p);
                    }
                } else {
                    p.setColor(0xFFCBD5E1);
                    p.setTextSize(r.height() * 0.15f);
                    drawLines(cv, (page + 1) + " / " + n, cx, cy);
                }
                return;
            }
            p.setColor(Color.WHITE);
            p.setTextSize(fit(name, r.width() * 0.86f, r.height() * 0.19f));
            drawLines(cv, name, cx, r.top + r.height() * 0.30f);

            float cy = r.top + r.height() * 0.58f;
            if (n <= 8) {
                float dr = m * 0.032f, step = Math.min(m * 0.1f, r.width() * 0.8f / n);
                float x0 = cx - step * (n - 1) / 2f;
                for (int k = 0; k < n; k++) {
                    p.setColor(k == page ? Color.WHITE : 0xFF64748B);
                    cv.drawCircle(x0 + k * step, cy, k == page ? dr * 1.25f : dr, p);
                }
            } else {
                p.setColor(Color.WHITE);
                p.setTextSize(r.height() * 0.15f);
                drawLines(cv, (page + 1) + " / " + n, cx, cy);
            }
            String hint = autoActive ? "⚡ アプリで自動切替" : "◀ 長押し   タップ ▶";
            p.setColor(autoActive ? 0xFF67E8F9 : 0xFF94A3B8);
            p.setTextSize(fit(hint, r.width() * 0.9f, r.height() * 0.11f));
            drawLines(cv, hint, cx, r.top + r.height() * 0.82f);
        }

        // ================= タイマー ("action": { "type": "timer", "sec": 180, "sound": ... }) =================
        class TimerSt { long remaining, endAt; boolean running, done; }
        final HashMap<String, TimerSt> timers = new HashMap<String, TimerSt>();

        boolean isTimer(JSONObject b) {
            JSONObject a = b == null ? null : b.optJSONObject("action");
            return a != null && "timer".equals(a.optString("type"));
        }

        long timerTotal(JSONObject b) { return Math.max(1, b.optJSONObject("action").optInt("sec", 180)) * 1000L; }

        TimerSt timerOf(int pg, int i, JSONObject b) {
            String k = stateKey(pg, i);
            TimerSt t = timers.get(k);
            if (t == null) { t = new TimerSt(); t.remaining = timerTotal(b); timers.put(k, t); }
            return t;
        }

        void handleTimer(int i, JSONObject b, boolean reset) {
            TimerSt t = timerOf(page, i, b);
            long now = SystemClock.uptimeMillis();
            if (reset || t.done) { t.running = false; t.done = false; t.remaining = timerTotal(b); }
            else if (t.running) { t.remaining = Math.max(0, t.endAt - now); t.running = false; }
            else { t.endAt = now + t.remaining; t.running = true; ui.removeCallbacks(timerTick); ui.post(timerTick); }
            invalidate();
        }

        // 動いているタイマーを 0.25 秒ごとに確認 (表示していないページのタイマーも数える)
        final Runnable timerTick = new Runnable() {
            public void run() {
                long now = SystemClock.uptimeMillis();
                boolean any = false;
                for (Map.Entry<String, TimerSt> e : timers.entrySet()) {
                    TimerSt t = e.getValue();
                    if (!t.running) continue;
                    if (now >= t.endAt) { t.running = false; t.done = true; t.remaining = 0; timerDone(e.getKey()); }
                    else any = true;
                }
                invalidate();
                if (any) ui.postDelayed(this, 250);
            }
        };

        void timerDone(String key) {
            wake();
            performHapticFeedback(HapticFeedbackConstants.LONG_PRESS);
            // 今のプロファイルのタイマーなら PC で終了の音を鳴らす
            // キー = プロファイル/ページ[@フォルダの位置]:番号
            String prefix = profPrefix();
            if (!key.startsWith(prefix)) return;
            String rest = key.substring(prefix.length());
            if (rest.contains("/")) return;   // 別のプロファイルのタイマー
            int colon = rest.lastIndexOf(':');
            String left = rest.substring(0, colon), idx = rest.substring(colon + 1);
            int at = left.indexOf('@');
            String pg = at < 0 ? left : left.substring(0, at), path = at < 0 ? "" : left.substring(at + 1);
            if (out != null) send("TIMER " + pg + " " + idx + (path.isEmpty() ? "" : " " + path));
        }

        void drawTimer(Canvas cv, int i, JSONObject b, String label, float m, float rad) {
            if (label == null) label = "";
            TimerSt t = timerOf(page, i, b);
            long now = SystemClock.uptimeMillis(), total = timerTotal(b);
            long rem = t.running ? Math.max(0, t.endAt - now) : t.remaining;
            if (t.done) {
                // 終了: 赤く点滅
                if ((now / 500) % 2 == 0) { p.setStyle(Paint.Style.FILL); p.setColor(0xFFDC2626); cv.drawRoundRect(r, rad, rad, p); }
                postInvalidateDelayed(500);
            }
            long s = (rem + 999) / 1000;
            String main = s >= 3600 ? String.format("%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60) : String.format("%d:%02d", s / 60, s % 60);
            String sub = t.done ? "終了（タップで戻す）" : t.running ? (label.isEmpty() ? "タイマー" : label)
                    : rem < total ? "一時停止中" : (label.isEmpty() ? "タップで開始" : label);
            float cx = r.centerX();
            p.setStyle(Paint.Style.FILL);
            p.setTextAlign(Paint.Align.CENTER);
            p.setColor(t.running || t.done ? Color.WHITE : 0xFFD1D5DB);
            p.setFakeBoldText(true);
            p.setTextSize(fit(main, r.width() * 0.88f, r.height() * 0.34f));
            drawLines(cv, main, cx, r.top + r.height() * 0.42f);
            p.setFakeBoldText(false);
            p.setTextSize(fit(sub, r.width() * 0.9f, r.height() * 0.14f));
            drawLines(cv, sub, cx, r.top + r.height() * 0.70f);
            // 残りのバー
            float bx0 = r.left + m * 0.12f, bx1 = r.right - m * 0.12f, by = r.bottom - m * 0.13f, bh = m * 0.045f;
            p.setColor(0x55FFFFFF);
            cv.drawRoundRect(new RectF(bx0, by, bx1, by + bh), bh / 2, bh / 2, p);
            p.setColor(t.running ? 0xFF4ADE80 : 0xFF9CA3AF);
            cv.drawRoundRect(new RectF(bx0, by, bx0 + (bx1 - bx0) * Math.max(0.02f, (float) rem / total), by + bh), bh / 2, bh / 2, p);
        }

        // ================= ライブ表示 (時計 / 日付 / CPU / メモリ / 天気) =================
        JSONObject live;                  // PC から毎秒届く値
        long liveOffset;                  // PC の時刻 - 端末の時刻 (ms)
        int tzMin = TimeZone.getDefault().getOffset(System.currentTimeMillis()) / 60000;
        final String[] WEEK = { "日", "月", "火", "水", "木", "金", "土" };

        boolean sleeping;   // 消灯中 (黒い画面)

        // PC の時計での現在時刻 (端末の時計がずれていても PC に合わせる)
        Calendar pcNow() {
            Calendar c = Calendar.getInstance(TimeZone.getTimeZone("GMT"));
            c.setTimeInMillis(System.currentTimeMillis() + liveOffset + tzMin * 60000L);
            return c;
        }

        void setLive(String json) {
            try {
                live = new JSONObject(json);
                if (live.has("now")) liveOffset = live.optLong("now") - System.currentTimeMillis();
                if (live.has("tz")) tzMin = live.optInt("tz");
            } catch (JSONException ignored) { }
            invalidate();
        }

        // ---- 再生中の曲 ("live": "media") ----
        Bitmap mediaArt;
        String mediaArtId = "";
        final android.graphics.Path clip = new android.graphics.Path();
        final android.graphics.Rect src = new android.graphics.Rect();

        void setMediaArt(String id, String b64) {
            try {
                byte[] d = Base64.decode(b64, Base64.DEFAULT);
                mediaArt = BitmapFactory.decodeByteArray(d, 0, d.length);
                mediaArtId = id;
            } catch (Exception ignored) { }
            invalidate();
        }

        void drawMedia(Canvas cv, String label, float m, float rad) {
            JSONObject md = live == null ? null : live.optJSONObject("media");
            boolean has = md != null && !md.optString("title", "").isEmpty();
            boolean art = has && mediaArt != null && mediaArtId.equals(md.optString("art"));
            float cx = r.centerX();
            if (art) {
                // ジャケットをボタンいっぱいに (中央を正方形以外でも切り抜き) + 下を暗く
                cv.save();
                clip.reset(); clip.addRoundRect(r, rad, rad, android.graphics.Path.Direction.CW);
                cv.clipPath(clip);
                int bw = mediaArt.getWidth(), bh = mediaArt.getHeight();
                float k = Math.max(r.width() / bw, r.height() / bh);
                int sw = (int) (r.width() / k), sh = (int) (r.height() / k);
                src.set((bw - sw) / 2, (bh - sh) / 2, (bw - sw) / 2 + sw, (bh - sh) / 2 + sh);
                cv.drawBitmap(mediaArt, src, r, p);
                p.setShader(new android.graphics.LinearGradient(0, r.top + r.height() * 0.35f, 0, r.bottom, 0x00000000, 0xE6000000, android.graphics.Shader.TileMode.CLAMP));
                cv.drawRect(r, p);
                p.setShader(null);
                cv.restore();
            }
            p.setTextAlign(Paint.Align.CENTER);
            if (!has) {
                p.setColor(0xFF9CA3AF);
                p.setTextSize(r.height() * 0.32f);
                drawLines(cv, "♪", cx, r.top + r.height() * 0.45f);
                p.setTextSize(fit("再生なし", r.width() * 0.9f, r.height() * 0.14f));
                drawLines(cv, label != null && !label.isEmpty() ? label : "再生なし", cx, r.top + r.height() * 0.78f);
                return;
            }
            String title = md.optString("title"), artist = md.optString("artist", "");
            if (artist.isEmpty()) artist = md.optString("app", "");
            if (!art) {
                p.setColor(0x99FFFFFF);
                p.setTextSize(r.height() * 0.26f);
                drawLines(cv, "♪", cx, r.top + r.height() * 0.32f);
            }
            // 曲名 (長ければ縮める)・アーティスト
            p.setColor(Color.WHITE);
            p.setFakeBoldText(true);
            p.setTextSize(fit(ellipsize(title, 18), r.width() * 0.9f, r.height() * 0.15f));
            drawLines(cv, ellipsize(title, 18), cx, r.top + r.height() * 0.70f);
            p.setFakeBoldText(false);
            p.setColor(0xCCFFFFFF);
            p.setTextSize(fit(ellipsize(artist, 20), r.width() * 0.9f, r.height() * 0.11f));
            drawLines(cv, ellipsize(artist, 20), cx, r.top + r.height() * 0.86f);
            // 右上: 再生中 ▶ / 一時停止 ❚❚
            p.setColor(0xDDFFFFFF);
            p.setTextSize(m * 0.12f);
            cv.drawText(md.optBoolean("playing") ? "▶" : "❚❚", r.right - m * 0.12f, r.top + m * 0.17f, p);
        }

        // ---- クリップボード履歴 ("action": { "type": "clip", "n": 1 }) ----
        boolean isClip(JSONObject b) {
            JSONObject a = b == null ? null : b.optJSONObject("action");
            return a != null && "clip".equals(a.optString("type"));
        }

        // 幅に合わせて折り返し (最大 maxLines 行、はみ出しは …)
        String wrapClip(String s, float maxW, int maxLines) {
            StringBuilder out = new StringBuilder();
            int lines = 0, start = 0;
            s = s.replace("\r", "").replace("\t", " ");
            while (start < s.length() && lines < maxLines) {
                int nl = s.indexOf('\n', start);
                int end = nl < 0 ? s.length() : nl;
                int cut = start + p.breakText(s, start, end, true, maxW, null);
                if (cut <= start) cut = start + 1;
                boolean last = lines == maxLines - 1;
                String line = s.substring(start, cut);
                boolean more = cut < s.length();
                if (last && more) line = line.length() > 1 ? line.substring(0, line.length() - 1) + "…" : "…";
                if (lines > 0) out.append('\n');
                out.append(line);
                lines++;
                start = cut < end ? cut : end + 1;
            }
            return out.toString();
        }

        void drawClip(Canvas cv, JSONObject b, String label, float m) {
            JSONObject a = b.optJSONObject("action");
            int n = Math.max(1, a == null ? 1 : a.optInt("n", 1));
            JSONArray cl = live == null ? null : live.optJSONArray("clips");
            String text = cl != null && cl.length() >= n ? cl.optString(n - 1, "") : "";
            // 左上: 📋 番号 (またはラベル)
            p.setTextAlign(Paint.Align.LEFT);
            p.setColor(0xAAFFFFFF);
            p.setTextSize(m * 0.11f);
            String head = label != null && !label.isEmpty() ? label.replace("\n", " ") : "📋 " + n;
            cv.drawText(ellipsize(head, 12), r.left + m * 0.08f, r.top + m * 0.16f, p);
            float pad = m * 0.08f, top = r.top + m * 0.24f;
            if (text.isEmpty()) {
                p.setTextAlign(Paint.Align.CENTER);
                p.setColor(0x77FFFFFF);
                p.setTextSize(m * 0.12f);
                drawLines(cv, "（空）", r.centerX(), r.centerY() + m * 0.05f);
                return;
            }
            p.setColor(Color.WHITE);
            p.setTextSize(m * 0.12f);
            float lh = p.getFontSpacing();
            int maxLines = Math.max(1, (int) ((r.bottom - pad - top) / lh));
            String w = wrapClip(text, r.width() - pad * 2, maxLines);
            float y = top - p.ascent();
            for (String line : w.split("\n")) { cv.drawText(line, r.left + pad, y, p); y += lh; }
            p.setTextAlign(Paint.Align.CENTER);
        }

        String ellipsize(String s, int n) { return s.length() <= n ? s : s.substring(0, n - 1) + "…"; }

        // バイト/秒 → "850 KB/s" / "12.3 MB/s"
        String fmtRate(long b) {
            if (b < 1000 * 1024) return Math.round(b / 1024.0) + " KB/s";
            double mb = b / 1048576.0;
            return (mb < 100 ? String.format("%.1f", mb) : String.valueOf(Math.round(mb))) + " MB/s";
        }

        // バイト → "198 GB" / "45.2 GB" / "3.5 TB"
        String fmtSize(double b) {
            double gb = b / 1073741824.0;
            if (gb >= 1000) return String.format("%.1f TB", gb / 1024);
            return (gb < 100 ? String.format("%.1f", gb) : String.valueOf(Math.round(gb))) + " GB";
        }

        void drawLive(Canvas cv, String kind, JSONObject f, String label, float m) {
            Calendar c = Calendar.getInstance(TimeZone.getTimeZone("GMT"));
            c.setTimeInMillis(System.currentTimeMillis() + liveOffset + tzMin * 60000L);
            int mon = c.get(Calendar.MONTH) + 1, day = c.get(Calendar.DAY_OF_MONTH);
            String wd = WEEK[c.get(Calendar.DAY_OF_WEEK) - 1];
            String main = "--", sub = label == null ? "" : label;
            float frac = -1;
            if (kind.equals("clock")) {
                main = String.format("%d:%02d", c.get(Calendar.HOUR_OF_DAY), c.get(Calendar.MINUTE));
                if (sub.isEmpty()) sub = mon + "/" + day + " (" + wd + ")";
            } else if (kind.equals("date")) {
                main = mon + "/" + day;
                if (sub.isEmpty()) sub = wd + "曜日";
            } else if (kind.equals("cpu") || kind.equals("mem") || kind.equals("gpu")) {
                if (live != null && live.optInt(kind, -1) >= 0) { int v = live.optInt(kind); main = v + "%"; frac = v / 100f; }
                if (sub.isEmpty()) sub = kind.equals("cpu") ? "CPU" : kind.equals("gpu") ? "GPU" : "メモリ";
            } else if (kind.equals("net")) {
                // ネットワーク速度: ↓ 受信 / ↑ 送信
                JSONArray n = live == null ? null : live.optJSONArray("net");
                if (n != null && n.length() >= 2) main = "↓ " + fmtRate(n.optLong(0)) + "\n↑ " + fmtRate(n.optLong(1));
                if (sub.isEmpty()) sub = "ネット";
            } else if (kind.equals("disk")) {
                // ドライブの空き容量 (バー = 使っている割合)
                String drv = f.optString("liveDrive", "C");
                JSONObject d = live == null ? null : live.optJSONObject("disk");
                JSONArray x = d == null ? null : d.optJSONArray(drv);
                if (x != null && x.length() >= 2 && x.optDouble(1) > 0) {
                    double free = x.optDouble(0), total = x.optDouble(1);
                    main = fmtSize(free);
                    frac = (float) Math.max(0, Math.min(1, 1 - free / total));
                } else if (d != null) main = "なし";
                if (sub.isEmpty()) sub = drv + ": の空き";
            } else if (kind.equals("weather")) {
                JSONObject w = live == null ? null : live.optJSONObject("w");
                JSONObject x = w == null ? null : w.optJSONObject(f.optString("liveKey"));
                String place = f.optString("liveName", "");
                if (x != null) {
                    main = x.optString("icon", "") + " " + (x.isNull("t") ? "--" : x.optInt("t") + "°");
                    if (sub.isEmpty()) sub = place + " " + x.optString("text", "");
                } else {
                    main = "…";
                    if (sub.isEmpty()) sub = place;
                }
            }
            float cx = r.centerX();
            p.setTextAlign(Paint.Align.CENTER);
            p.setFakeBoldText(true);
            p.setTextSize(fit(main, r.width() * 0.88f, r.height() * (main.indexOf('\n') >= 0 ? 0.2f : 0.34f)));
            drawLines(cv, main, cx, r.top + r.height() * 0.42f);
            p.setFakeBoldText(false);
            int tc = p.getColor();
            p.setColor((tc & 0x00FFFFFF) | 0xCC000000);
            p.setTextSize(fit(sub, r.width() * 0.9f, r.height() * 0.15f));
            drawLines(cv, sub, cx, r.top + r.height() * (frac >= 0 ? 0.70f : 0.78f));
            if (frac >= 0) {
                // 使用率のバー (60% 未満 緑 / 85% 未満 黄 / それ以上 赤)
                float bx0 = r.left + m * 0.12f, bx1 = r.right - m * 0.12f, by = r.bottom - m * 0.13f, bh = m * 0.045f;
                p.setColor(0x55FFFFFF);
                cv.drawRoundRect(new RectF(bx0, by, bx1, by + bh), bh / 2, bh / 2, p);
                p.setColor(frac < 0.6f ? 0xFF4ADE80 : frac < 0.85f ? 0xFFFBBF24 : 0xFFF87171);
                cv.drawRoundRect(new RectF(bx0, by, bx0 + (bx1 - bx0) * Math.max(0.02f, frac), by + bh), bh / 2, bh / 2, p);
            }
        }

        // ================= YouTube リモコンページ ("type": "youtube") =================
        JSONObject yt;            // PC の拡張機能から届いた再生状態 (null = YouTube なし)
        long ytAt;                // 受信時刻 (再生位置を滑らかに進めるため)
        int candOff;              // 候補の表示開始位置
        final ArrayList<Hit> hits = new ArrayList<Hit>();
        int pressedHit = -1;
        final LinkedHashMap<String, Bitmap> thumbs = new LinkedHashMap<String, Bitmap>(64, 0.75f, true) {
            protected boolean removeEldestEntry(Map.Entry<String, Bitmap> e) { return size() > 150; }
        };

        boolean isYt() {
            JSONObject pg = pages().optJSONObject(page);
            return pg != null && "youtube".equals(pg.optString("type"));
        }

        // ================= トラックパッドページ ("type": "trackpad") → Trackpad.java =================
        Trackpad tp;
        Trackpad tpad() { if (tp == null) tp = new Trackpad(MainActivity.this, this); return tp; }
        boolean isTp() {
            JSONObject pg = pages().optJSONObject(page);
            return pg != null && "trackpad".equals(pg.optString("type"));
        }

        // ================= モニターページ ("type": "monitor") → Monitor.java =================
        Monitor mon;
        Monitor mon() { if (mon == null) mon = new Monitor(MainActivity.this, this); return mon; }
        boolean isMon() {
            JSONObject pg = pages().optJSONObject(page);
            return pg != null && "monitor".equals(pg.optString("type"));
        }

        void setYt(String json) {
            try {
                JSONObject o = new JSONObject(json);
                yt = o.length() == 0 ? null : o;
            } catch (JSONException e) { yt = null; }
            ytAt = SystemClock.uptimeMillis();
            if (isYt()) invalidate();
        }

        void putThumb(String id, String b64) {
            try {
                byte[] raw = Base64.decode(b64, Base64.DEFAULT);
                BitmapFactory.Options o = new BitmapFactory.Options();
                o.inSampleSize = 1;
                Bitmap bm = BitmapFactory.decodeByteArray(raw, 0, raw.length, o);
                if (bm != null) thumbs.put(id, bm);
            } catch (IllegalArgumentException ignored) { }
            if (isYt()) invalidate();
        }

        // 日本語でも折り返せるよう 1 文字単位で詰める。最終行は … で省略
        ArrayList<String> wrap(String s, float maxW, int maxLines) {
            ArrayList<String> out = new ArrayList<String>();
            int start = 0, n = s.length();
            while (start < n && out.size() < maxLines) {
                int cnt = Math.max(1, p.breakText(s, start, n, true, maxW, null));
                if (out.size() == maxLines - 1 && start + cnt < n) {
                    String tail = s.substring(start);
                    int c2 = p.breakText(tail, true, maxW - p.measureText("…"), null);
                    out.add(tail.substring(0, Math.max(0, c2)) + "…");
                    return out;
                }
                out.add(s.substring(start, start + cnt));
                start += cnt;
            }
            return out;
        }

        void drawLeft(Canvas cv, ArrayList<String> lines, float x, float top) {
            float lh = p.getTextSize() * 1.2f;
            for (int k = 0; k < lines.size(); k++) cv.drawText(lines.get(k), x, top - p.ascent() + k * lh, p);
        }

        void drawThumb(Canvas cv, String id, RectF dst) {
            Bitmap bm = id == null ? null : thumbs.get(id);
            p.setStyle(Paint.Style.FILL);
            p.setColor(0xFF0F1115);
            cv.drawRect(dst, p);
            if (bm != null) cv.drawBitmap(bm, null, dst, bp);
        }

        void addHit(RectF rr, String cmd) { hits.add(new Hit(new RectF(rr), cmd)); }

        // ---- 一覧の切り替え ----
        final String[] SRC_KEYS = { "next", "subs", "wl", "history", "search" };
        final String[] SRC_NAMES = { "次の候補", "登録チャンネル", "後で見る", "履歴", "🔍 検索" };
        String ytSource = "next";
        String ytQuery = "";

        void selectSource(String key) {
            candOff = 0;
            if (key.equals("search")) { askSearch(); return; }
            ytSource = key;
            if (!key.equals("next")) {
                if (out == null) { toast("PC に接続されていません"); return; }
                send("YT feed " + key);   // タブを押すたびに取り直す
            }
            invalidate();
        }

        // 検索ワードの入力 (端末のキーボードは英字のみ。ローマ字でも日本語の動画が見つかる)
        void askSearch() {
            final android.widget.EditText et = new android.widget.EditText(getContext());
            et.setSingleLine(true);
            et.setText(ytQuery);
            et.setSelectAllOnFocus(true);
            et.setHint("例: sakura miko");
            et.setImeOptions(android.view.inputmethod.EditorInfo.IME_ACTION_SEARCH);
            final android.app.AlertDialog dlg = new android.app.AlertDialog.Builder(getContext())
                    .setTitle("YouTube を検索")
                    .setView(et)
                    .setPositiveButton("検索", new android.content.DialogInterface.OnClickListener() {
                        public void onClick(android.content.DialogInterface d, int w) { runSearch(et.getText().toString()); }
                    })
                    .setNegativeButton("キャンセル", null)
                    .create();
            et.setOnEditorActionListener(new android.widget.TextView.OnEditorActionListener() {
                public boolean onEditorAction(android.widget.TextView v, int id, android.view.KeyEvent ev) {
                    runSearch(et.getText().toString());
                    dlg.dismiss();
                    return true;
                }
            });
            dlg.getWindow().setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_VISIBLE);
            dlg.show();
            et.requestFocus();
        }

        void runSearch(String q) {
            q = q.replace('\n', ' ').trim();
            if (q.isEmpty()) return;
            if (q.length() > 100) q = q.substring(0, 100);
            ytQuery = q;
            ytSource = "search";
            candOff = 0;
            if (out == null) toast("PC に接続されていません");
            else send("YT search " + q);
            hideUi();
            invalidate();
        }

        void drawYt(Canvas cv) {
            hits.clear();
            float W = getWidth(), H = getHeight(), pad = Math.min(W, H) * 0.014f;
            long now = SystemClock.uptimeMillis();
            boolean has = yt != null;
            boolean paused = !has || yt.optBoolean("paused", true);

            // ---- 下段: 操作ボタン (左下はページ切替) ----
            // 左下の ◀ ▶ はボタンのページと同じマスの大きさ (列数・行数から)。残りの幅に操作ボタン 7 つ
            layoutGrid();
            float gw = W / cols, ch = Math.min(H / rows, H * 0.24f), cy0 = H - ch, gm = Math.min(gw, ch), gap = gm * 0.06f, rad = gm * 0.14f;
            float m = gm, bx0 = 2 * gw, cw = (W - bx0) / 7f;
            for (int d = 0; d < 2; d++) {
                r.set(d * gw + gap, cy0 + gap, (d + 1) * gw - gap, H - gap);
                boolean dn = pressedHit == hits.size();
                addHit(r, d == 0 ? "NAVPREV" : "NAVNEXT");
                drawNav(cv, dn, gm, rad, d == 0 ? -1 : 1);
            }
            String[] cmds = { "prev", "seek -10", "toggle", "seek 10", "next", "vol -10", "vol 10" };
            String[] icons = { "⏮", "⏪", paused ? "▶" : "❚❚", "⏩", "⏭", "🔉", "🔊" };
            String[] labels = { "前へ", "-10秒", paused ? "再生" : "一時停止", "+10秒", "次へ", "音量 −", "音量 ＋" };
            for (int k = 0; k < 7; k++) {
                r.set(bx0 + k * cw + gap, cy0 + gap, bx0 + (k + 1) * cw - gap, H - gap);
                boolean down = pressedHit == hits.size();
                addHit(r, cmds[k]);
                if (down) r.inset(m * 0.03f, m * 0.03f);
                int col = k == 2 ? 0xFFDC2626 : 0xFF1F2937;
                p.setStyle(Paint.Style.FILL);
                p.setColor(down ? darken(col, 0.35f) : col);
                cv.drawRoundRect(r, rad, rad, p);
                p.setColor(Color.WHITE);
                p.setTextAlign(Paint.Align.CENTER);
                p.setTextSize(r.height() * 0.34f);
                drawLines(cv, icons[k], r.centerX(), r.top + r.height() * 0.40f);
                p.setTextSize(fit(labels[k], r.width() * 0.9f, r.height() * 0.15f));
                drawLines(cv, labels[k], r.centerX(), r.top + r.height() * 0.80f);
            }

            // ---- 上段: 再生中の動画 ----
            float th = H * 0.30f;
            if (!has) {
                p.setTextAlign(Paint.Align.CENTER);
                p.setColor(0xFF9CA3AF);
                p.setTextSize(Math.min(W, H) * 0.04f);
                drawLines(cv, "YouTube が見つかりません\nPC の Chrome で YouTube を開いてください\n（拡張機能「HA-006 Deck - YouTube リモコン」が必要です）", W / 2f, cy0 / 2f);
            } else {
                float tbh = th - 2 * pad, tbw = tbh * 16f / 9f;
                ir.set(pad, pad, pad + tbw, pad + tbh);
                drawThumb(cv, yt.optString("id", null), ir);
                float x0 = ir.right + pad * 2, tw = W - x0 - pad;
                p.setTextAlign(Paint.Align.LEFT);
                p.setColor(Color.WHITE);
                p.setFakeBoldText(true);
                p.setTextSize(th * 0.15f);
                drawLeft(cv, wrap(yt.optString("title", ""), tw, 2), x0, pad);
                p.setFakeBoldText(false);
                p.setColor(0xFF9CA3AF);
                p.setTextSize(th * 0.11f);
                String sub = yt.optString("channel", "")
                        + "   " + (yt.optBoolean("muted") ? "🔇 ミュート" : "🔊 " + yt.optInt("vol", 0) + "%")
                        + (yt.optBoolean("ad") ? "   ・広告再生中" : "");
                drawLeft(cv, wrap(sub, tw, 1), x0, pad + th * 0.40f);
                // 再生位置 (届いた値から経過時間ぶん進める)
                double d = yt.optDouble("d", 0), t = yt.optDouble("t", 0);
                if (!paused) t += (now - ytAt) / 1000.0;
                if (d > 0) t = Math.min(t, d);
                float by = th - pad - th * 0.10f, bh = th * 0.045f;
                p.setColor(0xFF374151);
                cv.drawRoundRect(new RectF(x0, by, W - pad, by + bh), bh / 2, bh / 2, p);
                if (d > 0) {
                    p.setColor(0xFFDC2626);
                    cv.drawRoundRect(new RectF(x0, by, x0 + (float) ((W - pad - x0) * t / d), by + bh), bh / 2, bh / 2, p);
                }
                p.setColor(0xFFD1D5DB);
                p.setTextSize(th * 0.11f);
                cv.drawText((paused ? "❚❚ " : "▶ ") + fmtTime(t) + (d > 0 ? " / " + fmtTime(d) : ""), x0, by - th * 0.05f, p);

                // ---- 中段の上: 一覧の切り替えタブ (次の候補 / 登録チャンネル / 後で見る / 履歴 / 検索) ----
                float tabH = H * 0.07f, tabW = W / SRC_KEYS.length;
                for (int k = 0; k < SRC_KEYS.length; k++) {
                    r.set(k * tabW + pad, th, (k + 1) * tabW - pad, th + tabH - pad / 2);
                    boolean on = SRC_KEYS[k].equals(ytSource), down = pressedHit == hits.size();
                    addHit(r, "SRC " + SRC_KEYS[k]);
                    p.setStyle(Paint.Style.FILL);
                    p.setColor(on ? 0xFFDC2626 : down ? 0xFF374151 : 0xFF1F2937);
                    cv.drawRoundRect(r, tabH * 0.3f, tabH * 0.3f, p);
                    String tl = SRC_NAMES[k] + (SRC_KEYS[k].equals("search") && on && !ytQuery.isEmpty() ? "：" + ytQuery : "");
                    p.setTextAlign(Paint.Align.CENTER);
                    p.setColor(Color.WHITE);
                    p.setTextSize(fit(tl, r.width() * 0.9f, r.height() * 0.5f));
                    drawLines(cv, tl, r.centerX(), r.centerY());
                }

                // ---- 中段: 選んだ一覧 (3 列 × 2 行、右端の ‹ › で送る) ----
                JSONArray cands;
                String empty;
                if (ytSource.equals("next")) {
                    cands = yt.optJSONArray("cands");
                    empty = "次の候補を読み込み中…";
                } else {
                    JSONObject fd = yt.optJSONObject("feed");
                    boolean mine = fd != null && ytSource.equals(fd.optString("kind")) && (!ytSource.equals("search") || ytQuery.equals(fd.optString("q")));
                    cands = mine ? fd.optJSONArray("items") : null;
                    empty = !mine || fd.optBoolean("loading") ? "読み込み中…" : fd.optString("error", "動画がありません");
                }
                int total = cands == null ? 0 : cands.length(), per = 6;
                if (candOff >= total) candOff = 0;
                float aw = total > per ? W * 0.05f : 0, gy0 = th + tabH, gh = cy0 - gy0;
                float cellW = (W - aw) / 3f, cellH = gh / 2f;
                if (total == 0) {
                    p.setTextAlign(Paint.Align.CENTER);
                    p.setColor(0xFF6B7280);
                    p.setTextSize(Math.min(cellH * 0.2f, H * 0.035f));
                    drawLines(cv, empty, W / 2f, gy0 + gh / 2f);
                }
                for (int k = 0; k < per && candOff + k < total; k++) {
                    JSONObject c = cands.optJSONObject(candOff + k);
                    if (c == null) continue;
                    float cx0 = (k % 3) * cellW, cy = gy0 + (k / 3) * cellH;
                    r.set(cx0 + pad, cy + pad, cx0 + cellW - pad, cy + cellH - pad);
                    boolean down = pressedHit == hits.size();
                    addHit(r, "open " + c.optString("id"));
                    p.setStyle(Paint.Style.FILL);
                    p.setColor(down ? 0xFF2A3140 : 0xFF161A22);
                    cv.drawRoundRect(r, m * 0.08f, m * 0.08f, p);
                    // サムネイルはカード幅の 45% までにして、タイトルの幅を確保
                    float iw = Math.min((r.height() - 2 * pad) * 16f / 9f, r.width() * 0.45f), ih = iw * 9f / 16f;
                    float iy = r.centerY() - ih / 2;
                    ir.set(r.left + pad, iy, r.left + pad + iw, iy + ih);
                    drawThumb(cv, c.optString("id"), ir);
                    float tx = ir.right + pad * 1.5f, tww = r.right - tx - pad;
                    p.setTextAlign(Paint.Align.LEFT);
                    p.setColor(Color.WHITE);
                    p.setTextSize(cellH * 0.13f);
                    drawLeft(cv, wrap(c.optString("title", ""), tww, 3), tx, r.top + pad);
                    p.setColor(0xFF9CA3AF);
                    p.setTextSize(cellH * 0.105f);
                    drawLeft(cv, wrap(c.optString("channel", ""), tww, 1), tx, r.bottom - pad - cellH * 0.14f);
                }
                if (aw > 0) {
                    String[] arrows = { "‹", "›" };
                    String[] acmd = { "CANDPREV", "CANDNEXT" };
                    for (int k = 0; k < 2; k++) {
                        r.set(W - aw + pad / 2, gy0 + k * cellH + pad, W - pad, gy0 + (k + 1) * cellH - pad);
                        boolean down = pressedHit == hits.size();
                        addHit(r, acmd[k]);
                        p.setColor(down ? 0xFF374151 : 0xFF1F2937);
                        cv.drawRoundRect(r, m * 0.06f, m * 0.06f, p);
                        p.setTextAlign(Paint.Align.CENTER);
                        p.setColor(Color.WHITE);
                        p.setTextSize(cellH * 0.3f);
                        drawLines(cv, arrows[k], r.centerX(), r.centerY());
                    }
                }
                if (!paused) postInvalidateDelayed(500);
            }
            p.setTextAlign(Paint.Align.CENTER);

            if (!connected) {
                p.setStyle(Paint.Style.FILL);
                p.setColor(0xCC000000);
                cv.drawRect(0, 0, W, m * 0.22f, p);
                p.setColor(0xFFF87171);
                p.setTextSize(m * 0.1f);
                drawLines(cv, "PC 未接続 — 再接続中…", W / 2f, m * 0.11f);
            }
        }

        boolean ytTouch(MotionEvent e) {
            float x = e.getX(), y = e.getY();
            switch (e.getActionMasked()) {
                case MotionEvent.ACTION_DOWN:
                    downX = x; downY = y; downT = SystemClock.uptimeMillis();
                    pressedHit = -1;
                    for (int k = 0; k < hits.size(); k++) if (hits.get(k).r.contains(x, y)) { pressedHit = k; break; }
                    if (pressedHit >= 0) performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY);
                    invalidate();
                    return true;
                case MotionEvent.ACTION_MOVE:
                    if (pressedHit >= 0 && !hits.get(pressedHit).r.contains(x, y)) { pressedHit = -1; invalidate(); }
                    return true;
                case MotionEvent.ACTION_UP: {
                    int k = pressedHit;
                    pressedHit = -1;
                    invalidate();
                    float dx = x - downX, dy = y - downY;
                    if (Math.abs(dx) > getWidth() / 6f && Math.abs(dx) > Math.abs(dy) * 1.5f) { turnPage(dx < 0 ? 1 : -1); return true; }
                    if (k < 0 || k >= hits.size() || !hits.get(k).r.contains(x, y)) return true;
                    String cmd = hits.get(k).cmd;
                    if (cmd.equals("NAVPREV")) turnPage(-1);
                    else if (cmd.equals("NAVNEXT")) turnPage(1);
                    else if (cmd.startsWith("SRC ")) selectSource(cmd.substring(4));
                    else if (cmd.equals("CANDNEXT")) { candOff += 6; invalidate(); }
                    else if (cmd.equals("CANDPREV")) { candOff = Math.max(0, candOff - 6); invalidate(); }
                    else if (out == null) toast("PC に接続されていません");
                    else {
                        send("YT " + cmd);
                        if (cmd.equals("toggle") && yt != null) {   // 反応を待たずに表示だけ先に切り替える
                            try { yt.put("t", yt.optDouble("t", 0) + (yt.optBoolean("paused", true) ? 0 : (SystemClock.uptimeMillis() - ytAt) / 1000.0)); yt.put("paused", !yt.optBoolean("paused", true)); ytAt = SystemClock.uptimeMillis(); } catch (JSONException ignored) { }
                        }
                        if (cmd.startsWith("open")) { candOff = 0; ytSource = "next"; }   // 開いたら、その動画の次の候補へ
                    }
                    return true;
                }
                case MotionEvent.ACTION_CANCEL:
                    pressedHit = -1;
                    invalidate();
                    return true;
            }
            return true;
        }

        // ---- Smart Profiles: PC の前面アプリに合わせた自動ページ切替 ----
        boolean autoActive;
        int homePage;

        void auto(int n) {
            if (isTp() || isMon()) return;   // トラックパッド・モニターで操作中はアプリを切り替えてもページを変えない
            int cnt = pages().length();
            if (n >= 0 && n < cnt) {
                if (!autoActive) { homePage = page; autoActive = true; }
                if (page != n) { page = n; pressed = -1; folderPath.clear(); }
            } else if (autoActive) {
                autoActive = false;          // アプリから離れたら元いたページへ戻る
                page = homePage < cnt ? homePage : 0;
                folderPath.clear();
                pressed = -1;
            }
            invalidate();
        }

        void goPage(int n) {
            if (n < 0 || n >= pages().length()) return;
            if (tp != null && isTp() && n != page) tp.reset();
            if (mon != null && isMon() && n != page) mon.stop();
            autoActive = false;
            page = n;
            folderPath.clear();
            pressed = -1;
            invalidate();
        }

        void turnPage(int d) {
            int n = pages().length();
            if (n < 2) return;
            if (tp != null && isTp()) tp.reset();   // 押したままのクリック・キーを離してから
            if (mon != null && isMon()) mon.stop();
            autoActive = false;   // 手動で切り替えたら、その場所に留まる
            page = ((page + d) % n + n) % n;
            folderPath.clear();
            pressed = -1;
            performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY);
            dotsUntil = SystemClock.uptimeMillis() + 1200;   // 何ページ目かを少しの間だけ表示
            postInvalidateDelayed(1250);
            invalidate();
        }

        float fit(String text, float maxW, float size) {
            p.setTextSize(size);
            float widest = 0;
            for (String l : text.split("\n")) widest = Math.max(widest, p.measureText(l));
            return widest > maxW ? size * maxW / widest : size;
        }

        void drawLines(Canvas cv, String text, float cx, float cy) {
            String[] lines = text.split("\n");
            float lh = p.getTextSize() * 1.15f;
            float y0 = cy - (lines.length - 1) * lh / 2f;
            float off = -(p.descent() + p.ascent()) / 2f;
            for (int k = 0; k < lines.length; k++) cv.drawText(lines[k], cx, y0 + k * lh + off, p);
        }

        void flash(int pg, int i, boolean ok) {
            if (pg != page) return;
            flashIdx = i;
            flashOk = ok;
            flashUntil = SystemClock.uptimeMillis() + 350;
            invalidate();
        }

        @Override
        public boolean onTouchEvent(MotionEvent e) {
            if (swAnim != null && e.getActionMasked() == MotionEvent.ACTION_DOWN) swAnim.end();   // 前のスワイプの動きを終わらせてから
            if (isMon()) return mon().onTouch(e);
            if (isTp()) return tpad().onTouch(e);
            if (isYt()) return ytTouch(e);
            switch (e.getActionMasked()) {
                case MotionEvent.ACTION_DOWN: {
                    downX = e.getX();
                    downY = e.getY();
                    downT = SystemClock.uptimeMillis();
                    int c = cellAt(downX, downY);
                    boolean isNav = isNavCell(c);
                    boolean isBack = inFolder() && c == 0;
                    pressed = (isNav || isBack || buttons().optJSONObject(c) != null) ? c : -1;
                    if (isBack) isNav = true;   // 「戻る」には長押しなどを付けない
                    if (pressed >= 0) performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY);
                    // 2回タップ: 1回目を離してから 0.3 秒以内に同じボタンを押したら 2回目 (Android 標準と同じ測り方)
                    secondTap = pendingTap >= 0 && pendingTap == c && SystemClock.uptimeMillis() - pendingAt < 300;
                    if (secondTap) removeCallbacks(tapRun);
                    // 長押しの動作があるボタン: 0.5 秒押し続けたら実行
                    holdFired = false;
                    removeCallbacks(holdRun);
                    JSONObject hb = isNav ? null : buttons().optJSONObject(c);
                    if (hb != null && (hb.optJSONObject("hold") != null || isTimer(hb))) { holdCell = c; postDelayed(holdRun, 500); }   // タイマーは長押しでリセット
                    // 音量スライダー: 上下にドラッグで音量 (タップはミュート切り替え)
                    volCell = -1; volDrag = false;
                    if (!isNav && isVol(hb)) {
                        int[] v = vols.get(addr(page, pathStr(), c));
                        if (v != null && v[0] >= 0) { volCell = c; volStart = v[0]; volKey = addr(page, pathStr(), c); volSentLv = -1; }
                    }
                    invalidate();
                    return true;
                }
                case MotionEvent.ACTION_MOVE: {
                    // 横に動かしたらスワイプ: ページが指に付いて動く
                    float mdx = e.getX() - downX, mdy = e.getY() - downY;
                    if (swiping) { swipeDx = mdx; invalidate(); return true; }
                    if (!volDrag && !holdFired && pages().length() > 1 && Math.abs(mdx) > getWidth() * 0.035f && Math.abs(mdx) > Math.abs(mdy) * 1.5f) {
                        startSwipe();
                        if (swiping) { swipeDx = mdx; invalidate(); return true; }
                    }
                }
                    if (volCell >= 0) {
                        float h = getHeight() / (float) rows, dy = downY - e.getY();
                        if (!volDrag && Math.abs(dy) > h * 0.12f) { volDrag = true; removeCallbacks(holdRun); secondTap = false; }
                        if (volDrag) {
                            // ボタンの高さ 1.2 個分で 0〜100%
                            int lv = Math.max(0, Math.min(100, Math.round(volStart + dy / (h * 1.2f) * 100)));
                            vols.put(volKey, new int[] { lv, 0 });
                            volHoldUntil = SystemClock.uptimeMillis() + 800;
                            sendVol(lv, lv == 0 || lv == 100);
                            pressed = volCell;
                            invalidate();
                            return true;
                        }
                    }
                    if (pressed >= 0 && cellAt(e.getX(), e.getY()) != pressed) { pressed = -1; removeCallbacks(holdRun); invalidate(); }
                    return true;
                case MotionEvent.ACTION_UP: {
                    removeCallbacks(holdRun);
                    if (swiping) { endSwipe(false); return true; }
                    if (volCell >= 0 && volDrag) {
                        int[] v = vols.get(volKey);
                        if (v != null) sendVol(v[0], true);
                        volHoldUntil = SystemClock.uptimeMillis() + 800;
                        volCell = -1; volDrag = false;
                        pressed = -1;
                        invalidate();
                        return true;
                    }
                    volCell = -1;
                    int i = pressed;
                    pressed = -1;
                    invalidate();
                    if (holdFired) return true;   // 長押しの動作をもう実行した
                    float dx = e.getX() - downX, dy = e.getY() - downY;
                    if (Math.abs(dx) > getWidth() / 6f && Math.abs(dx) > Math.abs(dy) * 1.5f) {
                        turnPage(dx < 0 ? 1 : -1);   // 左へスワイプ = 次のページ
                        return true;
                    }
                    if (i >= 0 && cellAt(e.getX(), e.getY()) == i) {
                        if (inFolder() && i == 0 && !isNavCell(i))
                            closeFolder();
                        else if (isNavCell(i))
                            turnPage(navDir(i, SystemClock.uptimeMillis() - downT));
                        else
                            tapped(i);
                    }
                    return true;
                }
                case MotionEvent.ACTION_CANCEL:
                    removeCallbacks(holdRun);
                    if (swiping) endSwipe(true);
                    volCell = -1; volDrag = false;
                    pressed = -1;
                    invalidate();
                    return true;
            }
            return true;
        }

        // ---- Key Logic: タップ / 2回タップ / 長押し ----
        int holdCell = -1;
        boolean holdFired;
        final Runnable holdRun = new Runnable() {
            public void run() {
                if (pressed != holdCell) return;
                holdFired = true;
                pendingTap = -1;
                secondTap = false;
                pressed = -1;
                performHapticFeedback(HapticFeedbackConstants.LONG_PRESS);
                invalidate();
                trigger(holdCell, "hold");
            }
        };
        int pendingTap = -1;      // 2回目のタップを待っているボタン
        long pendingAt;           // 1回目を離した時刻
        boolean secondTap;        // 今押しているのが 2回目のタップ
        final Runnable tapRun = new Runnable() {
            public void run() {
                int i = pendingTap;
                pendingTap = -1;
                if (i >= 0) trigger(i, "tap");
            }
        };

        void tapped(int i) {
            JSONObject b = buttons().optJSONObject(i);
            if (b == null) return;
            if (b.optJSONObject("double") == null) { trigger(i, "tap"); return; }
            // 2回タップの動作があるボタンは、少し待って 2回目が来たら 2回タップとして実行
            if (secondTap && pendingTap == i) {
                secondTap = false;
                pendingTap = -1;
                trigger(i, "double");
                return;
            }
            if (pendingTap >= 0) { removeCallbacks(tapRun); tapRun.run(); }   // 別のボタンの待ちは先に確定
            pendingTap = i;
            pendingAt = SystemClock.uptimeMillis();
            postDelayed(tapRun, 300);
        }

        void trigger(int i) { trigger(i, "tap"); }

        // ---- 押し間違い防止 ("confirm": true): 1回目で「もう一度タップ」、2秒以内にもう一度で実行 ----
        String armedKey;
        long armedUntil;

        boolean confirmFirst(int i, JSONObject b, String kind) {
            if (!kind.equals("tap") || !b.optBoolean("confirm")) return false;
            String k = addr(page, pathStr(), i);
            long now = SystemClock.uptimeMillis();
            if (k.equals(armedKey) && now < armedUntil) { armedKey = null; return false; }   // 2回目 → 実行
            armedKey = k;
            armedUntil = now + 2000;
            performHapticFeedback(HapticFeedbackConstants.LONG_PRESS);
            invalidate();
            postInvalidateDelayed(2050);
            return true;
        }

        void trigger(int i, String kind) {
            JSONObject b = buttons().optJSONObject(i);
            if (b == null) return;
            if (confirmFirst(i, b, kind)) return;
            // タイマー: タップ = 開始 / 一時停止、長押し = リセット (端末だけで数える)
            if (isTimer(b) && (kind.equals("tap") || (kind.equals("hold") && b.optJSONObject("hold") == null))) {
                handleTimer(i, b, kind.equals("hold"));
                return;
            }
            JSONObject a = kind.equals("tap") ? b.optJSONObject("action") : b.optJSONObject(kind);
            if (a == null || "none".equals(a.optString("type"))) return;   // 何もしない
            if ("folder".equals(a.optString("type"))) { openFolder(i); return; }   // フォルダを開く
            if ("page".equals(a.optString("type"))) {
                JSONArray ps = pages();
                Object target = a.opt("page");
                int np = -1;
                if (target instanceof Number) np = ((Number) target).intValue();
                else {
                    String name = String.valueOf(target);
                    for (int k = 0; k < ps.length(); k++) {
                        JSONObject pg = ps.optJSONObject(k);
                        if (pg != null && name.equals(pg.optString("name"))) np = k;
                    }
                }
                if (np >= 0 && np < ps.length()) { page = np; autoActive = false; folderPath.clear(); invalidate(); }
                else flash(page, i, false);
                return;
            }
            if (out == null) { flash(page, i, false); return; }
            String path = pathStr();
            send("PRESS " + page + " " + i + " " + stateOf(page, i) + " " + kind + (path.isEmpty() ? "" : " " + path));
        }
    }
}
