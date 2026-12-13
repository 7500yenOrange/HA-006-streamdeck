package local.streamdeck;

import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.RectF;
import android.os.SystemClock;
import android.util.SparseArray;
import android.view.HapticFeedbackConstants;
import android.view.MotionEvent;

import org.json.JSONObject;

import java.util.ArrayList;
import java.util.HashMap;

/**
 * トラックパッドページ ("type": "trackpad")。
 *  - パッド: 1 本指で移動・タップでクリック・2 回タップして動かすか長押しでドラッグ
 *            2 本指でスクロール (惰性つき)・ピンチでズーム・タップで右クリック
 *            3 本指: 上 = タスクビュー / 下 = デスクトップ / 左右 = アプリ切替 (Alt+Tab)・タップで中クリック
 *            4 本指: 左右 = 仮想デスクトップ切替 / 上下は 3 本指と同じ・タップで通知センター
 *  - 下の段: ◀ ▶ ページ切替、⌨ キーボード、左クリック / 右クリック (押したまま別の指でドラッグも可)
 *  - キーボード: 12 キーのフリック入力 (かな / 英字 / 数字)。かなは PC の日本語入力にローマ字で打ち込むので、変換も PC で
 * PC へは "M dx dy" "MB l click" "MW 縦 横" "MZ 量" "KK キー" "KD/KUP キー" "KR ローマ字" "KU 文字" を送る (server.ps1)
 */
class Trackpad {
    final MainActivity act;
    final MainActivity.DeckView v;
    final Paint p = new Paint(Paint.ANTI_ALIAS_FLAG);
    final RectF pad = new RectF(), kb = new RectF(), t = new RectF();
    final RectF[] bar = new RectF[7];   // 0 ◀  1 ▶  2 ⌨  3 左クリック  4 右クリック  5 アプリ切替  6 タスクビュー
    boolean kbOn;
    int mode;                           // キーボード: 0 かな / 1 英字 / 2 数字
    float dens = 1f;

    Trackpad(MainActivity a, MainActivity.DeckView view) {
        act = a;
        v = view;
        for (int i = 0; i < bar.length; i++) bar[i] = new RectF();
        p.setTextAlign(Paint.Align.CENTER);
        dens = a.getResources().getDisplayMetrics().density;
    }

    // ページ設定の "speed" / "scroll" (倍率、既定 1)
    float opt(String k) {
        JSONObject pg = v.pages().optJSONObject(v.page);
        double d = pg == null ? 1 : pg.optDouble(k, 1);
        return (float) Math.max(0.2, Math.min(5, d));
    }

    void layout() {
        float W = v.getWidth(), H = v.getHeight();
        float barH = H * 0.16f, u = W / 8f, y = H - barH;
        bar[0].set(0, y, u, H);
        bar[1].set(u, y, 2 * u, H);
        bar[2].set(2 * u, y, 3 * u, H);
        bar[5].set(3 * u, y, 4 * u, H);
        bar[6].set(4 * u, y, 5 * u, H);
        bar[3].set(5 * u, y, 6.5f * u, H);
        bar[4].set(6.5f * u, y, W, H);
        float kw = W * (mode == 1 ? 0.72f : 0.56f);   // 英字 (QWERTY) はキーが多いので広く
        if (kbOn) { kb.set(0, 0, kw, y); pad.set(kw, 0, W, y); }
        else { kb.setEmpty(); pad.set(0, 0, W, y); }
        if (kbOn && mode == 1) layoutQwerty();
    }

    // ================= タッチ =================
    static class Ptr { int zone = -1, key = -1, dir; float x0, y0, x, y; long t0; boolean repeated; }
    // zone: 0 パッド / 1 下の段のボタン / 2 キーボード
    final SparseArray<Ptr> ptrs = new SparseArray<Ptr>();

    boolean onTouch(MotionEvent e) {
        layout();
        long now = e.getEventTime();
        switch (e.getActionMasked()) {
            case MotionEvent.ACTION_DOWN:
            case MotionEvent.ACTION_POINTER_DOWN: {
                int i = e.getActionIndex(), id = e.getPointerId(i);
                Ptr pt = new Ptr();
                pt.x0 = pt.x = e.getX(i); pt.y0 = pt.y = e.getY(i); pt.t0 = now;
                ptrs.put(id, pt);
                if (kbOn && kb.contains(pt.x, pt.y)) { pt.zone = 2; pt.key = keyAt(pt.x, pt.y); keyDown(pt); }
                else if (pad.contains(pt.x, pt.y)) { pt.zone = 0; padDown(id, pt, now); }
                else for (int k = 0; k < bar.length; k++) if (bar[k].contains(pt.x, pt.y)) { pt.zone = 1; pt.key = k; barDown(k); }
                break;
            }
            case MotionEvent.ACTION_MOVE: {
                boolean padMoved = false;
                for (int i = 0; i < e.getPointerCount(); i++) {
                    Ptr pt = ptrs.get(e.getPointerId(i));
                    if (pt == null) continue;
                    pt.x = e.getX(i); pt.y = e.getY(i);
                    if (pt.zone == 0) padMoved = true;
                    else if (pt.zone == 2) pt.dir = flickDir(pt);
                }
                if (padMoved) padMove(now);
                break;
            }
            case MotionEvent.ACTION_POINTER_UP:
            case MotionEvent.ACTION_UP: {
                int i = e.getActionIndex(), id = e.getPointerId(i);
                Ptr pt = ptrs.get(id);
                if (pt == null) break;
                pt.x = e.getX(i); pt.y = e.getY(i);
                ptrs.remove(id);
                if (pt.zone == 0) padUp(id, pt, now);
                else if (pt.zone == 1) barUp(pt);
                else if (pt.zone == 2) keyUp(pt);
                break;
            }
            case MotionEvent.ACTION_CANCEL:
                reset();
                break;
        }
        v.invalidate();
        return true;
    }

