(() => {
  if (globalThis.designerNotchMedia) return;

  function url(value, base) {
    if (typeof value !== "string" || !value ||
        value.length > (value.startsWith("data:") ? 135_000_000 : 8192)) return null;
    try {
      const parsed = new URL(value, base);
      return !["https:", "http:", "blob:", "data:"].includes(parsed.protocol)
        || parsed.username || parsed.password ? null : parsed.href;
    } catch {
      return null;
    }
  }

  function webURL(value, base) {
    const result = url(value, base);
    return result && /^https?:/.test(result) ? result : null;
  }

  function hlsURL(value, base) {
    const result = webURL(value, base);
    return result && /\.m3u8$/i.test(new URL(result).pathname) ? result : null;
  }

  function dashURL(value, base) {
    const result = webURL(value, base);
    return result && /\.mpd$/i.test(new URL(result).pathname) ? result : null;
  }

  function manifestURL(value, base) {
    return hlsURL(value, base) || dashURL(value, base);
  }

  function pinterestPage(value) {
    try {
      const page = new URL(value);
      return page.protocol === "https:" && /^(?:(?:www|[a-z]{2})\.)?pinterest\.(?:com|ca|de|fr|es|it|jp|ch|at|cl|nz|co\.uk|com\.(?:au|mx|br))$/.test(page.hostname);
    } catch { return false; }
  }

  function pinImage(value) {
    const source = webURL(value);
    if (!source) return null;
    const image = new URL(source);
    if (image.origin !== "https://i.pinimg.com") return null;
    const match = image.pathname.match(/^\/(?:originals|\d+x\d*)\/([a-f\d]{2}\/[a-f\d]{2}\/[a-f\d]{2}\/[a-f\d]{16,}\.(?:jpe?g|png|webp|avif|gif))$/i);
    return match ? { key: match[1].replace(/\.[^.]+$/, "").toLowerCase(), original: `${image.origin}/originals/${match[1]}` } : null;
  }

  function pinVideoKey(value) {
    const address = webURL(value);
    if (!address) return null;
    const { protocol, hostname, pathname } = new URL(address);
    if (protocol !== "https:" || !/^(?:i|v[0-9]+)\.pinimg\.com$/i.test(hostname) ||
        !pathname.startsWith("/videos/")) return null;
    return pathname.match(/\/([a-f\d]{2}\/[a-f\d]{2}\/[a-f\d]{2}\/[a-f\d]{16,})(?=[._/-]|$)/i)?.[1].toLowerCase() || null;
  }

  const observedManifests = new Map();
  let manifestPage = globalThis.location?.href;
  let manifestPageStarted = 0;

  function syncPage() {
    if (manifestPage === location.href) return;
    manifestPage = location.href;
    manifestPageStarted = performance.now();
  }

  function observeManifests(entries) {
    syncPage();
    for (const entry of entries) {
      if (!/\.(?:m3u8|mpd)(?:$|[?#])/i.test(entry.name)) continue;
      const address = manifestURL(entry.name);
      if (!address) continue;
      const page = entry.startTime >= manifestPageStarted ? manifestPage : observedManifests.get(address)?.page;
      observedManifests.delete(address);
      observedManifests.set(address, { address, page });
      if (observedManifests.size > 64) observedManifests.delete(observedManifests.keys().next().value);
    }
  }

  if (typeof document !== "undefined" && webURL(location.href)) {
    globalThis.navigation?.addEventListener("currententrychange", syncPage);
    if (typeof PerformanceObserver !== "undefined") {
      new PerformanceObserver(list => observeManifests(list.getEntries()))
        .observe({ type: "resource", buffered: true });
    }
  }

  function preferPinMaster(addresses) {
    const isMaster = address => /\/[a-f\d]{16,}\.m3u8$/i.test(new URL(address).pathname);
    return [...new Set(addresses)].sort((a, b) => Number(isMaster(b)) - Number(isMaster(a)));
  }

  function pinVideoManifests(element) {
    const posterKey = pinVideoKey(element.poster);
    const observed = [...observedManifests.values()].filter(item => hlsURL(item.address))
      .map(item => ({ ...item, key: pinVideoKey(item.address) })).filter(item => item.key);
    if (posterKey) {
      const matched = observed.filter(item => item.key === posterKey).map(item => item.address);
      if (matched.length) return preferPinMaster(matched);
    }

    const pinId = new URL(location.href).pathname.match(/^\/pin\/(\d+)\/?$/)?.[1];
    if (!pinId) return [];
    const main = element.closest('[data-test-id="pin-closeup-image"],[data-test-id="closeup-image"]');
    const videos = [...(main || element.ownerDocument).querySelectorAll("video")]
      .filter(video => video.getClientRects().length);
    if (videos.length !== 1 || videos[0] !== element) return [];

    // Prefer data explicitly tied to this Pin, without asking Pinterest for a separate resource.
    const data = element.ownerDocument.getElementById("__PWS_DATA__")?.textContent;
    if (data && data.length <= 4_000_000) {
      try {
        const pin = JSON.parse(data)?.initialReduxState?.pins?.[pinId];
        const list = pin?.videos?.video_list || pin?.videos?.videoList || {};
        const advertised = Object.values(list).map(item => hlsURL(item?.url)).filter(address => {
          const key = pinVideoKey(address);
          return key && (!posterKey || key === posterKey);
        });
        if (advertised.length) return preferPinMaster(advertised);
      } catch { /* The player may still expose a playlist through resource timings. */ }
    }

    // Resource timings can include other Pins after an in-page navigation.
    // Only associate an unlabelled playlist with the current Pin's loaded player.
    if (posterKey || !element.currentSrc.startsWith("blob:") || !element.videoWidth) return [];
    const current = observed.filter(item => item.page === manifestPage);
    if (new Set(current.map(item => item.key)).size !== 1) return [];
    return preferPinMaster(current.map(item => item.address));
  }

  function videoManifests(element) {
    observeManifests(performance.getEntriesByType("resource"));
    if (pinterestPage(location.href)) return pinVideoManifests(element);
    if (!element.videoWidth || (!element.currentSrc.startsWith("blob:") && !element.srcObject)) return [];
    const rendered = [...element.ownerDocument.querySelectorAll("video")]
      .filter(video => video.getClientRects().length);
    if (rendered.length !== 1 || rendered[0] !== element) return [];
    const choices = [...observedManifests.values()].filter(item => item.page === manifestPage);
    return choices.length === 1 ? [choices[0].address] : [];
  }

  function rankedSourceSet(element) {
    const ranked = [];
    const sources = [element, ...(element.parentElement?.localName === "picture"
      ? [...element.parentElement.querySelectorAll(":scope > source")] : [])];
    for (const source of sources) {
      if (source.media && !matchMedia(source.media).matches) continue;
      const srcset = source.getAttribute("srcset") || "";
      if (/^\s*data:/i.test(srcset)) continue;
      for (const value of srcset.matchAll(/(?:^|,)\s*([^\s,]+)\s*(?:(\d+(?:\.\d+)?)([wx]))?\s*(?=,|$)/g)) {
        const address = webURL(value[1], element.baseURI);
        const weight = value[3] === "x" ? Number(value[2]) * (element.clientWidth || 1) : Number(value[2] || 0);
        if (address) ranked.push({ address, weight });
      }
    }
    return ranked.sort((a, b) => b.weight - a.weight).slice(0, 8).map(item => item.address);
  }

  function descriptor(element) {
    if (element instanceof HTMLVideoElement) {
      const pageVideo = element.ownerDocument.querySelectorAll("video").length === 1
        ? element.ownerDocument.querySelector('meta[property="og:video:secure_url"],meta[property="og:video:url"],meta[property="og:video"]')?.content : null;
      const directVideo = /\.(?:mp4|mov|m4v)(?:$|[?#])/i.test(pageVideo || "") ? pageVideo : null;
      const sources = [element.currentSrc, element.src, element.getAttribute("data-src"),
        ...[...element.querySelectorAll("source")].map(source => source.src), directVideo]
        .map(value => url(value, element.baseURI)).filter(Boolean);
      const drm = Boolean(element.mediaKeys);
      const manifests = drm ? [] : [
        ...sources.map(value => manifestURL(value)).filter(Boolean), manifestURL(pageVideo, element.baseURI)
      ].filter(Boolean);
      if (!manifests.length && !drm) manifests.push(...videoManifests(element));
      const candidates = [...new Set(sources.filter(value => !manifestURL(value)))];
      const address = candidates[0] || manifests[0] || (drm ? webURL(element.baseURI) : null);
      return address && {
        kind: "video", url: address, candidates, manifests: [...new Set(manifests)], title: element.title, drm
      };
    }
    if (!(element instanceof HTMLImageElement)) return null;
    const lazy = ["data-orig-file", "data-large-file", "data-full-src", "data-src", "data-lazy-src"]
      .map(attribute => webURL(element.getAttribute(attribute), element.baseURI)).filter(Boolean);
    const source = url(element.currentSrc || element.src, element.baseURI) || lazy[0];
    if (!source) return null;
    const pin = pinImage(source);
    return {
      kind: "image", url: source, title: element.alt || element.title, pin,
      candidates: [...new Set([pin?.original, ...lazy, ...rankedSourceSet(element), source].filter(Boolean))]
    };
  }

  function filename(value) {
    try { return decodeURIComponent(new URL(value).pathname.split("/").pop() || ""); }
    catch { return ""; }
  }

  globalThis.designerNotchMedia = { url, webURL, hlsURL, dashURL, manifestURL, pinterestPage, pinImage, descriptor, filename };
})();
