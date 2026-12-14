import "./port-rpc.js";
import "./browser-media.js";

const media = globalThis.designerNotchMedia;
const host = "io.github.piggyfrog.designer_notch";
const menuID = "designer-notch-save";
const captureFiles = [
  "port-rpc.js", "browser-media.js", "protection.js", "capture-transfer.js",
  "vendor/mux-mp4.min.js", "hls.js", "dash.js", "content.js"
];
const hostUnavailable = "设计岛接收端未连接。请安装配套版本并注册接收端。";
const defaultTitle = "设计岛 · 网页收藏";
const dragTokenPattern = /^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/i;
const cropTickets = new Map();

function nativeConnection() {
  const port = chrome.runtime.connectNative(host);
  return { request: designerNotchPortRequest(port, hostUnavailable), close: () => port.disconnect() };
}

async function status(tabId, message, success) {
  await chrome.action.setBadgeText({ tabId, text: success ? "✓" : "!" });
  await chrome.action.setTitle({ tabId, title: message });
}

function installCapture(tabId, frameId = 0) {
  return chrome.scripting.executeScript({ target: { tabId, frameIds: [frameId] }, files: captureFiles });
}

chrome.runtime.onInstalled.addListener(({ reason }) => {
  chrome.contextMenus.removeAll(() => chrome.contextMenus.create({
    id: menuID, title: "保存到设计岛灵感库", contexts: ["image", "video"]
  }));
  if (reason === "update") {
    chrome.scripting.getRegisteredContentScripts().then(scripts => {
      const ids = scripts.map(script => script.id).filter(id => /^drag-[0-9a-f]+$/.test(id));
      if (ids.length) return chrome.scripting.unregisterContentScripts({ ids });
    }).catch(() => {});
  }
});

chrome.tabs.onUpdated.addListener((tabId, change) => {
  if (change.status !== "loading") return;
  chrome.action.setBadgeText({ tabId, text: "" }).catch(() => {});
  chrome.action.setTitle({ tabId, title: defaultTitle }).catch(() => {});
});

chrome.contextMenus.onClicked.addListener(async (info, tab) => {
  if (info.menuItemId !== menuID || tab?.id == null || !info.srcUrl) return;
  const frameId = info.frameId ?? 0;
  const kind = info.mediaType === "video" ? "video" : "image";
  const inFrame = await installCapture(tab.id, frameId).then(() => true, () => false);
  try {
    let reply;
    if (inFrame) {
      reply = await chrome.tabs.sendMessage(tab.id, { action: "saveMedia", kind, url: info.srcUrl }, { frameId });
      if (!reply?.ok) throw new Error(reply?.error || "收藏失败。");
    } else {
      const source = media.webURL(info.srcUrl);
      if (!source) throw new Error("此页面未提供可保存的素材文件。");
      const native = nativeConnection();
      try {
        reply = await native.request({
          op: "url", request: { kind, source, referer: media.webURL(info.frameUrl ?? info.pageUrl) }
        });
      } finally { native.close(); }
    }
    await status(tab.id, reply.warning || `已保存到设计岛 · ${reply.title}`, !reply.warning);
  } catch (error) {
    await status(tab.id, error.message, false).catch(() => {});
  }
});

function servePort(port, handler, onEnd = () => {}) {
  let busy = false;
  let ended = false;
  port.onDisconnect.addListener(() => { ended = true; onEnd(); });
  port.onMessage.addListener(async message => {
    if (ended || busy) return;
    busy = true;
    let reply;
    try { reply = await handler(message); }
    catch (error) { reply = { ok: false, error: error.message || "收藏失败。" }; }
    busy = false;
    if (!ended) port.postMessage(reply);
  });
}

function serveCapture(port, local = false) {
  const referer = local ? undefined : media.webURL(port.sender.url);
  let native;
  servePort(port, async message => {
    const op = message?.op;
    if (op === "awaitDrop") {
      if (local || native || typeof message.token !== "string" || !dragTokenPattern.test(message.token)) {
        throw new Error("无效的拖拽请求。");
      }
      native = nativeConnection();
      return native.request({ op, token: message.token });
    }
    if (!["begin", "beginTracks", "chunk", "finish", "url"].includes(op) || (local && op === "url")) {
      throw new Error("无效的收藏请求。");
    }
    native ??= nativeConnection();
    if (op === "chunk" || op === "finish") return native.request({ op, data: message.data });
    const request = message.request;
    if (!["image", "video"].includes(request?.kind) || ((local || op === "beginTracks") && request.kind !== "video")) {
      throw new Error("无效的素材类型。");
    }
    return native.request({
      op,
      request: {
        kind: request.kind,
        byteCount: request.byteCount,
        audioByteCount: op === "beginTracks" ? request.audioByteCount : undefined,
        mime: typeof request.mime === "string" ? request.mime.slice(0, 100) : undefined,
        title: typeof request.title === "string" ? request.title.slice(0, 180) : undefined,
        source: local ? undefined : media.webURL(request.source), referer
      }
    });
  }, () => native?.close());
}

function encode(bytes) {
  let binary = "";
  for (let index = 0; index < bytes.length; index += 8192) binary += String.fromCharCode(...bytes.subarray(index, index + 8192));
  return btoa(binary);
}

