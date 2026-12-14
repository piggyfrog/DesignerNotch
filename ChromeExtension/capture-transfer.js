(() => {
  if (globalThis.designerNotchTransfer) return;

  const chunkSize = 192 * 1024;
  const maximumBytes = 100_000_000;

  function encode(bytes) {
    let binary = "";
    for (let index = 0; index < bytes.length; index += 8192) {
      binary += String.fromCharCode(...bytes.subarray(index, index + 8192));
    }
    return btoa(binary);
  }

  async function sendCapture(request, media, send) {
    if (!media) return send({ op: "url", request });
    const tracks = !(media instanceof Blob);
    const blobs = tracks ? [media.video, media.audio] : [media];
    if (!blobs.every(blob => blob instanceof Blob && blob.size > 0)) throw new Error("视频或音频数据不完整。");
    const byteCount = blobs.reduce((total, blob) => total + blob.size, 0);
    if (byteCount > maximumBytes) throw new Error("文件超过 100 MB。");
    const mime = blobs[0].type;
    if (tracks) {
      try {
        await send({ op: "beginTracks", request: { ...request, byteCount, mime, audioByteCount: blobs[1].size } });
      } catch (error) {
        if (/无法读取 Chrome|无效的收藏请求|格式不正确|correct format|invalid format/i.test(error.message)) {
          throw new Error("请将设计岛更新到 0.14.20 或更高版本后再保存分轨视频。");
        }
        throw error;
      }
    } else {
      await send({ op: "begin", request: { ...request, byteCount, mime } });
    }
    for (const blob of blobs) {
      for (let start = 0; start < blob.size; start += chunkSize) {
        const bytes = new Uint8Array(await blob.slice(start, start + chunkSize).arrayBuffer());
        await send({ op: "chunk", data: encode(bytes) });
      }
    }
    return send({ op: "finish" });
  }

  globalThis.designerNotchTransfer = { sendCapture };
})();
