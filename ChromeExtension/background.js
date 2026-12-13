import "./port-rpc.js";

const host = "io.github.piggyfrog.designer_notch";
const menuID = "designer-notch-save";
const defaultTitle = "设计岛 · 开启或关闭本页拖拽收藏";
const hostUnavailable = "设计岛接收端未连接。请确认已安装支持 Chrome 收藏的版本并注册接收端。";

function httpURL(value) {
  if (typeof value !== "string" || value.length > 8192) return null;
  try {
    const url = new URL(value);
    return ["http:", "https:"].includes(url.protocol) && !url.username && !url.password ? url.href : null;
  } catch {
    return null;
  }
}

function nativeConnection() {
  const port = chrome.runtime.connectNative(host);
  return { request: designerNotchPortRequest(port, hostUnavailable), close: () => port.disconnect() };
}

async function status(tabId, message, success) {
  await chrome.action.setBadgeText({ tabId, text: success ? "✓" : "!" });
  await chrome.action.setTitle({ tabId, title: message });
}

function installCapture(tabId, frameId) {
  return chrome.scripting.executeScript({
    target: { tabId, frameIds: [frameId] },
    files: ["port-rpc.js", "content.js"]
  });
}

chrome.runtime.onInstalled.addListener(() => {
  chrome.contextMenus.removeAll(() => {
    chrome.contextMenus.create({
      id: menuID, title: "保存到设计岛", contexts: ["image", "video"]
    });
  });
});

chrome.action.onClicked.addListener(async tab => {
  if (tab.id == null) return;
  try {
    await installCapture(tab.id, 0);
    const state = await chrome.tabs.sendMessage(tab.id, { action: "toggleDrag" }, { frameId: 0 });
    await chrome.action.setBadgeText({ tabId: tab.id, text: state.enabled ? "ON" : "" });
    await chrome.action.setTitle({ tabId: tab.id, title: defaultTitle });
  } catch {
    await status(tab.id, "当前网页无法开启拖拽收藏。", false).catch(() => {});
  }
});

chrome.tabs.onUpdated.addListener((tabId, change) => {
  if (change.status === "loading") {
    chrome.action.setBadgeText({ tabId, text: "" }).catch(() => {});
    chrome.action.setTitle({ tabId, title: defaultTitle }).catch(() => {});
  }
});

chrome.contextMenus.onClicked.addListener(async (info, tab) => {
  if (info.menuItemId !== menuID || tab?.id == null || !info.srcUrl) return;
  const frameId = info.frameId ?? 0;
  const kind = info.mediaType === "video" ? "video" : "image";
  let connectedToPage = false;
  try {
    await installCapture(tab.id, frameId);
    connectedToPage = true;
  } catch {
    // A cross-origin frame may only expose the media URL through the native menu.
  }
  try {
    if (connectedToPage) {
      const reply = await chrome.tabs.sendMessage(tab.id, {
        action: "saveMedia", kind, url: info.srcUrl
      }, { frameId });
      if (!reply?.ok) throw new Error(reply?.error || "收藏失败。");
      await status(tab.id, `已保存到设计岛 · ${reply.title}`, true);
    } else {
      const source = httpURL(info.srcUrl);
      if (!source) throw new Error("此页面未提供可保存的素材文件。");
      const native = nativeConnection();
      try {
        const reply = await native.request({
          op: "url", request: { kind, source, referer: httpURL(info.frameUrl ?? info.pageUrl) }
        });
        await status(tab.id, `已保存到设计岛 · ${reply.title}`, true);
      } finally {
        native.close();
      }
    }
  } catch (error) {
    await status(tab.id, error.message, false).catch(() => {});
  }
});

chrome.runtime.onConnect.addListener(browserPort => {
  if (browserPort.name !== "designer-notch.capture" || browserPort.sender?.tab?.id == null) return;
  const referer = httpURL(browserPort.sender.url);
  let native = null;
  let busy = false;
  let ended = false;
  browserPort.onDisconnect.addListener(() => { ended = true; native?.close(); });
  browserPort.onMessage.addListener(async message => {
    if (ended || busy) return;
    busy = true;
    let reply;
    try {
      const op = message?.op;
      if (!["begin", "chunk", "finish", "url"].includes(op)) throw new Error("无效的收藏请求。");
      native ??= nativeConnection();
      const request = message.request;
      const isStart = op === "begin" || op === "url";
      if (isStart && !["image", "video"].includes(request?.kind)) throw new Error("无效的素材类型。");
      reply = await native.request(isStart ? {
        op,
        request: {
          kind: request.kind,
          byteCount: request.byteCount,
          mime: request.mime?.slice(0, 100),
          title: request.title?.slice(0, 180),
          source: httpURL(request.source),
          referer
        }
      } : { op, data: message.data });
    } catch (error) {
      reply = { ok: false, error: error.message || "收藏失败。" };
    } finally {
      busy = false;
    }
    if (!ended) browserPort.postMessage(reply);
  });
});
