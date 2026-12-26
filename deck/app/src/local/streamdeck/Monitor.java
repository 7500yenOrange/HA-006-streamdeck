package local.streamdeck;

import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.Rect;
import android.graphics.RectF;
import android.os.SystemClock;
import android.view.HapticFeedbackConstants;
import android.view.MotionEvent;

import org.json.JSONObject;

import java.io.DataInputStream;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.net.Socket;

/**
 * モニターページ ("type": "monitor")。PC の画面 1 枚 (既定は仮想ディスプレイ → なければメイン以外) を映し、タッチで操作する。
 *  - 画面は別の接続 (127.0.0.1:8768、adb reverse) で JPEG を受け取る (server.ps1 の DeckScreen)
 *  - タップ = クリック、触れたまま動かす = ドラッグ、長押し = 右クリック、2 本指で上下 = スクロール
 *  - 左端の「‹›」つまみをタップすると ◀ ▶ (ページ切替) が出る
 * ページ設定: "display" (auto / 番号 / \\.\DISPLAYn)
 */
class Monitor {
    final MainActivity act;
    final MainActivity.DeckView v;
    final Paint p = new Paint(Paint.ANTI_ALIAS_FLAG);
    final Paint bp = new Paint(Paint.FILTER_BITMAP_FLAG);
    final RectF dst = new RectF(), handle = new RectF(), nav0 = new RectF(), nav1 = new RectF();
    final Rect src = new Rect();
    final float dens;

    volatile Bitmap frame;        // 表示中のコマ
    Bitmap spare;                 // 次のコマを読み込む方
    volatile boolean running;
    volatile Socket sock;
    volatile OutputStream out;
    volatile String status = "PC の画面を待っています…";
    Thread th;
    long navUntil;                // ◀ ▶ を出している間
    int frames; long fpsT; float fps;

    Monitor(MainActivity a, MainActivity.DeckView view) {
        act = a;
        v = view;
        dens = a.getResources().getDisplayMetrics().density;
        p.setTextAlign(Paint.Align.CENTER);
    }

    String displaySpec() {
        JSONObject pg = v.pages().optJSONObject(v.page);
        String s = pg == null ? "" : pg.optString("display", "auto").trim();
        return s.isEmpty() ? "auto" : s.replace(' ', '_');
    }

    // ---- 接続 (別スレッド): つながらなければ 1 秒ごとにやり直す ----
    void start() {
        if (running) return;
        running = true;
        final String spec = displaySpec();
        final int w = Math.max(1, v.getWidth()), h = Math.max(1, v.getHeight());
        th = new Thread(new Runnable() {
            public void run() {
                byte[] buf = new byte[256 * 1024];
                BitmapFactory.Options o = new BitmapFactory.Options();
                o.inMutable = true;
                while (running) {
                    Socket s = null;
                    try {
                        s = new Socket();
                        s.connect(new InetSocketAddress("127.0.0.1", 8768), 2000);
                        s.setTcpNoDelay(true);
                        s.setSoTimeout(10000);
                        sock = s;
                        out = s.getOutputStream();
                        out.write(("HELLO " + w + " " + h + " " + spec + "\n").getBytes("UTF-8"));
                        out.flush();
                        DataInputStream in = new DataInputStream(s.getInputStream());
                        status = "PC の画面を待っています…";
                        while (running) {
                            int len = in.readInt();
                            if (len <= 0 || len > 16 * 1024 * 1024) throw new java.io.IOException("bad frame " + len);
                            if (len > buf.length) buf = new byte[len];
                            in.readFully(buf, 0, len);
                            // 表示中ではない方のビットマップに読み込んで入れ替える (2 枚を交互に使い回す)
                            o.inBitmap = spare;
                            Bitmap b;
                            try { b = BitmapFactory.decodeByteArray(buf, 0, len, o); }
                            catch (IllegalArgumentException e) { o.inBitmap = null; b = BitmapFactory.decodeByteArray(buf, 0, len, o); }
                            if (b != null) {
                                spare = frame;
                                frame = b;
                                frames++;
                                long now = SystemClock.uptimeMillis();
                                if (now - fpsT > 1000) { fps = frames * 1000f / (now - fpsT); frames = 0; fpsT = now; }
                                v.postInvalidate();
                            }
                        }
                    } catch (Exception e) {
                        status = "PC の画面につながりません (サーバーを確認してください)";
                        v.postInvalidate();
                    } finally {
                        out = null;
                        sock = null;
                        try { if (s != null) s.close(); } catch (Exception ignored) { }
                    }
                    if (running) SystemClock.sleep(1000);
                }
            }
        });
        th.setDaemon(true);
        th.start();
    }

