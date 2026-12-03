// YouTube タブ (content.js) から届いた状態を PC のデッキサーバーへ中継し、
// 端末から来た操作コマンドを受け取ってタブへ返す。
// 拡張機能のバックグラウンドから送るので、ページ側の CORS 制限を受けない。
// インストール/更新した時点ですでに開いている YouTube タブにも組み込む (再読み込み不要にする)
chrome.runtime.onInstalled.addListener(async () => {
  const tabs = await chrome.tabs.query({ url: ["https://www.youtube.com/*", "https://music.youtube.com/*"] });
  for (const t of tabs) {
    chrome.scripting.executeScript({ target: { tabId: t.id }, files: ["content.js"] }).catch(() => {});
  }
});

chrome.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  if (msg && msg.type === "fetch" && sender.tab) {
    // YouTube Music のタブから: 通常の YouTube の一覧ページ (登録チャンネル・後で見る・履歴・検索) だけ読む
    const ok = /^https:\/\/www\.youtube\.com\/(feed\/(subscriptions|history)|playlist\?list=WL|results\?search_query=)/.test(String(msg.url));
    if (!ok) { sendResponse({ error: "許可されていない URL" }); return; }
    fetch(msg.url, { credentials: "include" })
      .then((r) => r.text())
      .then((text) => sendResponse({ text }))
      .catch((e) => sendResponse({ error: String(e) }));
    return true;
  }
  if (msg && msg.type === "ytmQueue" && sender.tab) {
    // YouTube Music: 再生キューと再生中の曲を、ページ本体のデータから読む (画面を閉じていても取れる)
    chrome.scripting
      .executeScript({
        target: { tabId: sender.tab.id },
        world: "MAIN",
        func: () => {
          const items = [...document.querySelectorAll("ytmusic-player-queue-item")].map((el) => {
            const d = el.data || {};
            const txt = (s) => (s || "").replace(/\s+/g, " ").trim();
            const runs = (t) => (t && t.runs ? t.runs.map((r) => r.text).join("") : "");
            return {
              id: d.videoId || null,
              sel: el.hasAttribute("selected"),
              title: txt(el.querySelector(".song-title")?.textContent) || runs(d.title),
              by: txt(el.querySelector(".byline")?.textContent) || runs(d.shortBylineText),
            };
          });
          const mp = document.getElementById("movie_player");
          let cur = null;
          try { cur = mp && mp.getVideoData ? mp.getVideoData().video_id : null; } catch (e) { }
          return { items, cur };
        },
      })
      .then((res) => sendResponse((res && res[0] && res[0].result) || { items: [] }))
      .catch((e) => sendResponse({ items: [], error: String(e) }));
    return true;
  }
  if (msg && msg.type === "vol" && sender.tab) {
    // ページ本体の YouTube プレイヤーの音量を変える (拡張機能のスクリプトからは直接触れないため MAIN で実行)
    chrome.scripting
      .executeScript({
        target: { tabId: sender.tab.id },
        world: "MAIN",
        args: [Number(msg.delta) || 0],
        func: (delta) => {
          const p = document.getElementById("movie_player");
          if (!p || !p.setVolume) return;
          if (p.isMuted && p.isMuted()) p.unMute();
          p.setVolume(Math.max(0, Math.min(100, p.getVolume() + delta)));
        },
      })
      .catch(() => {})
      .finally(() => sendResponse({}));
    return true;
  }
  if (!msg || msg.type !== "tick" || !sender.tab) return;
  fetch("http://localhost:8766/api/yt/tick", {
    method: "POST",
    headers: { "Content-Type": "application/json", "X-Deck": "1" },
    body: JSON.stringify({ tab: String(sender.tab.id), state: msg.state }),
  })
    .then((r) => r.json())
    .then((j) => sendResponse(j))
    .catch(() => sendResponse({ cmds: [] })); // サーバー停止中は何もしない
  return true; // 非同期で sendResponse する
});