    // ページを離れる時など: 押したままのものを全部離す
    void reset() {
        v.removeCallbacks(holdRun); v.removeCallbacks(repeatRun); v.removeCallbacks(clickRun);
        stopInertia();
        for (int k = 0; k < ptrs.size(); k++) {
            Ptr pt = ptrs.valueAt(k);
            if (pt.zone == 1 && pt.key == 3) out("MB l up");
            if (pt.zone == 1 && pt.key == 4) out("MB r up");
        }
        ptrs.clear();
        padIds.clear();
        if (dragging) out("MB l up");
        if (altHeld) out("KUP alt");
        if (pendingClick) out("MB l click");
        dragging = altHeld = pendingClick = false;
    }

    void haptic(int kind) { v.performHapticFeedback(kind); }

    // PC へ送る (動作確認用に adb logcat -s DeckTP で見られる。カーソル移動は多いので出さない)
    void out(String s) {
        act.send(s);
        if (!s.startsWith("M ")) android.util.Log.d("DeckTP", s);
    }

    // ================= パッド =================
    final ArrayList<Integer> padIds = new ArrayList<Integer>();
    static final int G_NONE = 0, G_SCROLL = 2, G_PINCH = 3, G_SWIPE3 = 4, G_SWIPE4 = 5;
    int padMax, gMode, scrollAxis;      // scrollAxis: 0 両方 / 1 縦だけ / 2 横だけ
    boolean moved, dragging, altHeld, tapDragCand, pendingClick, swipeH, swipeFired;
    long seqT0, lastMoveT, lastTapUpT;
    float cx, cy, dist, refCx, refCy, refDist, phCx, phCy, phDist;
    float accX, accY, wAccV, wAccH, zAcc, swX, swY, velV, velH, lastTapX, lastTapY;
    String gLabel = "";
    long gLabelUntil;
    static final long TAP_WIN = 200;    // 1 回目のタップのクリックを待つ時間 (2 回目でドラッグ / ダブルクリック)

    void label(String s) { android.util.Log.d("DeckTP", "[" + s + "] fingers=" + padIds.size()); gLabel = s; gLabelUntil = SystemClock.uptimeMillis() + 900; v.postInvalidateDelayed(950); }

    void centroid() {
        float sx = 0, sy = 0;
        int n = 0;
        for (int id : padIds) { Ptr pt = ptrs.get(id); if (pt == null) continue; sx += pt.x; sy += pt.y; n++; }
        if (n == 0) return;
        cx = sx / n; cy = sy / n;
        dist = 0;
        if (n >= 2) {
            Ptr a = ptrs.get(padIds.get(0)), b = ptrs.get(padIds.get(1));
            if (a != null && b != null) dist = (float) Math.hypot(a.x - b.x, a.y - b.y);
        }
    }

    // 指の本数が変わった: 基準を取り直す (カーソルが飛ばないように)
    // この端末のパネルは操作中に指が一瞬抜けたり番号が付け替わったりするので、3 本指の移動量 (swX/swY) は消さずに続ける
    void resetRefs(long now) {
        centroid();
        refCx = phCx = cx; refCy = phCy = cy; refDist = phDist = dist;
        lastMoveT = now;
        lastChangeT = now;
    }
    long lastChangeT;   // 指の本数・番号が最後に変わった時刻 (直後は指の間隔が乱れるのでピンチを判定しない)

    // パッド右端の帯: 1 本指でなぞるとスクロール (2 本指を認識しにくいパネル向け)
    float stripLeft() { return pad.right - Math.max(56 * dens, pad.width() * 0.1f); }
    boolean edgeScroll;
    long lastDownT;

    void padDown(int id, Ptr pt, long now) {
        if (padIds.isEmpty()) {
            stopInertia();
            padMax = 0; gMode = G_NONE; moved = false; swipeFired = false; seqT0 = now;
            wAccV = wAccH = zAcc = swX = swY = 0;
            edgeScroll = pt.x >= stripLeft();
            tapDragCand = !edgeScroll && pendingClick && now - lastTapUpT < TAP_WIN + 50 && Math.hypot(pt.x - lastTapX, pt.y - lastTapY) < 70 * dens;
            if (tapDragCand) { v.removeCallbacks(clickRun); pendingClick = false; }
            else if (pendingClick) { v.removeCallbacks(clickRun); clickRun.run(); }
            v.removeCallbacks(holdRun);
            if (!edgeScroll) v.postDelayed(holdRun, 500);
        } else v.removeCallbacks(holdRun);
        lastDownT = now;
        padIds.add(id);
        padMax = Math.max(padMax, padIds.size());
        android.util.Log.d("DeckTP", "down fingers=" + padIds.size());
        resetRefs(now);
    }