    void stop() {
        running = false;
        Socket s = sock;
        try { if (s != null) s.close(); } catch (Exception ignored) { }
        frame = null;
        spare = null;
        reset();
    }

    // タッチ → PC (接続スレッドとは別に、送信用スレッドで書く)
    final java.util.concurrent.ExecutorService tx = java.util.concurrent.Executors.newSingleThreadExecutor();
    void send(final String line) {
        tx.execute(new Runnable() {
            public void run() {
                OutputStream o = out;
                if (o == null) return;
                try { o.write((line + "\n").getBytes("UTF-8")); o.flush(); } catch (Exception ignored) { }
            }
        });
    }

    // ================= 描画 =================
    void draw(Canvas cv) {
        if (!running) start();
        float W = v.getWidth(), H = v.getHeight();
        cv.drawColor(0xFF000000);
        Bitmap b = frame;
        if (b != null && !b.isRecycled()) {
            float sc = Math.min(W / b.getWidth(), H / b.getHeight());
            float dw = b.getWidth() * sc, dh = b.getHeight() * sc;
            dst.set((W - dw) / 2f, (H - dh) / 2f, (W + dw) / 2f, (H + dh) / 2f);
            src.set(0, 0, b.getWidth(), b.getHeight());
            cv.drawBitmap(b, src, dst, bp);
        } else {
            dst.setEmpty();
            p.setColor(0xFF9CA3AF);
            p.setTextSize(H * 0.045f);
            cv.drawText(status, W / 2f, H / 2f, p);
            p.setTextSize(H * 0.032f);
            p.setColor(0xFF6B7280);
            cv.drawText("左端の ‹› をタップするとページを切り替えられます", W / 2f, H / 2f + H * 0.08f, p);
        }
        // 左端のつまみ
        float hw = 18 * dens, hh = 64 * dens;
        handle.set(0, H / 2f - hh / 2f, hw, H / 2f + hh / 2f);
        p.setStyle(Paint.Style.FILL);
        p.setColor(0x66374151);
        cv.drawRoundRect(handle, hw / 2f, hw / 2f, p);
        p.setColor(0xCCFFFFFF);
        p.setTextSize(hw * 0.9f);
        cv.drawText("‹›", handle.centerX(), handle.centerY() + hw * 0.3f, p);
        // ◀ ▶ (つまみを押した後 6 秒)
        long now = SystemClock.uptimeMillis();
        if (now < navUntil) {
            float u = Math.min(W / 8f, H / 5f), m = u * 0.06f;
            nav0.set(m, H - u + m, u - m, H - m);
            nav1.set(u + m, H - u + m, 2 * u - m, H - m);
            for (int k = 0; k < 2; k++) {
                RectF r = k == 0 ? nav0 : nav1;
                p.setColor(0xE61F2937);
                cv.drawRoundRect(r, u * 0.14f, u * 0.14f, p);
                p.setColor(0xFFFFFFFF);
                p.setTextSize(u * 0.36f);
                cv.drawText(k == 0 ? "◀" : "▶", r.centerX(), r.centerY() + u * 0.12f, p);
            }
            v.postInvalidateDelayed(navUntil - now + 20);
        } else { nav0.setEmpty(); nav1.setEmpty(); }
    }

