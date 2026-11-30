// YouTube のページ内で動く: 再生状態と「次の候補」を読み取り、端末からの操作を実行する。
(() => {
  // 後から組み込まれた方 (拡張機能の更新時など) が引き継ぎ、古い方は止まる
  const gen = (window.__haDeckYtGen = (window.__haDeckYtGen || 0) + 1);
  const clean = (s) => (s || "").replace(/\s+/g, " ").trim();
  const textOf = (el) => (el ? clean(el.getAttribute("title") || el.textContent) : "");
  const currentId = () => new URLSearchParams(location.search).get("v");
  const video = () => document.querySelector("video.html5-main-video") || document.querySelector("video");
  const idOf = (a) => {
    try { return new URL(a.href, location.href).searchParams.get("v"); } catch { return null; }
  };
  const visible = (el) => !!el && el.offsetParent !== null;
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
    const panel = document.querySelector(".ytp-volume-panel[aria-valuenow]");
    if (panel) return Math.round(Number(panel.getAttribute("aria-valuenow")));
    return v ? Math.round(v.volume * 100) : 0;
  }

  function state() {
    const v = video();
    const title =
      firstText(document, ["ytd-watch-metadata h1", "h1.ytd-watch-metadata", "#title h1"]) ||
      document.title.replace(/^\(\d+\) /, "").replace(/ - YouTube$/, "");
    const channel = firstText(document, ["#owner ytd-channel-name a", "ytd-watch-metadata ytd-channel-name a", "#owner #channel-name"]);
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
    };
  }

  function openVideo(id) {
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

  function run(cmdLine) {
    const [cmd, arg] = String(cmdLine).split(" ");
    const v = video();
    switch (cmd) {
      case "toggle":
        if (v) v.paused ? v.play() : v.pause();
        break;
      case "seek":
        if (v) v.currentTime = Math.max(0, Math.min(v.duration || 1e9, v.currentTime + Number(arg)));
        break;
      case "next":
        clickOr(".ytp-next-button", () => cands[0] && openVideo(cands[0].id));
        break;
      case "prev": {
        // 押した瞬間の再生位置 (サーバーが付ける) が 5 秒を過ぎていれば頭へ、それ以前なら前の動画へ
        const pressedAt = arg !== undefined && arg !== "" && !isNaN(Number(arg)) ? Number(arg) : (v ? v.currentTime : 0);
        if (v && pressedAt > 5) { v.currentTime = 0; break; }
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