    void padMove(long now) {
        int n = padIds.size();
        if (n == 0) return;
        centroid();
        float dx = cx - refCx, dy = cy - refCy, dt = Math.max(1, now - lastMoveT);
        refCx = cx; refCy = cy; lastMoveT = now;
        float ct = (float) Math.hypot(cx - phCx, cy - phCy);
        if (!moved && ct > 9 * dens) { moved = true; v.removeCallbacks(holdRun); }
        if (padMax == 1 && edgeScroll) {
            // 右端の帯: 1 本指で縦スクロール (向きは 2 本指と同じ)
            if (moved) {
                if (gMode != G_SCROLL) { gMode = G_SCROLL; scrollAxis = 1; label("スクロール"); }
                scroll(0, dy, dt);
            }
        } else if (padMax == 1) {
            if (moved && tapDragCand && !dragging) { dragging = true; out("MB l down"); label("ドラッグ"); }
            if (moved || dragging) moveCursor(dx, dy, dt);
        } else if (padMax >= 3 || gMode == G_SWIPE3 || gMode == G_SWIPE4) {
            // 一度 3 本以上になったら、途中で 2 本・1 本に減って見えても 3 本指の操作として続ける
            swX += dx; swY += dy;
            swipe(padMax);
        } else {
            // 2 本指: 1 本が一瞬抜けても (n = 1) スクロールは続ける。決めるのは 2 本そろってから少し待って
            //   2 本は一瞬しか見えず、すぐ 1 本に減った時も (パネルが近い指を 1 本にまとめる)、残りの指の動きでスクロールにする
            if (gMode == G_NONE && now - lastDownT > 60) {
                float dd = n == 2 && now - lastChangeT > 100 ? Math.abs(dist - phDist) : 0;
                if (dd > 40 * dens && dd > ct * 2f) { gMode = G_PINCH; label("ズーム"); refDist = dist; }
                else if (ct > 14 * dens) {
                    gMode = G_SCROLL;
                    float ax = Math.abs(cx - phCx), ay = Math.abs(cy - phCy);
                    scrollAxis = ay > ax * 1.6f ? 1 : ax > ay * 1.6f ? 2 : 0;
                    label("スクロール");
                }
            }
            if (gMode == G_SCROLL) scroll(scrollAxis == 1 ? 0 : dx, scrollAxis == 2 ? 0 : dy, dt);
            else if (gMode == G_PINCH && n == 2 && refDist > 1 && dist > 1) {
                if (now - lastChangeT > 100) zAcc += (float) (Math.log(dist / refDist) / Math.log(1.13));
                refDist = dist;
                while (zAcc >= 1) { out("MZ 120"); zAcc -= 1; }
                while (zAcc <= -1) { out("MZ -120"); zAcc += 1; }
            }
        }
    }

    void moveCursor(float dx, float dy, float dt) {
        float speed = (float) Math.hypot(dx, dy) / dt / dens;            // dp / ms
        // ゆっくりなら等倍 (細かく合わせやすい)、速く動かすほど最大 4 倍
        float gain = 1.0f * opt("speed") * (1f + Math.min(3f, Math.max(0f, speed - 0.3f) * 2f));
        accX += dx * gain; accY += dy * gain;
        int ix = (int) accX, iy = (int) accY;
        if (ix != 0 || iy != 0) { accX -= ix; accY -= iy; out("M " + ix + " " + iy); }
    }

    // 2 本指: 指と一緒に中身が動く向き (Windows のタッチパッドの既定と同じ)
    // ホイールは 1 目盛り (120) 単位で送る (細かい値だと動かないアプリが多い)。指 約 35px で 1 目盛り
    void scroll(float dx, float dy, float dt) {
        float k = 120f / 35f / dens * opt("scroll");
        wAccV += dy * k; wAccH += -dx * k;
        int a = (int) (wAccV / 120) * 120, b = (int) (wAccH / 120) * 120;
        if (a != 0 || b != 0) { wAccV -= a; wAccH -= b; out("MW " + a + " " + b); }
        velV = velV * 0.6f + dy / dt * 0.4f;
        velH = velH * 0.6f + dx / dt * 0.4f;
    }

    // 惰性スクロール: 指を払って離したら少しずつ遅くなりながら続く
    final Runnable inertiaRun = new Runnable() {
        public void run() {
            velV *= 0.93f; velH *= 0.93f;
            if (Math.abs(velV) < 0.04f * dens && Math.abs(velH) < 0.04f * dens) return;
            scroll(velH * 16, velV * 16, 16);
            v.postDelayed(this, 16);
        }
    };
    void stopInertia() { v.removeCallbacks(inertiaRun); velV = velH = 0; }

    void swipe(int n) {
        if (gMode != G_SWIPE3 && gMode != G_SWIPE4) {
            if (Math.hypot(swX, swY) < 60 * dens) return;
            gMode = n >= 4 ? G_SWIPE4 : G_SWIPE3;
            swipeH = Math.abs(swX) > Math.abs(swY);
            if (!swipeH) {
                if (swY < 0) { out("KK win+tab"); label("タスクビュー"); }
                else { out("KK win+d"); label("デスクトップ"); }
                swipeFired = true;
            } else if (gMode == G_SWIPE3) {
                out("KD alt"); altHeld = true;
                out(swX > 0 ? "KK tab" : "KK shift+tab");
                label("アプリ切替");
            } else {
                out(swX > 0 ? "KK ctrl+win+right" : "KK ctrl+win+left");
                label("デスクトップ切替");
            }
            swX = 0;
            haptic(HapticFeedbackConstants.VIRTUAL_KEY);
            return;
        }
        // 3 本指で左右: 普通に払えば 1 つ前のアプリへ。そのまま大きく動かし続けた時だけ次々に選ぶ (パッド幅の 3 割ごと)
        // 4 本指 (仮想デスクトップ) は 1 回の操作で 1 つだけ動く
        if (!swipeH || gMode != G_SWIPE3 || !altHeld) return;
        float step = Math.max(160 * dens, pad.width() * 0.3f);
        while (swX > step) { out("KK tab"); swX -= step; haptic(HapticFeedbackConstants.VIRTUAL_KEY); }
        while (swX < -step) { out("KK shift+tab"); swX += step; haptic(HapticFeedbackConstants.VIRTUAL_KEY); }
    }

