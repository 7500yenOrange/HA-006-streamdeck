// YouTube のページ内で動く: 再生状態と「次の候補」を読み取り、端末からの操作を実行する。
(() => {
  // 後から組み込まれた方 (拡張機能の更新時など) が引き継ぎ、古い方は止まる
  const gen = (window.__haDeckYtGen = (window.__haDeckYtGen || 0) + 1);
  const clean = (s) => (s || "").replace(/\s+/g, " ").trim();
  const textOf = (el) => (el ? clean(el.getAttribute("title") || el.textContent) : "");
  const urlId = (u) => { try { return new URL(u, location.href).searchParams.get("v"); } catch { return null; } };
  // YouTube Music の再生キュー (ページ本体のデータ)。background.js 経由で 2.5 秒ごとに取り直す
  let musicQ = { items: [], cur: null };
  let musicQAt = 0;
  function refreshMusicQueue() {
    if (Date.now() - musicQAt < 2500) return;
    musicQAt = Date.now();
    try {
      chrome.runtime.sendMessage({ type: "ytmQueue" }, (r) => {
        void chrome.runtime.lastError;
        if (r && Array.isArray(r.items)) musicQ = r;
      });
    } catch { /* ignore */ }
  }
  // 再生中の動画 ID: URL → (YouTube Music) プレーヤーの再生中の曲 → キューで選択中の曲 → プレーヤー内のリンク
  const currentId = () => {
    const v = new URLSearchParams(location.search).get("v");
    if (v || !isMusic) return v;
    refreshMusicQueue();
    if (musicQ.cur && !document.querySelector(".ad-showing")) return musicQ.cur;
    const sel = musicQ.items.find((it) => it.sel);
    if (sel && sel.id) return sel.id;
    const link = document.querySelector(".ytp-title-link");
    return link && !document.querySelector(".ad-showing") ? urlId(link.href) : null;
  };
  const video = () => document.querySelector("video.html5-main-video") || document.querySelector("video");
  const idOf = (a) => {
    try { return new URL(a.href, location.href).searchParams.get("v"); } catch { return null; }
  };
  const visible = (el) => !!el && el.offsetParent !== null;
  // YouTube Music (music.youtube.com) は画面の作りが違うので一部を切り替える
  var isMusic = location.hostname === "music.youtube.com";
  const musicBar = () => document.querySelector("ytmusic-player-bar");
  const queueItems = () => [...document.querySelectorAll("ytmusic-player-queue-item")];
  const queueId = (it) => { const m = (it.querySelector("img")?.src || "").match(/\/vi\/([\w-]{6,20})\//); return m ? m[1] : null; };
  const firstByline = (s) => clean(s).split(" • ")[0];
  // セレクタを順に試し、最初に文字が入っている要素の文字 (YouTube はクラス名をよく変えるため複数候補)
  const firstText = (root, selectors) => {
    for (const s of selectors) {
      for (const el of root.querySelectorAll(s)) { const t = textOf(el); if (t) return t; }
    }
    return "";
  };

  // ---- 次の候補 (プレイリスト → 関連動画 → ホーム等のページ上の動画) ----
  let cands = [];
  let candsAt = 0;
  function candidates() {
    if (Date.now() - candsAt < 2500) return cands;
    candsAt = Date.now();
    const out = [];
    const seen = new Set([currentId()]);
    const add = (id, title, channel) => {
      if (!id || seen.has(id) || !/^[\w-]{6,20}$/.test(id) || !title) return;
      seen.add(id);
      out.push({ id, title: title.slice(0, 120), channel: (channel || "").slice(0, 60) });
    };
    if (isMusic) {
      // YouTube Music: 再生キューの、今の曲より後ろ (ページ本体のデータを拡張機能経由で読む。前回の結果を使う)
      refreshMusicQueue();
      const items = musicQ.items;
      const cur = items.findIndex((it) => it.sel);
      for (const it of items.slice(cur + 1)) {
        add(it.id, clean(it.title), firstByline(it.by));
        if (out.length >= 30) break;
      }
      cands = out;
      return cands;
    }
    // プレイリスト再生中: 現在の動画より後ろの曲
    const items = [...document.querySelectorAll("ytd-playlist-panel-video-renderer")];
    const cur = items.findIndex((r) => r.hasAttribute("selected"));
    if (cur >= 0) {
      for (const r of items.slice(cur + 1)) {
        const a = r.querySelector('a[href*="watch?v="]');
        add(a && idOf(a), textOf(r.querySelector("#video-title")), textOf(r.querySelector("#byline")));
      }
    }
    // 自動再生で次に流れる動画 (プレイヤー内の「次の動画」)
    const up = document.querySelector("a.ytp-autonav-endscreen-link-container");
    if (up) add(idOf(up), textOf(document.querySelector(".ytp-autonav-endscreen-upnext-title")), textOf(document.querySelector(".ytp-autonav-endscreen-upnext-author")));
    // 関連動画 (画面幅により右側の列にも動画の下にも来る)。無ければページ全体 (ホーム・検索結果など)
    const root = document.querySelector("ytd-watch-next-secondary-results-renderer") || document;
    for (const a of root.querySelectorAll('a[href*="/watch?v="]')) {
      const id = idOf(a);
      if (!id || seen.has(id)) continue;
      if (a.closest("ytd-ad-slot-renderer, ytd-in-feed-ad-layout-renderer, #movie_player")) continue;
      const box = a.closest("yt-lockup-view-model, ytd-compact-video-renderer, ytd-rich-item-renderer, ytd-video-renderer, ytd-grid-video-renderer") || a;
      const title = firstText(box, ["h3", '[class*="ytLockupMetadataViewModelTitle"]', "#video-title", ".yt-lockup-metadata-view-model__title"]) ||
        clean(a.getAttribute("aria-label")) || clean(a.title);
      const channel = firstText(box, ['[class*="ytContentMetadataViewModelMetadataRow"]', ".yt-content-metadata-view-model__metadata-text", "ytd-channel-name #text", "#channel-name"]);
      add(id, title, channel);
      if (out.length >= 30) break;
    }
    cands = out;
    return cands;
  }

  // YouTube の音量スライダーの値 (プレイヤーの音量)。取れなければ video 要素の値
  function playerVolume(v) {
    const panel = document.querySelector(isMusic ? "ytmusic-player-bar #volume-slider[aria-valuenow]" : ".ytp-volume-panel[aria-valuenow]");
    if (panel) return Math.round(Number(panel.getAttribute("aria-valuenow")));
    return v ? Math.round(v.volume * 100) : 0;
  }

  function state() {
    const v = video();
    const bar = isMusic ? musicBar() : null;
    const title = bar ? textOf(bar.querySelector(".title")) :
      firstText(document, ["ytd-watch-metadata h1", "h1.ytd-watch-metadata", "#title h1"]) ||
      document.title.replace(/^\(\d+\) /, "").replace(/ - YouTube$/, "");
    const channel = bar ? firstByline(textOf(bar.querySelector(".byline"))) :
      firstText(document, ["#owner ytd-channel-name a", "ytd-watch-metadata ytd-channel-name a", "#owner #channel-name"]);
    return {
      id: currentId(),
      title,
      channel,
      t: v ? Math.round(v.currentTime * 10) / 10 : 0,
      d: v && isFinite(v.duration) ? Math.round(v.duration) : 0,
      paused: v ? v.paused : true,
      vol: playerVolume(v),
      muted: v ? v.muted : false,
      ad: !!document.querySelector(".ad-showing"),
      cands: candidates(),
      // 確認用 (うまく動かない時にサーバーの /api/yt/state で見る)
      dbg: isMusic ? { path: location.pathname, q: queueItems().length, qData: musicQ.items.length, qIds: musicQ.items.filter((x) => x.id).length, cur: musicQ.cur } : undefined,
      feed,
    };
  }

  function openVideo(id) {
    if (isMusic) {
      // YouTube Music: 再生キューにあればその曲の再生ボタン、無ければその曲のページへ
      const k = musicQ.items.findIndex((x) => x.id === id);   // キューのデータと画面の並びは同じ
      const it = k >= 0 ? queueItems()[k] : queueItems().find((x) => queueId(x) === id);
      const btn = it && (it.querySelector("ytmusic-play-button-renderer") || it.querySelector(".song-title"));
      if (btn) btn.click();
      else location.href = "/watch?v=" + id;
      return;
    }
    // ページ内リンクをクリックすると YouTube のまま (再読み込みなしで) 切り替わる
    const a = [...document.querySelectorAll(`a[href*="v=${id}"]`)].find(visible);
    if (a) a.click();
    else location.href = "/watch?v=" + id;
  }

  function clickOr(selector, fallback) {
    const b = document.querySelector(selector);
    if (visible(b) && b.getAttribute("aria-disabled") !== "true") b.click();
    else fallback();
  }

  // ---- 次の候補以外の一覧 (登録チャンネル / 後で見る / 履歴 / 検索) ----
  // YouTube のページを裏で読み込み、埋め込まれている ytInitialData から動画を取り出す (ログイン中の Cookie で取得)
  let feed = null; // { kind, q, items, loading, error }
  const FEED_URL = { subs: "/feed/subscriptions", wl: "/playlist?list=WL", history: "/feed/history" };

  function txt(t) {
    if (!t) return "";
    if (typeof t === "string") return t;
    if (t.simpleText) return t.simpleText;
    if (t.content) return t.content;
    if (Array.isArray(t.runs)) return t.runs.map((r) => r.text).join("");
    return "";
  }

  function collectVideos(root) {
    const out = [], seen = new Set();
    const add = (id, title, channel) => {
      if (!id || seen.has(id) || !/^[\w-]{6,20}$/.test(id) || !title) return;
      seen.add(id);
      out.push({ id, title: clean(title).slice(0, 120), channel: clean(channel).slice(0, 60) });
    };
    const walk = (o, depth) => {
      if (!o || typeof o !== "object" || depth > 60 || out.length >= 40) return;
      const r = o.videoRenderer || o.gridVideoRenderer || o.compactVideoRenderer || o.playlistVideoRenderer;
      if (r && r.videoId) {
        add(r.videoId, txt(r.title), txt(r.ownerText) || txt(r.shortBylineText) || txt(r.longBylineText));
      }
      const lk = o.lockupViewModel;
      if (lk && lk.contentId && (!lk.contentType || /VIDEO/.test(lk.contentType))) {
        const md = lk.metadata && lk.metadata.lockupMetadataViewModel;
        const rows = md && md.metadata && md.metadata.contentMetadataViewModel && md.metadata.contentMetadataViewModel.metadataRows;
        const ch = rows && rows[0] && rows[0].metadataParts && rows[0].metadataParts[0] && txt(rows[0].metadataParts[0].text);
        add(lk.contentId, md && txt(md.title), ch);
      }
      for (const k in o) { const x = o[k]; if (x && typeof x === "object") walk(x, depth + 1); }
    };
    walk(root, 0);
    return out;
  }

  async function loadFeed(kind, q) {
    feed = { kind, q: q || "", items: [], loading: true };
    try {
      const url = kind === "search" ? "/results?search_query=" + encodeURIComponent(q) : FEED_URL[kind];
      // YouTube Music からは通常の YouTube の一覧を拡張機能のバックグラウンド経由で読む (別サイトのため)
      const html = isMusic
        ? await new Promise((res, rej) => chrome.runtime.sendMessage({ type: "fetch", url: "https://www.youtube.com" + url }, (r) => {
            void chrome.runtime.lastError;
            r && r.text ? res(r.text) : rej(new Error((r && r.error) || "読み込めませんでした"));
          }))
        : await (await fetch(url, { credentials: "include" })).text();
      const m = html.match(/var ytInitialData = (\{.*?\});<\/script>/s) || html.match(/ytInitialData"?\]?\s*=\s*(\{.*?\});/s);
      if (!m) throw new Error("一覧を読み取れませんでした");
      const items = collectVideos(JSON.parse(m[1]));
      feed = { kind, q: q || "", items, loading: false, error: items.length ? "" : (kind === "wl" || kind === "history" || kind === "subs" ? "動画がありません（ログインが必要な場合があります）" : "見つかりませんでした") };
    } catch (e) {
      feed = { kind, q: q || "", items: [], loading: false, error: String(e.message || e) };
    }
  }

  function run(cmdLine) {
    const line = String(cmdLine);
    const sp = line.indexOf(" ");
    const cmd = sp < 0 ? line : line.slice(0, sp);
    const arg = sp < 0 ? "" : line.slice(sp + 1);
    const v = video();
    switch (cmd) {
      case "feed":
        if (FEED_URL[arg]) loadFeed(arg);
        return;
      case "search":
        if (arg.trim()) loadFeed("search", arg.trim().slice(0, 100));
        return;
      case "toggle":
        if (v) v.paused ? v.play() : v.pause();
        break;
      case "seek":
        if (v) v.currentTime = Math.max(0, Math.min(v.duration || 1e9, v.currentTime + Number(arg)));
        break;
      case "next":
        clickOr(isMusic ? "ytmusic-player-bar .next-button" : ".ytp-next-button", () => cands[0] && openVideo(cands[0].id));
        break;
      case "prev": {
        // 押した瞬間の再生位置 (サーバーが付ける) が 5 秒を過ぎていれば頭へ、それ以前なら前の動画へ
        const pressedAt = arg !== undefined && arg !== "" && !isNaN(Number(arg)) ? Number(arg) : (v ? v.currentTime : 0);
        if (v && pressedAt > 5) { v.currentTime = 0; break; }
        if (isMusic) {
          // YouTube Music の「前へ」は 3 秒を過ぎていると頭に戻るだけなので、頭に戻してから押す
          if (v) v.currentTime = 0;
          clickOr("ytmusic-player-bar .previous-button", () => history.back());
          break;
        }
        // プレイリスト/ミックス: 一覧のひとつ前の曲を直接開く (YouTube の前ボタンは 3 秒を過ぎると頭に戻るだけ)
        const items = [...document.querySelectorAll("ytd-playlist-panel-video-renderer")];
        const cur = items.findIndex((r) => r.hasAttribute("selected"));
        const prevA = cur > 0 && items[cur - 1].querySelector('a[href*="watch?v="]');
        if (prevA) prevA.click();
        else history.back(); // 通常はひとつ前に見ていた動画へ
        break;
      }
      case "vol":
        // video 要素の音量は YouTube のスライダーとずれるので、プレイヤー自体の音量を変える (background 経由)
        chrome.runtime.sendMessage({ type: "vol", delta: Number(arg) }, () => void chrome.runtime.lastError);
        break;
      case "open":
        if (/^[\w-]{6,20}$/.test(arg)) openVideo(arg);
        break;
    }
    candsAt = 0; // 動画が変わったら候補を取り直す
  }

  function tick() {
    if (gen !== window.__haDeckYtGen) { clearInterval(timer); return; }
    if (!chrome.runtime || !chrome.runtime.id) return; // 拡張機能が再読み込みされた
    try {
      chrome.runtime.sendMessage({ type: "tick", state: state() }, (resp) => {
        void chrome.runtime.lastError;
        if (resp && Array.isArray(resp.cmds)) resp.cmds.forEach(run);
      });
    } catch { /* ignore */ }
  }
  const timer = setInterval(tick, 700);
})();