function servePinterest(port) {
  const controller = new AbortController();
  const limit = 100_000_000;
  let reader;
  let remainder = new Uint8Array();
  let received = 0;
  const timer = setTimeout(() => controller.abort(), 60000);
  servePort(port, async message => {
    if (message?.op === "read" && !reader) {
      const source = media.webURL(message.url);
      if (!media.pinImage(source)) {
        throw new Error("无法访问这张 Pinterest 图片。");
      }
      const response = await fetch(source, { credentials: "omit", redirect: "error", signal: controller.signal });
      const mime = response.headers.get("Content-Type")?.split(";")[0] || "";
      if (!response.ok || !response.body || !/^image\/(?:jpeg|png|gif|webp|avif)$/i.test(mime)) {
        throw new Error("图片文件不可用。");
      }
      if (Number(response.headers.get("Content-Length")) > limit) throw new Error("文件超过 100 MB。");
      reader = response.body.getReader();
      return { ok: true, mime };
    }
    if (message?.op !== "next" || !reader) throw new Error("无效的 Pinterest 导入请求。");
    if (!remainder.length) {
      const { done, value } = await reader.read();
      if (done) return { ok: true, done };
      received += value.byteLength;
      if (received > limit) { controller.abort(); throw new Error("文件超过 100 MB。"); }
      remainder = value;
    }
    const data = encode(remainder.subarray(0, 192 * 1024));
    remainder = remainder.subarray(192 * 1024);
    return { ok: true, data };
  }, () => { clearTimeout(timer); controller.abort(); });
}

chrome.runtime.onConnect.addListener(port => {
  if (port.name === "designer-notch.local-hls" && port.sender?.url === chrome.runtime.getURL("local-hls.html")) {
    serveCapture(port, true);
    return;
  }
  if (port.sender?.tab?.id == null) return;
  if (port.name === "designer-notch.capture") serveCapture(port);
  if (port.name === "designer-notch.pinterest" && media.pinterestPage(port.sender.url)) servePinterest(port);
});

async function control(message) {
  const { tabId, action } = message;
  const tab = await chrome.tabs.get(tabId);
  const address = media.webURL(tab.url);
  if (!address) throw new Error("当前页面无法使用网页收藏。");
  if (!["pick", "crop", "previewBatch", "saveBatch"].includes(action)) {
    throw new Error("无效的收藏操作。");
  }
  await installCapture(tabId);
  if (action === "crop") {
    cropTickets.set(tabId, { page: tab.url, expires: Date.now() + 25000 });
    setTimeout(() => {
      if ((cropTickets.get(tabId)?.expires ?? Infinity) <= Date.now()) cropTickets.delete(tabId);
    }, 25010);
  }
  let request = { action };
  if (action === "previewBatch") request = { action, pinterest: message.pinterest === true };
  if (action === "saveBatch") request = { action, token: message.token, ids: message.ids };
  return chrome.tabs.sendMessage(tabId, request, { frameId: 0 });
}

async function cropSelection(message, sender) {
  const tab = sender.tab;
  const ticket = cropTickets.get(tab?.id);
  if (!ticket || sender.frameId !== 0 || ticket.page !== sender.url || ticket.expires < Date.now()) {
    throw new Error("请从扩展菜单重新开启图片截图。");
  }
  cropTickets.delete(tab.id);
  const [active] = await chrome.tabs.query({ active: true, windowId: tab.windowId });
  if (active?.id !== tab.id) throw new Error("请在原网页中点选图片。");
  const { left, top, right, bottom, width, height } = message;
  if (![left, top, right, bottom, width, height].every(Number.isFinite)
      || left < 0 || top < 0 || right <= left || bottom <= top || right > width || bottom > height) {
    throw new Error("图片截图区域无效。");
  }
  const data = await chrome.tabs.captureVisibleTab(tab.windowId, { format: "png" });
  const [current] = await chrome.tabs.query({ active: true, windowId: tab.windowId });
  if (current?.id !== tab.id || current.url !== ticket.page) throw new Error("网页已切换，请重新点选。");
  const bitmap = await createImageBitmap(await (await fetch(data)).blob());
  const x = Math.round(left * bitmap.width / width);
  const y = Math.round(top * bitmap.height / height);
  const cropWidth = Math.round(right * bitmap.width / width) - x;
  const cropHeight = Math.round(bottom * bitmap.height / height) - y;
  if (!cropWidth || !cropHeight) { bitmap.close(); throw new Error("图片截图区域太小。"); }
  const canvas = new OffscreenCanvas(cropWidth, cropHeight);
  canvas.getContext("2d").drawImage(bitmap, x, y, cropWidth, cropHeight, 0, 0, cropWidth, cropHeight);
  bitmap.close();
  const blob = await canvas.convertToBlob({ type: "image/png" });
  const native = nativeConnection();
  try {
    await native.request({ op: "begin", request: { kind: "image", title: "网页图片截图",
      referer: media.webURL(sender.url), byteCount: blob.size, mime: blob.type } });
    for (let start = 0; start < blob.size; start += 192 * 1024) {
      const bytes = new Uint8Array(await blob.slice(start, start + 192 * 1024).arrayBuffer());
      await native.request({ op: "chunk", data: encode(bytes) });
    }
    return await native.request({ op: "finish" });
  } finally { native.close(); }
}

chrome.runtime.onMessage.addListener((message, sender, respond) => {
  const isPopup = sender.url === chrome.runtime.getURL("popup.html") && message?.scope === "designer-notch";
  const isCrop = message?.scope === "designer-notch-image-crop" && sender.tab?.id != null;
  if (!isPopup && !isCrop) return false;
  (isPopup ? control(message) : cropSelection(message, sender))
    .then(respond, error => respond({ ok: false, error: error.message || "收藏失败。" }));
  return true;
});