    void padUp(int id, Ptr pt, long now) {
        padIds.remove(Integer.valueOf(id));
        if (!padIds.isEmpty()) { resetRefs(now); return; }
        v.removeCallbacks(holdRun);
        long dur = now - seqT0;
        if (dragging) { out("MB l up"); dragging = false; }
        else if (altHeld) { out("KUP alt"); altHeld = false; }
        else if (!moved && gMode == G_NONE && dur < 300) {
            if (padMax == 1) {
                if (tapDragCand) { out("MB l dbl"); lastTapUpT = 0; }   // 2 回タップ = ダブルクリック
                else { pendingClick = true; lastTapUpT = now; lastTapX = pt.x; lastTapY = pt.y; v.postDelayed(clickRun, TAP_WIN); }
            } else if (padMax == 2) { out("MB r click"); label("右クリック"); }
            else if (padMax == 3) { out("MB m click"); label("中クリック"); }
            else { out("KK win+a"); label("通知センター"); }
        } else if (gMode == G_SCROLL && now - lastMoveT < 60 && (Math.abs(velV) > 0.3f * dens || Math.abs(velH) > 0.3f * dens)) {
            v.removeCallbacks(inertiaRun);
            v.postDelayed(inertiaRun, 16);
        }
        tapDragCand = false;
        gMode = G_NONE;
    }

    final Runnable clickRun = new Runnable() {
        public void run() { if (pendingClick) { pendingClick = false; out("MB l click"); } }
    };

    // 1 本指で動かさずに長押し → ドラッグ開始 (離すまでボタンを押したまま)
    final Runnable holdRun = new Runnable() {
        public void run() {
            if (padIds.size() == 1 && padMax == 1 && !moved && !dragging) {
                dragging = true;
                out("MB l down");
                haptic(HapticFeedbackConstants.LONG_PRESS);
                label("ドラッグ");
                v.invalidate();
            }
        }
    };

    // ================= 下の段 =================
    void barDown(int k) {
        haptic(HapticFeedbackConstants.VIRTUAL_KEY);
        if (k == 3) out("MB l down");
        else if (k == 4) out("MB r down");
    }

    void barUp(Ptr pt) {
        int k = pt.key;
        if (k == 3) out("MB l up");
        else if (k == 4) out("MB r up");
        else if (!bar[k].contains(pt.x, pt.y)) return;
        else if (k == 0 || k == 1) { reset(); v.turnPage(k == 0 ? -1 : 1); }
        else if (k == 2) { kbOn = !kbOn; lastKana = lastAbc = null; }
        else if (k == 5) { out("KK alt+tab"); label("アプリ切替"); }   // 1 つ前のアプリへ (3 本指の左右の代わり)
        else if (k == 6) { out("KK win+tab"); label("タスクビュー"); }
    }

    // ================= フリック入力キーボード =================
    // 中央 3 列 × 4 段 (12 キー): { 中央, 左, 上, 右, 下 }
    static final String[][] KANA = {
            { "あ", "い", "う", "え", "お" }, { "か", "き", "く", "け", "こ" }, { "さ", "し", "す", "せ", "そ" },
            { "た", "ち", "つ", "て", "と" }, { "な", "に", "ぬ", "ね", "の" }, { "は", "ひ", "ふ", "へ", "ほ" },
            { "ま", "み", "む", "め", "も" }, { "や", "「", "ゆ", "」", "よ" }, { "ら", "り", "る", "れ", "ろ" },
            null, { "わ", "を", "ん", "ー", null }, { "、", "。", "？", "！", null } };
    static final String[][] NUM = {
            { "1", "+", "-", "*", "/" }, { "2", "=", "<", ">", "%" }, { "3", "(", ")", "[", "]" },
            { "4", "#", "$", "&", "^" }, { "5", ":", ";", "'", "\"" }, { "6", "~", "|", "\\", "`" },
            { "7", null, null, null, null }, { "8", null, null, null, null }, { "9", null, null, null, null },
            { "@", "_", "{", "}", null }, { "0", ".", ",", null, null }, { ".", ",", "?", "!", null } };
    // 左の列: 100 ← / 101 → / 102 かな・英字・数字の切替 / 103 取消 (Esc)、右の列: 200 ⌫ / 201 空白・変換 / 202 確定・改行 (2 段分)
    static final int K_LEFT = 100, K_RIGHT = 101, K_MODE = 102, K_ESC = 103, K_BS = 200, K_SPACE = 201, K_ENTER = 202;

    static final HashMap<String, String> ROMA = new HashMap<String, String>();
    static final String[] CYCLES = {
            "あぁ", "いぃ", "うぅゔ", "えぇ", "おぉ", "かが", "きぎ", "くぐ", "けげ", "こご", "さざ", "しじ", "すず", "せぜ", "そぞ",
            "ただ", "ちぢ", "つっづ", "てで", "とど", "はばぱ", "ひびぴ", "ふぶぷ", "へべぺ", "ほぼぽ", "やゃ", "ゆゅ", "よょ", "わゎ" };
    static {
        String[] rows = { "あいうえお", "かきくけこ", "がぎぐげご", "さしすせそ", "ざじずぜぞ", "たちつてと", "だぢづでど",
                "なにぬねの", "はひふへほ", "ばびぶべぼ", "ぱぴぷぺぽ", "まみむめも", "らりるれろ" };
        String[] cons = { "", "k", "g", "s", "z", "t", "d", "n", "h", "b", "p", "m", "r" };
        for (int i = 0; i < rows.length; i++)
            for (int j = 0; j < 5; j++) ROMA.put(rows[i].substring(j, j + 1), cons[i] + "aiueo".charAt(j));
        String[] extra = { "や", "ya", "ゆ", "yu", "よ", "yo", "わ", "wa", "を", "wo", "ん", "nn", "ー", "-",
                "ゃ", "lya", "ゅ", "lyu", "ょ", "lyo", "ぁ", "la", "ぃ", "li", "ぅ", "lu", "ぇ", "le", "ぉ", "lo",
                "っ", "ltu", "ゎ", "lwa", "ゔ", "vu", "、", ",", "。", ".", "？", "?", "！", "!", "「", "[", "」", "]" };
        for (int i = 0; i < extra.length; i += 2) ROMA.put(extra[i], extra[i + 1]);
    }

