(() => {
  if (globalThis.designerNotchCaptureInstalled) return;
  globalThis.designerNotchCaptureInstalled = true;

  const maximumBytes = 100_000_000;
  const block = 192 * 1024;
  let dragEnabled = false;
  let draggedMedia = null;
  let overlay;
  let dropZone;
  let notification;
  let toastTimer;

  function mount() {
    if (overlay?.isConnected) return;
    overlay = document.createElement("div");
    const shadow = overlay.attachShadow({ mode: "closed" });
    const style = document.createElement("style");
    style.textContent = `
      :host { color-scheme: dark; position: fixed; inset: 0; pointer-events: none;
              z-index: 2147483647; font: 14px -apple-system, BlinkMacSystemFont, sans-serif; }
      [hidden] { display: none !important; }
      #drop, #status { position: absolute; border-radius: 14px; color: #f1eef9;
        background: #211e2b; box-shadow: 0 4px 22px #0006; }
      #drop { bottom: 28px; left: 50%; transform: translateX(-50%); padding: 20px 36px;
        border: 1px dashed #c6b4fc; pointer-events: auto; font-weight: 600; }
      #drop[data-over] { background: #3e3156; }
      #status { right: 24px; bottom: 24px; padding: 12px 16px; line-height: 1.45;
        max-width: min(320px, 76vw); overflow-wrap: anywhere; border: 1px solid #ffffff25; }
    `;
    dropZone = document.createElement("div");
    dropZone.id = "drop";
    dropZone.hidden = true;
    dropZone.textContent = "拖到这里，保存到设计岛";
    notification = document.createElement("div");
    notification.id = "status";
    notification.hidden = true;
    notification.setAttribute("role", "status");
    shadow.append(style, dropZone, notification);
    document.documentElement.append(overlay);
    dropZone.addEventListener("dragover", event => {
      if (!event.isTrusted || !draggedMedia) return;
      event.preventDefault();
      dropZone.setAttribute("data-over", "");
      if (event.dataTransfer) event.dataTransfer.dropEffect = "copy";
    });
    dropZone.addEventListener("dragleave", () => dropZone.removeAttribute("data-over"));
    dropZone.addEventListener("drop", event => {
      if (!event.isTrusted || !draggedMedia) return;
      event.preventDefault();
      event.stopPropagation();
      const media = draggedMedia;
      const file = event.dataTransfer?.files[0];
      closeDropZone();
      saveWithFeedback(media, file);
    });
  }

  function toast(text) {
    mount();
    clearTimeout(toastTimer);
    notification.textContent = text;
    notification.hidden = false;
    toastTimer = setTimeout(() => { notification.hidden = true; }, 4200);
  }

  function closeDropZone() {
    draggedMedia = null;
    if (dropZone) {
      dropZone.hidden = true;
      dropZone.removeAttribute("data-over");
    }
  }

  document.addEventListener("dragstart", event => {
    if (!event.isTrusted || !dragEnabled) return;
    const isMedia = node => node instanceof HTMLImageElement || node instanceof HTMLVideoElement;
    const path = event.composedPath();
    let element = path.find(isMedia);
    if (!element) {
      const link = path.find(node => node instanceof HTMLAnchorElement);
      const underPointer = link?.getRootNode().elementFromPoint(event.clientX, event.clientY);
      if (isMedia(underPointer) && link.contains(underPointer)) element = underPointer;
    }
    if (!element) return;
    const url = element.currentSrc || element.src;
    if (!url) return;
    draggedMedia = { url, kind: element instanceof HTMLVideoElement ? "video" : "image", title: element.alt };
    mount();
    dropZone.hidden = false;
  }, true);
  document.addEventListener("dragend", closeDropZone, true);

  function webURL(value) {
    try {
      const url = new URL(value);
      return ["https:", "http:"].includes(url.protocol) ? url.href : null;
    } catch {
      return null;
    }
  }

  async function readMedia(url) {
    const source = new URL(url);
    if (!["https:", "http:", "blob:", "data:"].includes(source.protocol)) throw new Error("素材地址不可读取。");
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), 60000);
    try {
      const response = await fetch(url, { credentials: "same-origin", signal: controller.signal });
      const mime = response.headers.get("Content-Type")?.split(";")[0] || "";
      if (!response.ok || !response.body || mime.startsWith("text/")) throw new Error("网页没有返回素材文件。");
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

  function encode(bytes) {
    let binary = "";
    for (let index = 0; index < bytes.length; index += 8192) {
      binary += String.fromCharCode(...bytes.subarray(index, index + 8192));
    }
    return btoa(binary);
  }

  function filename(url) {
    try {
      const parsed = new URL(url);
      if (["http:", "https:"].includes(parsed.protocol)) return decodeURIComponent(parsed.pathname.split("/").pop());
    } catch { /* Use the page title when the media has no filename. */ }
    return "";
  }

  async function save(media, file) {
    const source = webURL(media.url);
    const presentedFile = file && (/^(image|video)\//.test(file.type) || !file.type) ? file : null;
    let blob = presentedFile;
    if (!blob) {
      try { blob = await readMedia(media.url); }
      catch (error) {
        if (!source || error.message === "文件超过 100 MB。") {
          if (error.message === "文件超过 100 MB。") throw error;
          throw new Error("当前页面没有提供可保存的完整素材文件。");
        }
      }
    }
    if (blob && blob.size > maximumBytes) throw new Error("文件超过 100 MB。");
    const request = {
      kind: media.kind,
      title: presentedFile?.name || filename(media.url) || media.title || document.title,
      source
    };
    const port = chrome.runtime.connect({ name: "designer-notch.capture" });
    const send = designerNotchPortRequest(port, "设计岛接收端已断开，请重试。");
    try {
      if (!blob) return await send({ op: "url", request });
      await send({ op: "begin", request: { ...request, byteCount: blob.size, mime: blob.type } });
      for (let start = 0; start < blob.size; start += block) {
        const bytes = new Uint8Array(await blob.slice(start, start + block).arrayBuffer());
        await send({ op: "chunk", data: encode(bytes) });
      }
      return await send({ op: "finish" });
    } finally {
      port.disconnect();
    }
  }

  async function saveWithFeedback(media, file) {
    toast("正在保存到设计岛…");
    try {
      const reply = await save(media, file);
      toast(`已保存 · ${reply.title}`);
      return reply;
    } catch (error) {
      const message = error.message || "收藏失败。";
      toast(message);
      return { ok: false, error: message };
    }
  }

  chrome.runtime.onMessage.addListener((message, sender, respond) => {
    if (sender.id !== chrome.runtime.id) return false;
    if (message.action === "toggleDrag") {
      dragEnabled = !dragEnabled;
      if (!dragEnabled) closeDropZone();
      toast(dragEnabled ? "本页已开启拖拽收藏" : "本页已关闭拖拽收藏");
      respond({ enabled: dragEnabled });
      return false;
    }
    if (message.action === "saveMedia") {
      saveWithFeedback({ url: message.url, kind: message.kind }).then(respond);
      return true;
    }
    return false;
  });
})();
