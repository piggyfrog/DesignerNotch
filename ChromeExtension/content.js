(() => {
  if (globalThis.designerNotchCaptureInstalled) return;
  globalThis.designerNotchCaptureInstalled = true;

  const media = globalThis.designerNotchMedia;
  const maximumBytes = 100_000_000;
  const transfer = globalThis.designerNotchTransfer;
  const dragMarkers = new WeakMap();
  let pendingNotchDrop;
  let overlay;
  let notification;
  let toastTimer;
  let pickLayer;
  let batchPreview;
  let bulkRunning = false;
  let pickMode = "save";

  function mount() {
    if (overlay?.isConnected) return;
    overlay = document.createElement("div");
    const shadow = overlay.attachShadow({ mode: "closed" });
    const style = document.createElement("style");
    style.textContent = `
      :host { color-scheme: dark; position: fixed; inset: 0; pointer-events: none;
              z-index: 2147483647; font: 14px -apple-system, BlinkMacSystemFont, sans-serif; }
      [hidden] { display: none !important; }
      #pick { position: absolute; inset: 0; pointer-events: auto; cursor: default;
        border: 2px solid #a58eef; background: #66549b14; }
      #pick[data-mode="screenshot"] { cursor: url("data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAABgAAAAYCAYAAADgdz34AAAATUlEQVR4nGNgGAWkAGkR9f/4MKnqsFqAC6BbQIy6gbWA1CAiywKcCsnVNzwsICq5UUnfEAQ0D6LhkYroagFNiwp0MHRKU5pWOKMAGwAAkzHUANuP3y8AAAAASUVORK5CYII=") 12 12, crosshair; }
      #status { position: absolute; border-radius: 14px; color: #f1eef9;
        background: #211e2b; box-shadow: 0 4px 22px #0006;
        right: 24px; bottom: 24px; padding: 12px 16px; line-height: 1.45;
        max-width: min(320px, 76vw); overflow-wrap: anywhere; border: 1px solid #ffffff25; }
    `;
    notification = document.createElement("div");
    notification.id = "status";
    notification.hidden = true;
    notification.setAttribute("role", "status");
    pickLayer = document.createElement("div");
    pickLayer.id = "pick";
    pickLayer.hidden = true;
    pickLayer.addEventListener("click", event => {
      if (!event.isTrusted) return;
      event.preventDefault();
      event.stopImmediatePropagation();
      pickLayer.hidden = true;
      const selected = mediaAt(event.clientX, event.clientY);
      if (pickMode === "screenshot") {
        if (selected?.selection.kind === "image") void captureVisibleImage(selected.element);
        else toast("请点选屏幕上可见的图片区域。");
      } else if (selected) {
        void saveWithFeedback(selected.selection);
      } else {
        toast("此处没有可收藏的图片或视频。");
      }
    });
    shadow.append(style, pickLayer, notification);
    document.documentElement.append(overlay);
  }

  function toast(text) {
    mount();
    clearTimeout(toastTimer);
    notification.textContent = text;
    notification.hidden = false;
    toastTimer = setTimeout(() => { notification.hidden = true; }, 4200);
  }

  function newToken() {
    const bytes = crypto.getRandomValues(new Uint8Array(16));
    bytes[6] = (bytes[6] & 15) | 64;
    bytes[8] = (bytes[8] & 63) | 128;
    const hex = Array.from(bytes, byte => byte.toString(16).padStart(2, "0")).join("");
    return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
  }

  function addDragMarker(transfer, token) {
    const html = transfer.getData("text/html");
    const marker = `<span data-designer-notch-drag="${token}"></span>`;
    if (html.includes(marker)) return;
    let offset;
    if (html.length > 40_000) {
      // Keep the marker inside the receiver's bounded prefix without losing large inline images.
      const prefix = html.slice(0, 8192);
      const start = /<!--StartFragment-->/i.exec(prefix) || /<body\b[^>]*>/i.exec(prefix);
      offset = start ? start.index + start[0].length : 0;
    } else {
      const end = html.search(/<!--EndFragment-->|<\/body\s*>/i);
      offset = end < 0 ? html.length : end;
    }
    transfer.setData("text/html", html.slice(0, offset) + marker + html.slice(offset));
  }

  async function waitForNotchDrop(token, selection) {
    let port;
    try {
      port = chrome.runtime.connect({ name: "designer-notch.capture" });
      pendingNotchDrop?.disconnect();
      pendingNotchDrop = port;
      const send = designerNotchPortRequest(port, "设计岛接收端已断开，请重试。");
      await send({ op: "awaitDrop", token });
      if (pendingNotchDrop === port) pendingNotchDrop = undefined;
      await saveWithFeedback(selection, { send });
    } catch {
      // A drag to any other destination should have no capture side effects.
    } finally {
      if (pendingNotchDrop === port) pendingNotchDrop = undefined;
      port?.disconnect();
    }
  }

  document.addEventListener("dragstart", event => {
    if (!event.isTrusted || !event.dataTransfer) return;
    const isMedia = node => node instanceof HTMLImageElement || node instanceof HTMLVideoElement;
    const path = event.composedPath();
    let element = path.find(isMedia);
    if (!element) {
      const link = path.find(node => node instanceof HTMLAnchorElement);
      const underPointer = link?.getRootNode().elementFromPoint?.(event.clientX, event.clientY);
      if (isMedia(underPointer) && link.contains(underPointer)) element = underPointer;
    }
    const selection = media.descriptor(element);
    if (!selection) return;
    try {
      const token = newToken();
      addDragMarker(event.dataTransfer, token);
      dragMarkers.set(event, token);
      void waitForNotchDrop(token, selection);
    } catch {
      // Preserve the page's own drag if its data is not writable.
    }
  }, true);

  window.addEventListener("dragstart", event => {
    const token = dragMarkers.get(event);
    if (!token || event.defaultPrevented || !event.dataTransfer) return;
    try { addDragMarker(event.dataTransfer, token); }
    catch { /* Writable drag data is not required for other destinations. */ }
  });

  async function readMedia(url) {
    const source = new URL(url);
    if (!["https:", "http:", "blob:", "data:"].includes(source.protocol)) throw new Error("素材地址不可读取。");
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), 60000);
    try {
      const response = await fetch(url, { credentials: "same-origin", signal: controller.signal });
      const mime = response.headers.get("Content-Type")?.split(";")[0] || "";
      if (response.status === 401 || response.status === 403) throw new Error("素材地址需要网页授权或已失效。");
      const range = response.headers.get("Content-Range")?.match(/^bytes 0-(\d+)\/(\d+)$/);
      const incomplete = response.status === 206 && (!range || Number(range[1]) + 1 !== Number(range[2]));
      if (!response.ok || !response.body || mime.startsWith("text/") || incomplete) {
        throw new Error("网页没有返回完整素材文件。");
      }
      if (Number(response.headers.get("Content-Length")) > maximumBytes) throw new Error("文件超过 100 MB。");
      const reader = response.body.getReader();
      let size = 0;
      const chunks = [];
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        size += value.byteLength;
        if (size > maximumBytes) {
          controller.abort();
          throw new Error("文件超过 100 MB。");
        }
        chunks.push(value);
      }
      if (size === 0) throw new Error("网页没有返回素材文件。");
      return new Blob(chunks, { type: mime });
    } finally {
      clearTimeout(timeout);
    }
  }

  function regularMediaURL(source) {
    return !/\.(?:m3u8|mpd|ism|m4s|ts)(?:$|[?#])/i.test(source);
  }

  async function submitMedia(request, payload, send) {
    const port = send ? null : chrome.runtime.connect({ name: "designer-notch.capture" });
    const submit = send || designerNotchPortRequest(port, "设计岛接收端已断开，请重试。");
    try { return await transfer.sendCapture(request, payload, submit); }
    finally { port?.disconnect(); }
  }

  async function save(selection, { pinterest = false, send } = {}) {
    if (selection.drm) throw new Error(designerNotchProtection.drm().message);
    const candidates = selection.candidates || [selection.url];
    const addresses = [...new Set(candidates.filter(regularMediaURL))];
    let lastError;
    for (const address of addresses) {
      if (pinterest && media.pinImage(address)?.key !== selection.pin.key) continue;
      const source = media.webURL(address);
      let blob;
      try {
        blob = pinterest ? await readPinterest(address) : await readMedia(address);
      } catch (error) {
        if (pinterest || !source || /超过 100 MB|需要网页授权/.test(error.message)) {
          lastError = error;
          continue;
        }
      }
      if (blob?.size > maximumBytes) { lastError = new Error("文件超过 100 MB。"); continue; }
      if (blob && /mpegurl|dash\+xml/.test(blob.type)) continue;
      const request = { kind: selection.kind,
        title: selection.title || media.filename(address) || document.title, source };
      try { return await submitMedia(request, blob, send); }
      catch (error) {
        lastError = error;
        if (captureBlocked(error)) throw error;
      }
    }
    if (selection.kind === "video") {
      const manifests = new Set([
        ...(selection.manifests || []), ...candidates.map(url => media.manifestURL(url)).filter(Boolean)
      ]);
      let streamError;
      for (const source of manifests) {
        try {
          const importer = media.dashURL(source) ? designerNotchDASH : designerNotchHLS;
          const payload = await importer.collect(source);
          return await submitMedia({ kind: "video", source, title: selection.title || document.title }, payload, send);
        } catch (error) {
          streamError = error;
          if (captureBlocked(error) || error.code === "protected" || /加密/.test(error.message)) throw error;
        }
      }
      if (streamError) throw streamError;
    }
    if (/超过 100 MB|需要网页授权/.test(lastError?.message || "")) throw lastError;
    throw new Error(selection.kind === "video"
      ? "没有找到可保存的完整视频文件。可使用网页提供的下载入口。"
      : lastError?.message || "没有找到可保存的图片文件。");
  }

  function captureBlocked(error) {
    return /接收端|灵感库|请将设计岛更新/.test(error.message);
  }

  function backgroundMedia(element) {
    const backgrounds = getComputedStyle(element).backgroundImage;
    const candidates = [...backgrounds.matchAll(/url\(["']?([^"')]+)["']?\)(?:\s+(\d+(?:\.\d+)?)x)?/g)]
      .sort((a, b) => Number(b[2] || 1) - Number(a[2] || 1))
      .map(match => media.url(match[1], document.baseURI)).filter(Boolean);
    return candidates.length && { kind: "image", url: candidates[0],
      candidates: [...new Set(candidates)], title: element.getAttribute("aria-label") };
  }

  function mediaAt(x, y) {
    let element = document.elementFromPoint(x, y);
    const checked = new Set();
    while (element && !checked.has(element)) {
      checked.add(element);
      const inner = element.shadowRoot?.elementFromPoint(x, y);
      if (inner && inner !== element) { element = inner; continue; }
      const selection = media.descriptor(element) || backgroundMedia(element);
      if (selection) return { selection, element };
      element = element.parentElement || element.getRootNode()?.host;
    }
    return null;
  }

  async function captureVisibleImage(element) {
    const bounds = element.getBoundingClientRect();
    const left = Math.max(0, bounds.left);
    const top = Math.max(0, bounds.top);
    const right = Math.min(innerWidth, bounds.right);
    const bottom = Math.min(innerHeight, bounds.bottom);
    if (right <= left || bottom <= top) return toast("这张图片不在可见区域。");
    notification.hidden = true;
    try {
      await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
      const reply = await chrome.runtime.sendMessage({
        scope: "designer-notch-image-crop",
        left, top, right, bottom, width: innerWidth, height: innerHeight
      });
      toast(reply?.ok ? `截图已收藏 · ${reply.title}` : reply?.error || "截图收藏失败。");
    } catch (error) { toast(error.message); }
  }

  function pageSelections(pinterestOnly) {
    const found = new Map();
    const elements = document.querySelectorAll(pinterestOnly ? "img" : 'img,video,[style*="background"]');
    for (const element of elements) {
      const selection = media.descriptor(element) || (!pinterestOnly && backgroundMedia(element));
      if (!selection || !element.getClientRects().length) continue;
      if (pinterestOnly && (!selection.pin || !element.complete || !element.naturalWidth
          || (!element.closest('[data-test-id="pin"],[data-test-id="pinWrapper"],a[href*="/pin/"]')
            && Math.min(element.naturalWidth, element.naturalHeight) < 96))) continue;
      const key = selection.pin?.key || selection.url;
      const previous = found.get(key);
      if (!previous) {
        const previewURL = selection.kind === "video" ? element.poster : selection.url;
        selection.previewURL = /^https?:/i.test(previewURL) ? media.webURL(previewURL) : null;
        found.set(key, selection);
      }
      else if (pinterestOnly) {
        previous.candidates = [...new Set([...previous.candidates, ...selection.candidates])];
      }
    }
    return [...found.values()];
  }

  async function readPinterest(address) {
    const port = chrome.runtime.connect({ name: "designer-notch.pinterest" });
    const send = designerNotchPortRequest(port, "Pinterest 图片读取已中断。");
    try {
      const head = await send({ op: "read", url: address });
      const chunks = [];
      let size = 0;
      while (true) {
        const reply = await send({ op: "next" });
        if (reply.done) {
          if (!size) throw new Error("图片文件不可用。");
          return new Blob(chunks, { type: head.mime });
        }
        const part = Uint8Array.from(atob(reply.data), letter => letter.charCodeAt(0));
        size += part.length;
        if (size > maximumBytes) throw new Error("文件超过 100 MB。");
        chunks.push(part);
      }
    } finally { port.disconnect(); }
  }

  function previewBatch(pinterest) {
    if (bulkRunning) return { ok: false, error: "本页已有收藏或导入任务。" };
    if (pinterest && !media.pinterestPage(location.href)) return { ok: false, error: "请打开 Pinterest 页面。" };
    const selections = pageSelections(pinterest);
    const token = newToken();
    batchPreview = { token, page: location.href, selections, pinterest };
    const items = selections.map(({ kind, title, url, previewURL, drm }, id) => ({
      id, kind, previewURL, drm,
      title: (title?.trim() || (/^https?:/i.test(url) ? media.filename(url) : "") ||
        (kind === "video" ? "视频" : "图片")).slice(0, 160)
    }));
    return { ok: true, token, items };
  }

  function saveBatch({ token, ids }) {
    if (bulkRunning) return { ok: false, error: "本页已有收藏或导入任务。" };
    const preview = batchPreview;
    if (!preview || preview.token !== token || preview.page !== location.href) {
      return { ok: false, error: "网页已切换或素材列表已更新，请返回后重新打开素材列表。" };
    }
    if (!Array.isArray(ids) || !ids.length || ids.length > preview.selections.length ||
        ids.some(id => !Number.isInteger(id) || id < 0 || id >= preview.selections.length)) {
      return { ok: false, error: "请选择要添加的素材。" };
    }
    const selections = [...new Set(ids)].map(id => preview.selections[id]);
    batchPreview = undefined;
    bulkRunning = true;
    void runBatch(selections, preview.pinterest).catch(error => toast(error.message)).finally(() => { bulkRunning = false; });
    return { ok: true, count: selections.length };
  }

  async function runBatch(selections, pinterest) {
    let saved = 0;
    let stopped = "";
    let firstError = "";
    for (const [index, selection] of selections.entries()) {
      toast(`${pinterest ? "正在导入 Pinterest 图片" : "正在收藏"} ${index + 1} / ${selections.length}…`);
      try {
        await save(selection, { pinterest });
        saved++;
      } catch (error) {
        if (captureBlocked(error)) { stopped = error.message; break; }
        firstError ||= error.message;
      }
    }
    const summary = pinterest ? `已导入 ${saved} 张 Pinterest 图片` : `已收藏 ${saved} 项素材`;
    const missed = selections.length - saved;
    toast([summary, missed ? `${missed} 项未保存` : "", stopped || firstError].filter(Boolean).join(" · "));
  }

  async function saveWithFeedback(selection, options) {
    toast("正在保存到设计岛…");
    try {
      const reply = await save(selection, options);
      toast(reply.warning || `已保存 · ${reply.title}`);
      return reply;
    } catch (error) {
      const message = error.message || "收藏失败。";
      toast(message);
      return { ok: false, error: message };
    }
  }

  document.addEventListener("keydown", event => {
    if (event.key === "Escape" && pickLayer && !pickLayer.hidden) {
      pickLayer.hidden = true;
      toast("已取消点选收藏。");
    }
  }, true);

  chrome.runtime.onMessage.addListener((message, sender, respond) => {
    if (sender.id !== chrome.runtime.id) return false;
    if (message.action === "saveMedia") {
      const images = message.kind === "image" ? document.images : document.querySelectorAll("video");
      const element = [...images].find(item => item.currentSrc === message.url || item.src === message.url);
      const selection = element && media.descriptor(element);
      saveWithFeedback(selection || { url: message.url, kind: message.kind }).then(respond);
      return true;
    } else if (message.action === "pick" || message.action === "crop") {
      mount();
      pickMode = message.action === "crop" ? "screenshot" : "save";
      pickLayer.dataset.mode = pickMode;
      pickLayer.hidden = false;
      toast(pickMode === "screenshot" ? "点选要截取可见区域的图片，按 Esc 取消" : "点选页面上的图片或视频，按 Esc 取消");
      respond({ ok: true });
    } else if (message.action === "previewBatch") {
      respond(previewBatch(message.pinterest === true));
    } else if (message.action === "saveBatch") {
      respond(saveBatch(message));
    }
    return false;
  });
})();