    String lastKana, lastAbc;   // ゛゜小 / a/A で直前の文字を変えるため

    String[][] layoutChars() { return mode == 0 ? KANA : NUM; }

    // ---- 英字: QWERTY 配列 (キー番号 300〜) ----
    static class QKey { final String lab, val, alt; final RectF r = new RectF(); QKey(String l, String v, String a) { lab = l; val = v; alt = a; } }
    final ArrayList<QKey> qkeys = new ArrayList<QKey>();
    boolean shift, caps;
    long shiftAt;
    static final int K_Q = 300;

    void layoutQwerty() {
        qkeys.clear();
        float w = kb.width() / 10f, h = kb.height() / 4f, x0 = kb.left, y0 = kb.top;
        String top = "qwertyuiop", nums = "1234567890";
        for (int i = 0; i < 10; i++) addQ(top.substring(i, i + 1), top.substring(i, i + 1), nums.substring(i, i + 1), x0 + i * w, y0, w, h);   // 上にはじくと数字
        String mid = "asdfghjkl", midAlt = "@#$&*-+()";
        for (int i = 0; i < 9; i++) addQ(mid.substring(i, i + 1), mid.substring(i, i + 1), midAlt.substring(i, i + 1), x0 + (i + 0.5f) * w, y0 + h, w, h);
        addQ("⇧", "SHIFT", null, x0, y0 + 2 * h, 1.5f * w, h);
        String low = "zxcvbnm", lowAlt = "_\"':;!?";
        for (int i = 0; i < 7; i++) addQ(low.substring(i, i + 1), low.substring(i, i + 1), lowAlt.substring(i, i + 1), x0 + (1.5f + i) * w, y0 + 2 * h, w, h);
        addQ("⌫", "BS", null, x0 + 8.5f * w, y0 + 2 * h, 1.5f * w, h);
        float y3 = y0 + 3 * h, x = x0;
        String[][] row = { { "ABC", "MODE", null, "1.5" }, { "←", "LEFT", null, "1" }, { ",", ",", "/", "1" }, { "空白", " ", null, "3" },
                { ".", ".", "~", "1" }, { "→", "RIGHT", null, "1" }, { "⏎", "ENTER", null, "1.5" } };
        for (String[] k : row) { float kw2 = Float.parseFloat(k[3]) * w; addQ(k[0], k[1], k[2], x, y3, kw2, h); x += kw2; }
    }

    void addQ(String lab, String val, String alt, float x, float y, float w, float h) {
        QKey k = new QKey(lab, val, alt);
        k.r.set(x, y, x + w, y + h);
        qkeys.add(k);
    }

    QKey qkey(int key) { int i = key - K_Q; return i >= 0 && i < qkeys.size() ? qkeys.get(i) : null; }

    static boolean isRepeatQ(QKey k) { return k != null && (k.val.equals("BS") || k.val.equals("LEFT") || k.val.equals("RIGHT")); }

    // QWERTY のキーを押した (上にはじいた時は数字・記号)
    void pressQ(QKey k, boolean up) {
        String v = k.val;
        if (v.equals("SHIFT")) {
            long now = SystemClock.uptimeMillis();
            if (caps) { caps = shift = false; }
            else if (shift && now - shiftAt < 350) caps = true;   // 2 回続けて押すと大文字固定
            else shift = !shift;
            shiftAt = now;
            return;
        }
        if (v.equals("MODE")) { funcKey(K_MODE); return; }
        if (v.equals("BS")) { funcKey(K_BS); return; }
        if (v.equals("LEFT")) { funcKey(K_LEFT); return; }
        if (v.equals("RIGHT")) { funcKey(K_RIGHT); return; }
        if (v.equals("ENTER")) { funcKey(K_ENTER); return; }
        String s = up && k.alt != null ? k.alt : v;
        if (!up && s.length() == 1 && Character.isLetter(s.charAt(0)) && (shift || caps)) s = s.toUpperCase();
        out("KU " + s);
        if (shift && !caps) shift = false;
    }

    float keyW() { return kb.width() / 5f; }
    float keyH() { return kb.height() / 4f; }

    int keyAt(float x, float y) {
        if (mode == 1) {
            for (int i = 0; i < qkeys.size(); i++) if (qkeys.get(i).r.contains(x, y)) return K_Q + i;
            return -1;
        }
        int c = (int) ((x - kb.left) / keyW()), r = (int) ((y - kb.top) / keyH());
        c = Math.max(0, Math.min(4, c)); r = Math.max(0, Math.min(3, r));
        if (c == 0) return K_LEFT + r;
        if (c == 4) return r >= 2 ? K_ENTER : K_BS + r;
        return r * 3 + (c - 1);
    }

    void keyRect(int key, RectF out) {
        float w = keyW(), h = keyH();
        int c, r, span = 1;
        if (key >= 200) { c = 4; r = key - 200; if (key == K_ENTER) span = 2; }
        else if (key >= 100) { c = 0; r = key - 100; }
        else { c = key % 3 + 1; r = key / 3; }
        out.set(kb.left + c * w, kb.top + r * h, kb.left + (c + 1) * w, kb.top + (r + span) * h);
    }

