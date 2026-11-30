// YouTube タブ (content.js) から届いた状態を PC のデッキサーバーへ中継し、
// 端末から来た操作コマンドを受け取ってタブへ返す。
// 拡張機能のバックグラウンドから送るので、ページ側の CORS 制限を受けない。
// インストール/更新した時点ですでに開いている YouTube タブにも組み込む (再読み込み不要にする)
chrome.runtime.onInstalled.addListener(async () => {
  const tabs = await chrome.tabs.query({ url: "https://www.youtube.com/*" });
  for (const t of tabs) {
    chrome.scripting.executeScript({ target: { tabId: t.id }, files: ["content.js"] }).catch(() => {});
  }
});

chrome.runtime.onMessage.addListener((msg, sender, sendResponse) => {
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
