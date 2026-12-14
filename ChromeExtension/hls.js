(() => {
  if (globalThis.designerNotchHLS) return;

  const playlistLimit = 1024 * 1024;
  const maximumSegments = 2000;
  const maximumBytes = 100_000_000;

  function attributes(line) {
    const values = {};
    for (const match of line.slice(line.indexOf(":") + 1).matchAll(/([A-Z0-9-]+)=("[^"]*"|[^,]*)/g)) {
      values[match[1]] = match[2].replace(/^"|"$/g, "");
    }
    return values;
  }

  function resource(value, base) {
    if (!value || value.length > 8192) throw new Error("视频清单中的地址无效。");
    const address = new URL(value, base);
    if (!["http:", "https:"].includes(address.protocol) || address.username || address.password) {
      throw new Error("视频清单中的地址无效。");
    }
    return address.href;
  }

  function byteRange(value, previousEnd) {
    const match = /^(\d+)(?:@(\d+))?$/.exec(value);
    const length = Number(match?.[1]);
    const offset = match?.[2] === undefined ? previousEnd : Number(match[2]);
    if (!Number.isSafeInteger(length) || length < 1 || !Number.isSafeInteger(offset) ||
        offset < 0 || !Number.isSafeInteger(offset + length)) {
      throw new Error("视频清单的分片区间无效。");
    }
    return { length, offset };
  }

  function variants(lines, base) {
    const audioGroups = new Map();
    for (const line of lines.filter(value => value.startsWith("#EXT-X-MEDIA:"))) {
      const audio = attributes(line);
      if (audio.TYPE !== "AUDIO" || !audio["GROUP-ID"]) continue;
      const priority = audio.DEFAULT === "YES" ? 2 : Number(audio.AUTOSELECT === "YES");
      const group = audio["GROUP-ID"];
      if (!audioGroups.has(group) || audioGroups.get(group).priority < priority) {
        audioGroups.set(group, { uri: audio.URI, priority });
      }
    }
    const choices = [];
    let pending;
    for (const line of lines) {
      if (line.startsWith("#EXT-X-STREAM-INF:")) {
        pending = attributes(line);
      } else if (!line.startsWith("#") && pending) {
        const [width, height] = (pending.RESOLUTION || "").split("x").map(Number);
        const audioOnly = !width && /^(?:mp4a\.|ac-3|ec-3|opus|flac)/i.test(pending.CODECS || "") &&
          !pending.CODECS.includes(",");
        const audio = audioGroups.get(pending.AUDIO);
        if (!audioOnly && (!pending.AUDIO || audio)) choices.push({
          url: resource(line, base),
          audio: audio?.uri ? resource(audio.uri, base) : undefined,
          pixels: (width || 0) * (height || 0),
          bandwidth: Number(pending.BANDWIDTH) || 0
        });
        pending = undefined;
      }
    }
    if (!choices.length) throw new Error("没有找到可合并的视频画质。");
    return choices.sort((a, b) => b.pixels - a.pixels || b.bandwidth - a.bandwidth);
  }

  function sameSegment(first, second) {
    return first.url === second.url && first.range?.offset === second.range?.offset &&
      first.range?.length === second.range?.length && first.key?.uri === second.key?.uri &&
      first.key?.iv === second.key?.iv;
  }

  function segments(lines, base) {
    if (!lines.includes("#EXT-X-ENDLIST")) throw new Error("这个 HLS 视频仍在直播，无法保存为完整文件。");
    const sequenceLine = lines.find(line => line.startsWith("#EXT-X-MEDIA-SEQUENCE:"));
    const sequence = sequenceLine ? Number(sequenceLine.slice("#EXT-X-MEDIA-SEQUENCE:".length)) : 0;
    if (!Number.isSafeInteger(sequence) || sequence < 0) throw new Error("视频清单中的分片序号无效。");
    const files = [];
    let initialization;
    let pendingDuration = false;
    let pendingRange;
    let previous;
    let key;
    for (const line of lines) {
      if (line.startsWith("#EXT-X-MAP:")) {
        const map = attributes(line);
        const nextMap = {
          url: resource(map.URI, base), range: map.BYTERANGE ? byteRange(map.BYTERANGE, 0) : undefined, key
        };
        if ((initialization && !sameSegment(initialization, nextMap)) || (!initialization && files.length)) {
          throw new Error("这个 HLS 视频切换了初始化分片，无法合并为一个 MP4。");
        }
        initialization = nextMap;
      } else if (line.startsWith("#EXT-X-KEY:")) {
        const declaration = attributes(line);
        key = declaration.METHOD === "AES-128" ? { uri: declaration.URI, iv: declaration.IV } : undefined;
      } else if (line.startsWith("#EXTINF:")) {
        const seconds = Number(line.slice(8).split(",")[0]);
        pendingDuration = Number.isFinite(seconds) && seconds > 0;
      } else if (line.startsWith("#EXT-X-BYTERANGE:")) {
        pendingRange = line.slice("#EXT-X-BYTERANGE:".length);
      } else if (/^#EXT-X-(?:DISCONTINUITY|GAP|I-FRAMES-ONLY)$/.test(line)) {
        throw new Error("这个 HLS 清单包含无法连续合并的视频分片。");
      } else if (!line.startsWith("#")) {
        if (!pendingDuration || files.length >= maximumSegments || !Number.isSafeInteger(sequence + files.length)) {
          throw new Error("视频清单中的分片无效或过多。");
        }
        const url = resource(line, base);
        const previousEnd = previous?.url === url && previous.range
          ? previous.range.offset + previous.range.length : undefined;
        const range = pendingRange === undefined ? undefined : byteRange(pendingRange, previousEnd);
        previous = { url, range, key, sequence: sequence + files.length };
        files.push(previous);
        pendingDuration = false;
        pendingRange = undefined;
      }
    }
    if (!files.length || pendingDuration || pendingRange !== undefined) {
      throw new Error("HLS 视频清单不完整。");
    }
    return { initialization, files };
  }

  async function read(url, { range, limit, signal, request }) {
    const rangeEnd = range ? range.offset + range.length - 1 : 0;
    const headers = range ? { Range: `bytes=${range.offset}-${rangeEnd}` } : undefined;
    const response = await request(url, { headers, signal, credentials: "same-origin" });
    if (response.status === 401 || response.status === 403) throw new Error("视频来源需要网页授权或已失效。");
    if (!response.body || (response.status !== 200 && !(range && response.status === 206))) {
      throw new Error("没有读到完整的视频分片或清单。");
    }
    const partial = response.status === 206;
    const contentRange = response.headers.get("Content-Range");
    if (partial && contentRange && !contentRange.startsWith(`bytes ${range.offset}-${rangeEnd}/`)) {
      await response.body.cancel();
      throw new Error("视频服务器返回了错误的分片区间。");
    }
    const start = range && !partial ? range.offset : 0;
    const finish = range ? start + range.length : Infinity;
    const declaredLength = Number(response.headers.get("Content-Length"));
    if (partial && declaredLength && declaredLength !== range.length) {
      await response.body.cancel();
      throw new Error("视频分片大小与清单不符。");
    }
    if ((!range && declaredLength > limit) || (range && (range.length > limit || start > maximumBytes))) {
      await response.body.cancel();
      throw new Error("视频超过 100 MB 或清单过大。");
    }
    const reader = response.body.getReader();
    const pieces = [];
    let position = 0;
    let selectedBytes = 0;
    try {
      while (position < finish) {
        const { value, done } = await reader.read();
        if (done) break;
        const from = Math.max(0, start - position);
        const to = Math.min(value.byteLength, finish - position);
        if (to > from) {
          selectedBytes += to - from;
          if (selectedBytes > limit) throw new Error("视频超过 100 MB 或清单过大。");
          pieces.push(value.slice(from, to));
        }
        position += value.byteLength;
        if (partial && position > range.length) throw new Error("视频分片大小与清单不符。");
      }
      if (!selectedBytes || (range && selectedBytes !== range.length)) {
        throw new Error("视频分片大小与清单不符。");
      }
      return { blob: new Blob(pieces), url: response.url || url };
    } finally { await reader.cancel().catch(() => {}); }
  }

  async function playlist(url, options) {
    const data = await read(url, { ...options, limit: playlistLimit });
    const lines = (await data.blob.text()).split(/\r?\n/).map(line => line.trim()).filter(Boolean);
    if (lines[0] !== "#EXTM3U") throw new Error("没有找到有效的 HLS 播放清单。");
    const protectedKeys = lines.filter(line => /^#EXT-X-(?:KEY|SESSION-KEY):/.test(line))
      .map(attributes).filter(key => key.METHOD !== "NONE");
    if (protectedKeys.length && (!options.decryptLocal || protectedKeys.some(key => key.METHOD !== "AES-128" ||
        (key.KEYFORMAT && key.KEYFORMAT !== "identity") || !key.URI))) {
      const protection = globalThis.designerNotchProtection?.hls(lines);
      const error = new Error(protection?.message || "这个 HLS 视频包含加密分片。");
      error.code = "protected";
      throw error;
    }
    return { lines: lines.slice(1), url: data.url };
  }

  async function verifyMP4(blob, requiredBoxes) {
    const types = new Set();
    let offset = 0;
    for (let boxes = 0; offset + 8 <= blob.size && boxes < 256; boxes++) {
      const header = new DataView(await blob.slice(offset, offset + 16).arrayBuffer());
      const type = Array.from({ length: 4 }, (_, index) => String.fromCharCode(header.getUint8(index + 4))).join("");
      const shortSize = header.getUint32(0);
      const size = shortSize === 1 && header.byteLength >= 16 ? Number(header.getBigUint64(8))
        : shortSize;
      if (!Number.isSafeInteger(size) || size < (shortSize === 1 ? 16 : 8) || size > blob.size - offset) break;
      types.add(type);
      offset += size;
    }
    if (offset === blob.size && requiredBoxes.every(box => types.has(box))) return;
    throw new Error("视频分片不是完整的 MP4 数据。");
  }

  function boxData(bytes) {
    return new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  }

  function prepareTransportInitialization(bytes, findBox) {
    // The transmuxer's init segment is built for streaming and uses unknown duration markers.
    // Let the file reader derive the actual duration from the appended movie fragments.
    for (const [path, offset] of [
      [["moov", "mvhd"], 16], [["moov", "trak", "tkhd"], 20], [["moov", "trak", "mdia", "mdhd"], 16]
    ]) {
      for (const box of findBox(bytes, path)) boxData(box).setUint32(offset, 0);
    }
  }

  function numberTransportFragments(bytes, sequence, findBox) {
    // mux.js numbers audio and video moof boxes independently. A standalone MP4 needs one sequence.
    for (const fragment of findBox(bytes, ["moof"])) {
      const [header] = findBox(fragment, ["mfhd"]);
      boxData(header).setUint32(4, ++sequence);
      for (const trackHeader of findBox(fragment, ["traf", "tfhd"])) {
        const view = boxData(trackHeader);
        view.setUint32(0, view.getUint32(0) | 0x020000); // default-base-is-moof
      }
    }
    return sequence;
  }

  async function assembleTransport(loadSegment, files, limit) {
    const Transmuxer = globalThis.muxjs?.Transmuxer;
    const findBox = globalThis.muxjs?.probe?.findBox;
    if (!Transmuxer || !findBox) throw new Error("视频封装组件暂不可用。");
    const transmuxer = new Transmuxer({ remux: true });
    let init;
    let outputBytes = 0;
    let sequence = 0;
    const parts = [];
    transmuxer.on("data", segment => {
      if (!segment.data.byteLength) return;
      if (!init) {
        init = segment.initSegment;
        prepareTransportInitialization(init, findBox);
        outputBytes += init.byteLength;
      }
      outputBytes += segment.data.byteLength;
      if (outputBytes > limit) throw new Error("视频超过 100 MB。");
      sequence = numberTransportFragments(segment.data, sequence, findBox);
      parts.push(segment.data);
    });
    try {
      for (const file of files) {
        const bytes = new Uint8Array(await (await loadSegment(file)).arrayBuffer());
        const ts = bytes.length >= 188 && bytes[0] === 0x47 && (bytes.length === 188 || bytes[188] === 0x47);
        const packedAudio = bytes[0] === 0x49 && bytes[1] === 0x44 && bytes[2] === 0x33;
        if (!ts && !packedAudio) throw new Error("这个 HLS 视频使用的分片格式暂不支持。");
        const previousSequence = sequence;
        transmuxer.push(bytes);
        transmuxer.flush();
        if (previousSequence === sequence) throw new Error("无法从 HLS 分片中读取可封装的音视频。");
      }
      const initialization = new Blob([init]);
      await verifyMP4(initialization, ["ftyp", "moov"]);
      return [initialization, ...parts];
    } finally { transmuxer.dispose(); }
  }

  async function assemble(list, options, limit, type) {
    const { initialization, files } = segments(list.lines, list.url);
    let remaining = limit;
    async function loadSegment(file) {
      const { blob } = await read(file.url, { ...options, range: file.range, limit: remaining });
      remaining -= blob.size;
      return file.key ? options.decryptLocal(blob, file.key, file.sequence) : blob;
    }
    if (!initialization) return new Blob(await assembleTransport(loadSegment, files, limit), { type });
    const parts = [await loadSegment(initialization)];
    await verifyMP4(parts[0], ["ftyp", "moov"]);
    for (const file of files) {
      const part = await loadSegment(file);
      await verifyMP4(part, ["moof", "mdat"]);
      parts.push(part);
    }
    const blob = new Blob(parts, { type });
    if (blob.size > limit) throw new Error("视频超过 100 MB。");
    return blob;
  }

  async function collect(url, request = fetch, decryptLocal) {
    const options = { request, decryptLocal, signal: AbortSignal.timeout(90_000) };
    const root = await playlist(url, options);
    if (!root.lines.some(line => line.startsWith("#EXT-X-STREAM-INF:"))) {
      return assemble(root, options, maximumBytes, "video/mp4");
    }
    const choices = variants(root.lines, root.url);
    let lastError;
    for (const entry of choices) {
      options.signal.throwIfAborted();
      try {
        const videoPlaylist = await playlist(entry.url, options);
        const audioPlaylist = entry.audio ? await playlist(entry.audio, options) : undefined;
        const video = await assemble(videoPlaylist, options, maximumBytes, "video/mp4");
        if (!audioPlaylist) return video;
        const audio = await assemble(audioPlaylist, options, maximumBytes - video.size, "audio/mp4");
        return { video, audio };
      } catch (error) {
        lastError = error;
        if (options.signal.aborted || error.code === "protected") throw error;
      }
    }
    throw lastError;
  }

  globalThis.designerNotchHLS = { collect, read, verifyMP4 };
})();