    int flickDir(Ptr pt) {
        if (pt.key < 0 || pt.key >= 100) return 0;
        float dx = pt.x - pt.x0, dy = pt.y - pt.y0;
        if (Math.hypot(dx, dy) < Math.min(keyW(), keyH()) * 0.3f) return 0;
        return Math.abs(dx) > Math.abs(dy) ? (dx < 0 ? 1 : 3) : (dy < 0 ? 2 : 4);
    }

    void keyDown(Ptr pt) {
        haptic(HapticFeedbackConstants.VIRTUAL_KEY);
        if (pt.key == K_BS || pt.key == K_LEFT || pt.key == K_RIGHT || isRepeatQ(qkey(pt.key))) { repeatPtr = pt; v.removeCallbacks(repeatRun); v.postDelayed(repeatRun, 450); }
    }

    Ptr repeatPtr;
    // ⌫ ← → は押し続けると繰り返す
    final Runnable repeatRun = new Runnable() {
        public void run() {
            Ptr pt = repeatPtr;
            if (pt == null || ptrs.indexOfValue(pt) < 0) return;
            pt.repeated = true;
            QKey q = qkey(pt.key);
            if (q != null) pressQ(q, false); else funcKey(pt.key);
            v.postDelayed(this, 70);
        }
    };

    void keyUp(Ptr pt) {
        if (pt == repeatPtr) { v.removeCallbacks(repeatRun); repeatPtr = null; }
        int key = pt.key;
        if (key < 0) return;
        if (key >= K_Q) {
            QKey q = qkey(key);
            if (q != null && !pt.repeated) pressQ(q, qUp(pt, q));
            return;
        }
        if (key >= 100) { if (!pt.repeated) funcKey(key); return; }
        String[] chars = layoutChars()[key];
        if (chars == null) { modifyLast(); return; }
        String s = chars[flickDir(pt)];
        if (s != null) typeChar(s);
    }

    void funcKey(int key) {
        lastKana = lastAbc = null;
        switch (key) {
            case K_LEFT: out("KK left"); break;
            case K_RIGHT: out("KK right"); break;
            case K_ESC: out("KK esc"); break;
            case K_MODE: mode = (mode + 1) % 3; break;
            case K_BS: out("KK backspace"); break;
            case K_SPACE: out("KK space"); break;
            case K_ENTER: out("KK enter"); break;
        }
    }

    void typeChar(String s) {
        if (mode == 0) {
            String r = ROMA.get(s);
            if (r == null) { out("KU " + s); lastKana = null; return; }
            out("KR " + r);
            lastKana = s;
        } else {
            out("KU " + s);
            lastAbc = s;
        }
    }

    // ゛゜小 (かな) / a/A (英字): 直前の文字を濁点・半濁点・小さい字・大文字に変える
    void modifyLast() {
        if (mode == 0 && lastKana != null) {
            for (String cyc : CYCLES) {
                int i = cyc.indexOf(lastKana);
                if (i < 0) continue;
                String n = cyc.substring((i + 1) % cyc.length(), (i + 1) % cyc.length() + 1);
                out("KK backspace");
                out("KR " + ROMA.get(n));
                lastKana = n;
                return;
            }
        }
    }

    // QWERTY のキーを上にはじいたか (数字・記号を入力)
    boolean qUp(Ptr pt, QKey q) { return q.alt != null && pt.y0 - pt.y > q.r.height() * 0.35f && Math.abs(pt.y0 - pt.y) > Math.abs(pt.x - pt.x0); }

    // ================= 描画 =================
    void text(Canvas cv, String s, float x, float y, float size, int color) {
        p.setTextSize(size);
        p.setColor(color);
        cv.drawText(s, x, y - (p.descent() + p.ascent()) / 2f, p);
    }

    float fitSize(String s, float maxW, float size) {
        p.setTextSize(size);
        float w = p.measureText(s);
        return w > maxW ? size * maxW / w : size;
    }

    void box(Canvas cv, RectF r, float inset, float rad, int fill, int stroke) {
        t.set(r);
        t.inset(inset, inset);
        p.setStyle(Paint.Style.FILL);
        p.setColor(fill);
        cv.drawRoundRect(t, rad, rad, p);
        if (stroke != 0) {
            p.setStyle(Paint.Style.STROKE);
            p.setStrokeWidth(Math.max(1, dens * 1.2f));
            p.setColor(stroke);
            cv.drawRoundRect(t, rad, rad, p);
            p.setStyle(Paint.Style.FILL);
        }
    }

    boolean barPressed(int k) {
        for (int i = 0; i < ptrs.size(); i++) { Ptr pt = ptrs.valueAt(i); if (pt.zone == 1 && pt.key == k) return true; }
        return false;
    }

