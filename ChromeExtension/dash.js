(() => {
  if (globalThis.designerNotchDASH) return;

  const playlistLimit = 1024 * 1024;
  const maximumBytes = 100_000_000;
  const maximumSegments = 2000;

  function children(parent, name) {
    return Array.from(parent.children).filter(element => element.localName === name);
  }

  function child(parent, name) {
    return children(parent, name)[0];
  }

  function webResource(value, base) {
    if (!value || value.length > 8192) throw new Error("DASH 清单中的地址无效。");
    const address = new URL(value, base);
    if (!["http:", "https:"].includes(address.protocol) || address.username || address.password) {
      throw new Error("DASH 清单中的地址无效。");
    }
    return address.href;
  }

  function integer(value, fallback, minimum = 0) {
    if (value == null) return fallback;
    const number = /^-?\d+$/.test(value) ? Number(value) : NaN;
    if (!Number.isSafeInteger(number) || number < minimum) throw new Error("DASH 清单的时间或区间无效。");
    return number;
  }

  function seconds(value) {
    if (value == null) return;
    const match = /^P(?:(\d+(?:\.\d+)?)D)?(?:T(?:(\d+(?:\.\d+)?)H)?(?:(\d+(?:\.\d+)?)M)?(?:(\d+(?:\.\d+)?)S)?)?$/.exec(value);
    if (!match || !match.slice(1).some(Boolean)) throw new Error("DASH 时长无效。");
    const days = Number(match[1] || 0);
    const hours = Number(match[2] || 0);
    const minutes = Number(match[3] || 0);
    return ((days * 24 + hours) * 60 + minutes) * 60 + Number(match[4] || 0);
  }

  function byteRange(value) {
    if (value == null) return;
    const match = /^(\d+)-(\d+)$/.exec(value);
    const offset = Number(match?.[1]);
    const end = Number(match?.[2]);
    if (!Number.isSafeInteger(offset) || !Number.isSafeInteger(end + 1) || end < offset) {
      throw new Error("DASH 清单的分片区间无效。");
    }
    return { offset, length: end - offset + 1 };
  }

  function addressLevels(mpd, period, adaptation, representation, url) {
    const parents = [mpd, period, adaptation, representation];
    let base = url;
    let mode;
    let levels = [];
    for (const parent of parents) {
      const nextBase = child(parent, "BaseURL")?.textContent.trim();
      if (nextBase) base = webResource(nextBase, base);
      const address = Array.from(parent.children).find(element =>
        ["SegmentTemplate", "SegmentList", "SegmentBase"].includes(element.localName));
      if (!address) continue;
      if (mode !== address.localName) levels = [];
      mode = address.localName;
      levels.push(address);
    }
    return { base, mode, levels, explicitBase: base !== url };
  }

  function closestChild(levels, name) {
    return levels.map(level => child(level, name)).filter(Boolean).at(-1);
  }

  function templateURL(template, fields, base) {
    if (!template) throw new Error("DASH 清单缺少分片地址。");
    const path = template.replace(/\$([^$]*)\$/g, (_, token) => {
      if (token === "") return "$";
      const match = /^(RepresentationID|Bandwidth|Number|Time)(?:%0([1-9]\d?)d)?$/.exec(token);
      if (!match || fields[match[1]] == null || (match[1] === "RepresentationID" && match[2])) {
        throw new Error("DASH 分片地址模板无效。");
      }
      return String(fields[match[1]]).padStart(Number(match[2] || 0), "0");
    });
    return webResource(path, base);
  }

  function timelineTimes(timeline, attributes, periodSeconds) {
    const times = [];
    const scale = integer(attributes.timescale, 1, 1);
    const offset = integer(attributes.presentationTimeOffset, 0);
    const periodEnd = offset + (periodSeconds ?? Infinity) * scale;

    function append(start, duration, count) {
      if (!Number.isSafeInteger(count) || count <= 0 || times.length + count > maximumSegments ||
          !Number.isSafeInteger(start + duration * count)) {
        throw new Error("DASH 清单的分片数量或时长无效。");
      }
      for (let index = 0; index < count; index++) times.push(start + index * duration);
    }

    if (!timeline) {
      const duration = integer(attributes.duration, 0, 1);
      const firstSegmentDelta = integer(attributes.eptDelta, 0, Number.MIN_SAFE_INTEGER);
      const total = Math.ceil(((periodSeconds ?? Infinity) * scale - firstSegmentDelta) / duration);
      append(offset, duration, total);
      return times;
    }

    const entries = children(timeline, "S");
    let nextTime = 0;
    for (const [index, segment] of entries.entries()) {
      const start = integer(segment.getAttribute("t"), nextTime);
      const duration = integer(segment.getAttribute("d"), 0, 1);
      const repeat = integer(segment.getAttribute("r"), 0, -1);
      if (!duration || (index > 0 && start !== nextTime)) {
        throw new Error("DASH 清单的分片时间线不连续或无效。");
      }
      const next = entries[index + 1];
      const end = next ? integer(next.getAttribute("t"), NaN) : periodEnd;
      const count = repeat === -1 ? Math.ceil((end - start) / duration) : repeat + 1;
      append(start, duration, count);
      nextTime = start + duration * count;
    }
    if (!times.length) throw new Error("DASH 清单缺少视频分片。");
    return times;
  }

  function trackParts(address, representation, periodSeconds) {
    const { base, mode, levels, explicitBase } = address;
    const initialization = closestChild(levels, "Initialization");

    if (mode === "SegmentTemplate") {
      const attributes = Object.fromEntries(levels.flatMap(level =>
        Array.from(level.attributes).map(attribute => [attribute.name, attribute.value])));
      const timeline = closestChild(levels, "SegmentTimeline");
      const times = timelineTimes(timeline, attributes, periodSeconds);
      const start = integer(attributes.startNumber, 1);
      if (!Number.isSafeInteger(start + times.length - 1)) throw new Error("DASH 分片序号无效。");
      const fields = { RepresentationID: representation.id, Bandwidth: representation.bandwidth };
      const init = attributes.initialization ? { url: templateURL(attributes.initialization, fields, base) }
        : initialization && { url: webResource(initialization.getAttribute("sourceURL") || base, base),
          range: byteRange(initialization.getAttribute("range")) };
      const files = times.map((time, index) => ({
        url: templateURL(attributes.media, { ...fields, Time: time, Number: start + index }, base)
      }));
      return { init, files };
    }

    if (mode === "SegmentList") {
      const segments = levels.map(level => children(level, "SegmentURL")).filter(items => items.length).at(-1) || [];
      if (!segments.length || segments.length > maximumSegments) throw new Error("DASH 清单的分片数量无效。");
      const init = initialization && { url: webResource(initialization.getAttribute("sourceURL") || base, base),
        range: byteRange(initialization.getAttribute("range")) };
      return { init, files: segments.map(segment => ({
        url: webResource(segment.getAttribute("media") || base, base),
        range: byteRange(segment.getAttribute("mediaRange"))
      })) };
    }

    const path = new URL(base).pathname;
    const initSource = initialization?.getAttribute("sourceURL");
    if (!explicitBase || /(?:\/|\.mpd)$/i.test(path) || (initSource && webResource(initSource, base) !== base)) {
      throw new Error("DASH 清单缺少完整的 MP4 文件地址。");
    }
    return { files: [{ url: base }] };
  }

  function representations(mpd, period, url, periodSeconds) {
    const catalog = { video: [], audio: [], announcesAudio: false };
    for (const [index, adaptation] of children(period, "AdaptationSet").entries()) {
      const main = children(adaptation, "Role").some(role => role.getAttribute("value") === "main");
      for (const node of children(adaptation, "Representation")) {
        const property = name => node.getAttribute(name) ?? adaptation.getAttribute(name);
        const mime = property("mimeType") || "";
        const codecs = (property("codecs") || "").split(",").map(codec => codec.trim());
        const hasVideo = codecs.some(codec => /^(?:avc[13]|hev1|hvc1|av01|vp0?[89]|dvhe|dvh1)(?:\.|$)/i.test(codec));
        const hasAudio = codecs.some(codec => /^(?:mp4a|ac-3|ec-3|opus|flac|vorbis)(?:\.|$)/i.test(codec));
        const kind = hasVideo ? "video" : property("contentType") || mime.split("/")[0] || (hasAudio ? "audio" : "");
        if (kind !== "video" && kind !== "audio") continue;
        if (kind === "audio") catalog.announcesAudio = true;
        if (mime && !/^(?:audio|video|application)\/mp4(?:$|;)/i.test(mime)) continue;
        const id = node.getAttribute("id");
        const bandwidth = integer(node.getAttribute("bandwidth"), undefined);
        const pixels = integer(property("width"), 0) * integer(property("height"), 0);
        catalog[kind].push({ pixels, bandwidth, main, index, hasAudio,
          parts: () => trackParts(addressLevels(mpd, period, adaptation, node, url), { id, bandwidth }, periodSeconds) });
      }
    }
    if (catalog.announcesAudio && !catalog.audio.length) {
      catalog.video = catalog.video.filter(entry => entry.hasAudio);
      if (!catalog.video.length) throw new Error("此 DASH 视频的音轨不是可合并的 MP4 音轨。");
    }
    catalog.video.sort((a, b) => b.pixels - a.pixels || (b.bandwidth ?? 0) - (a.bandwidth ?? 0));
    catalog.audio.sort((a, b) => Number(b.main) - Number(a.main) || a.index - b.index ||
      (b.bandwidth ?? 0) - (a.bandwidth ?? 0));
    return catalog;
  }

  async function fetchTrack(entry, mime, limit, options) {
    const { init, files } = entry.parts();
    if (!init && files.length !== 1) throw new Error("DASH 清单缺少 MP4 初始化分片。");
    const parts = [];
    for (const [index, file] of (init ? [init, ...files] : files).entries()) {
      const { blob } = await designerNotchHLS.read(file.url, { ...options, range: file.range, limit });
      await designerNotchHLS.verifyMP4(blob, !init ? ["ftyp", "moov", "mdat"]
        : index === 0 ? ["ftyp", "moov"] : ["moof", "mdat"]);
      limit -= blob.size;
      parts.push(blob);
    }
    return new Blob(parts, { type: mime });
  }

  async function fetchRendition(entries, mime, limit, options) {
    let error;
    for (const entry of entries) {
      options.signal.throwIfAborted();
      try { return { entry, track: await fetchTrack(entry, mime, limit, options) }; }
      catch (failure) {
        error = failure;
        if (options.signal.aborted) throw failure;
      }
    }
    throw error ?? new Error("DASH 清单没有可读取的媒体轨。");
  }

  async function collect(url, request = fetch) {
    const options = { request, signal: AbortSignal.timeout(90_000) };
    const manifest = await designerNotchHLS.read(webResource(url), { ...options, limit: playlistLimit });
    const source = await manifest.blob.text();
    if (/<!DOCTYPE/i.test(source)) throw new Error("DASH 清单不是受支持的 XML 格式。");
    const document = new DOMParser().parseFromString(source, "application/xml");
    const mpd = document.documentElement;
    if (mpd.localName !== "MPD" || document.getElementsByTagName("parsererror").length) {
      throw new Error("没有找到有效的 DASH 播放清单。");
    }
    const protection = globalThis.designerNotchProtection?.dash(mpd);
    if (protection || mpd.getElementsByTagNameNS("*", "ContentProtection").length) {
      throw Object.assign(new Error(protection?.message || "这个 DASH 视频包含加密内容。"), { code: "protected" });
    }
    const type = mpd.getAttribute("type") || "static";
    if (type !== "static") throw new Error("此 DASH 清单是直播，无法保存为完整文件。");
    const periods = children(mpd, "Period");
    if (periods.length !== 1) throw new Error("此版本支持单时段的 DASH 点播清单。");
    const period = periods[0];
    const presentation = seconds(mpd.getAttribute("mediaPresentationDuration"));
    const periodSeconds = seconds(period.getAttribute("duration")) ??
      (presentation === undefined ? undefined : presentation - (seconds(period.getAttribute("start")) || 0));
    if (periodSeconds !== undefined && (!Number.isFinite(periodSeconds) || periodSeconds <= 0)) {
      throw new Error("DASH 时长无效。");
    }
    const catalog = representations(mpd, period, manifest.url, periodSeconds);
    if (!catalog.video.length) throw new Error("DASH 清单没有可导入的 MP4 视频轨。");
    const { entry, track: video } = await fetchRendition(catalog.video, "video/mp4", maximumBytes, options);
    if (entry.hasAudio || !catalog.audio.length) return video;
    const { track: audio } = await fetchRendition(catalog.audio, "audio/mp4", maximumBytes - video.size, options);
    return { video, audio };
  }

  globalThis.designerNotchDASH = { collect };
})();
