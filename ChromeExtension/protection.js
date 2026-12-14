(() => {
  if (globalThis.designerNotchProtection) return;

  function provider(value) {
    const id = String(value || "").toLowerCase();
    if (/94ce86fb-07ff-4f43-adb8-93d2fa968ca2|com\.apple\.streamingkeydelivery/.test(id)) return "FairPlay";
    if (/edef8ba9-79d6-4ace-a3c8-27dcd51d21ed|com\.widevine/.test(id)) return "Widevine";
    if (/9a04f079-9840-4286-ab92-e65be0885f95|com\.microsoft\.playready/.test(id)) return "PlayReady";
    return null;
  }

  function drm(name) {
    const label = name ? `${name} DRM` : "DRM";
    return { label, message: `此视频受 ${label} 加密保护。请使用内容平台提供的下载或导出功能。` };
  }

  function hls(lines) {
    const keys = lines.filter(line => /^#EXT-X-(?:KEY|SESSION-KEY):/.test(line))
      .map(line => {
        const fields = Object.fromEntries([...line.slice(line.indexOf(":") + 1).matchAll(/(?:^|,)\s*([A-Z0-9-]+)=("[^"]*"|[^,]*)/g)]
          .map(match => [match[1], match[2].replace(/^"|"$/g, "")]));
        return { method: fields.METHOD, format: fields.KEYFORMAT || "identity" };
      }).filter(entry => entry.method !== "NONE");
    if (!keys.length) return null;
    const name = keys.map(key => provider(key.format)).find(Boolean);
    if (name || keys.some(key => key.format !== "identity")) return drm(name);
    if (keys.every(key => key.method === "AES-128")) return {
      label: "AES-128",
      message: "此视频使用 AES-128 加密。已有获授权的本地分片和密钥时，可使用「本地导入 AES-128 视频」。"
    };
    const method = keys.find(key => /^SAMPLE-AES(?:-CTR)?$/.test(key.method))?.method;
    const label = method || "HLS 加密";
    return { label, message: `此视频使用 ${label} 加密。请使用内容方提供的导出文件。` };
  }

  function dash(mpd) {
    const declarations = [...mpd.getElementsByTagNameNS("*", "ContentProtection")];
    if (!declarations.length) return null;
    const name = declarations.map(element => provider(element.getAttribute("schemeIdUri"))).find(Boolean);
    if (name) return drm(name);
    const scheme = declarations.map(element => element.getAttribute("value")?.toLowerCase())
      .find(value => /^(?:cenc|cbcs|cens|cbc1)$/.test(value));
    const label = scheme ? `CENC（${scheme}）` : "DASH 内容保护";
    return { label, message: `此视频使用 ${label} 加密。请使用内容平台提供的下载或导出功能。` };
  }

  globalThis.designerNotchProtection = { hls, dash, drm };
})();