    void draw(Canvas cv) {
        layout();
        float W = v.getWidth(), H = v.getHeight(), m = Math.min(W, H), g = m * 0.012f, rad = m * 0.03f;
        long now = SystemClock.uptimeMillis();

        // ---- パッド ----
        box(cv, pad, g, rad, 0xFF151922, 0xFF2A3242);
        // 右端のスクロール帯
        float sl = stripLeft();
        t.set(sl, pad.top + g * 2, pad.right - g * 2, pad.bottom - g * 2);
        p.setStyle(Paint.Style.FILL);
        p.setColor(edgeScroll && !padIds.isEmpty() ? 0xFF243049 : 0xFF1B2130);
        cv.drawRoundRect(t, rad * 0.7f, rad * 0.7f, p);
        float sw = t.width();
        text(cv, "▲", t.centerX(), t.top + sw * 0.5f, sw * 0.32f, 0xFF4B5567);
        text(cv, "▼", t.centerX(), t.bottom - sw * 0.5f, sw * 0.32f, 0xFF4B5567);
        String[] sv = { "ス", "ク", "ロ", "ー", "ル" };
        for (int i = 0; i < sv.length; i++) text(cv, sv[i], t.centerX(), t.centerY() + (i - 2) * sw * 0.42f, sw * 0.34f, 0xFF4B5567);
        float hx = (pad.left + sl) / 2f, hw = sl - pad.left;   // 説明はスクロール帯を除いた所に
        boolean touching = !padIds.isEmpty();
        if (!touching && !v.snapping) {
            float lh = Math.min(pad.height() * 0.07f, m * 0.042f);
            String[] hint = {
                    "1本指: 移動 ・ タップ = クリック ・ 長押し / 2回タップで動かす = ドラッグ",
                    "2本指 / 右端の帯を1本指: スクロール ・ ピンチ = ズーム ・ 2本指タップ = 右クリック",
                    "3本指: ↑ タスクビュー ・ ↓ デスクトップ ・ ←→ アプリ切替 ・ タップ = 中クリック",
                    "4本指: ←→ 仮想デスクトップ ・ タップ = 通知センター" };
            if (kbOn) hint = new String[] {   // キーボード表示中はパッドが狭いので短く
                    "1本指: 移動 ・ タップ = クリック", "長押しで動かす = ドラッグ", "2本指 / 右端: スクロール", "ピンチ = ズーム",
                    "2本指タップ = 右クリック", "3本指: ↑↓ 画面 ・ ←→ アプリ切替" };
            float sz = lh;
            for (String h : hint) sz = Math.min(sz, fitSize(h, hw * 0.9f, lh));   // 全部の行を同じ大きさに
            float y0 = pad.centerY() - sz * 1.7f * (hint.length - 1) / 2f;
            for (int i = 0; i < hint.length; i++) text(cv, hint[i], hx, y0 + i * sz * 1.7f, sz, 0xFF4B5567);
        }
        // 触れている指
        p.setStyle(Paint.Style.FILL);
        for (int id : padIds) {
            Ptr pt = ptrs.get(id);
            if (pt == null) continue;
            p.setColor(dragging ? 0x5560A5FA : 0x3394A3B8);
            cv.drawCircle(pt.x, pt.y, 30 * dens, p);
        }
        String lbl = dragging ? "ドラッグ中" : now < gLabelUntil ? gLabel : "";
        if (!lbl.isEmpty()) {
            float s = m * 0.045f;
            p.setTextSize(s);
            float w = p.measureText(lbl) + s * 1.4f;
            t.set(pad.centerX() - w / 2f, pad.top + g * 3, pad.centerX() + w / 2f, pad.top + g * 3 + s * 1.8f);
            p.setColor(dragging ? 0xCC1D4ED8 : 0xCC334155);
            cv.drawRoundRect(t, s, s, p);
            text(cv, lbl, t.centerX(), t.centerY(), s, 0xFFFFFFFF);
        }
        if (act.out == null) text(cv, "PC 未接続 — 再接続中…", pad.centerX(), pad.bottom - m * 0.06f, m * 0.04f, 0xFFF87171);

        // ---- キーボード ----
        if (kbOn) drawKb(cv, g, rad);

        // ---- 下の段 ----
        for (int k = 0; k < bar.length; k++) {
            boolean down = barPressed(k);
            if (k <= 1) {
                v.r.set(bar[k]);
                v.r.inset(g, g);
                float bm = Math.min(bar[k].width(), bar[k].height());
                v.drawNav(cv, down, bm, bm * 0.14f, k == 0 ? -1 : 1);
                continue;
            }
            int fill = k == 2 ? (kbOn ? 0xFF1D4ED8 : 0xFF1F2937) : 0xFF252B36;
            box(cv, bar[k], g, rad, down ? 0xFF3B4252 : fill, 0xFF3A4252);
            float sz = bar[k].height() * 0.26f;
            if (k == 2 || k >= 5) {
                String icon = k == 2 ? "⌨" : k == 5 ? "⇆" : "▦", name = k == 2 ? (kbOn ? "閉じる" : "キーボード") : k == 5 ? "アプリ切替" : "タスクビュー";
                text(cv, icon, bar[k].centerX(), bar[k].centerY() - sz * 0.45f, sz * 1.3f, 0xFFFFFFFF);
                text(cv, name, bar[k].centerX(), bar[k].centerY() + sz * 0.95f, fitSize("タスクビュー", bar[k].width() * 0.8f, sz * 0.62f), 0xFFCBD5E1);
            } else text(cv, k == 3 ? "左クリック" : "右クリック", bar[k].centerX(), bar[k].centerY(), fitSize("左クリック", bar[k].width() * 0.8f, sz * 0.8f), 0xFFE5E7EB);
        }
    }

    String keyLabel(int key) {
        switch (key) {
            case K_LEFT: return "←";
            case K_RIGHT: return "→";
            case K_ESC: return "取消";
            case K_MODE: return mode == 0 ? "かな" : mode == 1 ? "ABC" : "123";
            case K_BS: return "⌫";
            case K_SPACE: return mode == 0 ? "変換" : "空白";
            case K_ENTER: return "確定\n改行";
        }
        String[] c = layoutChars()[key];
        if (c == null) return mode == 0 ? "゛゜小" : "";
        return c[0];
    }