    // ================= タッチ =================
    // 1 本指: 触れた所へカーソル → 動かしたらドラッグ (左ボタンを押したまま) / すぐ離したらクリック / 動かさず長押しで右クリック
    // 2 本指: 上下でスクロール
    float dx0, dy0, lastY2; long downT; boolean dragging, longDone, twoFinger, onUi;
    int lastNx, lastNy; long lastMoveSent;
    final Runnable longPress = new Runnable() {
        public void run() {
            if (dragging || twoFinger || longDone || onUi) return;
            longDone = true;
            send("TR " + lastNx + " " + lastNy);
            v.performHapticFeedback(HapticFeedbackConstants.LONG_PRESS);
        }
    };

    boolean toNorm(float x, float y) {
        if (dst.isEmpty()) return false;
        float fx = (x - dst.left) / dst.width(), fy = (y - dst.top) / dst.height();
        fx = Math.max(0, Math.min(1, fx)); fy = Math.max(0, Math.min(1, fy));
        lastNx = (int) (fx * 65535); lastNy = (int) (fy * 65535);
        return true;
    }

    void reset() {
        v.removeCallbacks(longPress);
        if (dragging) send("T u " + lastNx + " " + lastNy);
        dragging = false;
    }

    boolean onTouch(MotionEvent e) {
        float x = e.getX(), y = e.getY();
        long now = SystemClock.uptimeMillis();
        switch (e.getActionMasked()) {
            case MotionEvent.ACTION_DOWN: {
                dx0 = x; dy0 = y; downT = now; dragging = false; longDone = false; twoFinger = false;
                onUi = handle.contains(x, y) || nav0.contains(x, y) || nav1.contains(x, y);
                if (onUi) return true;
                if (toNorm(x, y)) send("T m " + lastNx + " " + lastNy);   // まずカーソルを指の所へ
                v.postDelayed(longPress, 550);
                return true;
            }
            case MotionEvent.ACTION_POINTER_DOWN:
                if (onUi) return true;
                v.removeCallbacks(longPress);
                if (dragging) { send("T u " + lastNx + " " + lastNy); dragging = false; }
                twoFinger = true;
                lastY2 = avgY(e);
                return true;
            case MotionEvent.ACTION_MOVE: {
                if (onUi) return true;
                if (twoFinger) {
                    if (e.getPointerCount() >= 2) {
                        float ay = avgY(e), d = ay - lastY2;
                        int step = (int) (24 * dens);
                        while (d >= step) { send("TW 120"); d -= step; lastY2 += step; }   // 指を下へ = 上へスクロール
                        while (d <= -step) { send("TW -120"); d += step; lastY2 -= step; }
                    }
                    return true;
                }
                if (longDone) return true;
                float slop = 10 * dens;
                if (!dragging && Math.hypot(x - dx0, y - dy0) > slop) {
                    v.removeCallbacks(longPress);
                    dragging = true;
                    int sx = lastNx, sy = lastNy;
                    if (toNorm(dx0, dy0)) send("T d " + lastNx + " " + lastNy);
                    lastNx = sx; lastNy = sy;
                }
                if (dragging && now - lastMoveSent >= 16 && toNorm(x, y)) { send("T m " + lastNx + " " + lastNy); lastMoveSent = now; }
                return true;
            }
            case MotionEvent.ACTION_UP: {
                v.removeCallbacks(longPress);
                if (onUi) {
                    if (handle.contains(x, y)) { navUntil = now + 6000; v.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY); v.invalidate(); }
                    else if (nav0.contains(x, y)) { navUntil = 0; v.turnPage(-1); }
                    else if (nav1.contains(x, y)) { navUntil = 0; v.turnPage(1); }
                    return true;
                }
                if (twoFinger || longDone) return true;
                if (toNorm(x, y)) {
                    if (dragging) send("T u " + lastNx + " " + lastNy);
                    else { send("T d " + lastNx + " " + lastNy); send("T u " + lastNx + " " + lastNy); }
                }
                dragging = false;
                return true;
            }
            case MotionEvent.ACTION_CANCEL:
                reset();
                return true;
        }
        return true;
    }

    float avgY(MotionEvent e) {
        float s = 0;
        int n = e.getPointerCount();
        for (int i = 0; i < n; i++) s += e.getY(i);
        return s / n;
    }
}