    void drawQwerty(Canvas cv, float g, float rad) {
        boolean upper = shift || caps;
        for (int i = 0; i < qkeys.size(); i++) {
            QKey k = qkeys.get(i);
            Ptr held = null;
            for (int j = 0; j < ptrs.size(); j++) { Ptr pt = ptrs.valueAt(j); if (pt.zone == 2 && pt.key == K_Q + i) held = pt; }
            boolean letter = k.val.length() == 1 && Character.isLetter(k.val.charAt(0));
            boolean fn = !letter && k.val.length() > 1;
            boolean flickUp = held != null && qUp(held, k);
            int fill = flickUp ? 0xFF2563EB : held != null ? 0xFF475569
                    : k.val.equals("SHIFT") && caps ? 0xFF1D4ED8 : k.val.equals("SHIFT") && shift ? 0xFF334E7A
                    : fn ? 0xFF1C222D : 0xFF2B3240;
            box(cv, k.r, g * 0.45f, rad * 0.55f, fill, 0);
            float h = k.r.height(), sz = Math.min(k.r.width(), h) * (letter ? 0.5f : 0.36f);
            String lab = flickUp ? k.alt : letter && upper ? k.lab.toUpperCase() : k.lab;
            int col = k.val.equals("MODE") ? 0xFF93C5FD : 0xFFFFFFFF;
            text(cv, lab, k.r.centerX(), k.val.equals("MODE") ? k.r.centerY() - h * 0.1f : k.r.centerY(), fitSize(lab, k.r.width() * 0.8f, sz), col);
            if (k.val.equals("MODE")) text(cv, "切替", k.r.centerX(), k.r.bottom - h * 0.2f, sz * 0.55f, 0xFF64748B);
            if (k.alt != null && !flickUp) text(cv, k.alt, k.r.right - k.r.width() * 0.2f, k.r.top + h * 0.2f, h * 0.15f, 0xFF7C8799);   // 上にはじくと入る字
            if (caps && k.val.equals("SHIFT")) { p.setColor(0xFF93C5FD); cv.drawRect(k.r.centerX() - sz * 0.5f, k.r.bottom - h * 0.2f, k.r.centerX() + sz * 0.5f, k.r.bottom - h * 0.2f + dens * 2, p); }
        }
    }

    void drawKb(Canvas cv, float g, float rad) {
        box(cv, kb, 0, 0, 0xFF0E1117, 0);
        if (mode == 1) { drawQwerty(cv, g, rad); return; }
        int[] keys = new int[19];
        int n = 0;
        for (int i = 0; i < 12; i++) keys[n++] = i;
        for (int r = 0; r < 4; r++) keys[n++] = K_LEFT + r;
        keys[n++] = K_BS; keys[n++] = K_SPACE; keys[n++] = K_ENTER;
        Ptr flick = null;
        for (int i = 0; i < ptrs.size(); i++) { Ptr pt = ptrs.valueAt(i); if (pt.zone == 2 && pt.key >= 0 && pt.key < 100) flick = pt; }
        String[][] L = layoutChars();
        RectF kr = new RectF();
        for (int key : keys) {
            keyRect(key, kr);
            boolean down = false;
            for (int i = 0; i < ptrs.size(); i++) { Ptr pt = ptrs.valueAt(i); if (pt.zone == 2 && pt.key == key) down = true; }
            boolean center = key < 100;
            box(cv, kr, g * 0.6f, rad * 0.7f, down ? 0xFF475569 : center ? 0xFF2B3240 : 0xFF1C222D, 0);
            String lb = keyLabel(key);
            float sz = Math.min(kr.width(), keyH()) * (center ? 0.4f : 0.27f);
            if (lb.contains("\n")) {
                String[] two = lb.split("\n");
                text(cv, two[0], kr.centerX(), kr.centerY() - sz * 0.62f, sz, 0xFFFFFFFF);
                text(cv, two[1], kr.centerX(), kr.centerY() + sz * 0.62f, sz, 0xFFFFFFFF);
            } else text(cv, lb, kr.centerX(), kr.centerY(), fitSize(lb, kr.width() * 0.8f, sz), key == K_MODE ? 0xFF93C5FD : 0xFFFFFFFF);
            if (key == K_MODE) text(cv, "切替", kr.centerX(), kr.bottom - keyH() * 0.18f, sz * 0.5f, 0xFF64748B);
            // フリックの候補を小さく表示
            if (center && L[key] != null) {
                String[] c = L[key];
                float s2 = sz * 0.36f, ox = kr.width() * 0.33f, oy = keyH() * 0.33f;
                if (c[1] != null) text(cv, c[1], kr.centerX() - ox, kr.centerY(), s2, 0xFF7C8799);
                if (c[2] != null) text(cv, c[2], kr.centerX(), kr.centerY() - oy, s2, 0xFF7C8799);
                if (c[3] != null) text(cv, c[3], kr.centerX() + ox, kr.centerY(), s2, 0xFF7C8799);
                if (c[4] != null) text(cv, c[4], kr.centerX(), kr.centerY() + oy, s2, 0xFF7C8799);
            }
        }
        // フリック中: 押したキーの周りに候補を大きく出し、選んでいる方向を青く
        if (flick != null && L[flick.key] != null) {
            String[] c = L[flick.key];
            keyRect(flick.key, kr);
            float w = kr.width(), h = keyH();
            float[][] off = { { 0, 0 }, { -w, 0 }, { 0, -h }, { w, 0 }, { 0, h } };
            for (int d = 0; d < 5; d++) {
                if (c[d] == null) continue;
                t.set(kr.left + off[d][0], kr.top + off[d][1], kr.right + off[d][0], kr.top + h + off[d][1]);
                RectF cell = new RectF(t);
                box(cv, cell, g * 0.3f, rad * 0.7f, d == flick.dir ? 0xFF2563EB : 0xF0334155, 0xFF64748B);
                text(cv, c[d], cell.centerX(), cell.centerY(), Math.min(w, h) * 0.45f, 0xFFFFFFFF);
            }
        }
    }
}
