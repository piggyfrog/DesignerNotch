const localRoot = new URL("https://designer-notch-local.invalid/");

function sidecarPath(file) {
  const folderPath = file.webkitRelativePath;
  const parts = folderPath ? folderPath.split("/").slice(1) : [file.name];
  const relative = parts.map(part => encodeURIComponent(part)).join("/");
  return new URL(relative, localRoot).pathname;
}

function localRequest(files) {
  const indexed = new Map(files.map(file => [sidecarPath(file), file]));
  return async (value, { headers, signal } = {}) => {
    signal?.throwIfAborted();
    const address = new URL(value);
    if (address.origin !== localRoot.origin) throw new Error("请选择包含清单和分片的本地文件夹。");
    const file = indexed.get(address.pathname);
    if (!file) throw new Error("所选文件夹中缺少清单引用的分片。");
    if (!headers?.Range) return new Response(file, { headers: { "Content-Length": file.size } });
    const match = /^bytes=(\d+)-(\d+)$/.exec(headers.Range);
    const start = Number(match?.[1]);
    const end = Number(match?.[2]);
    if (!Number.isSafeInteger(start) || !Number.isSafeInteger(end) || end < start || end >= file.size) {
      throw new Error("本地分片的字节区间无效。");
    }
    return new Response(file.slice(start, end + 1), { status: 206, headers: {
      "Content-Length": end - start + 1, "Content-Range": `bytes ${start}-${end}/${file.size}`
    } });
  };
}

function initializationVector(explicit, sequence) {
  if (explicit !== undefined && !/^0x[0-9a-f]{1,32}$/i.test(explicit)) {
    throw new Error("清单里的 AES-128 初始化向量无效。");
  }
  if (explicit === undefined && (sequence == null || !/^\d+$/.test(String(sequence)))) {
    throw new Error("加密的 MP4 初始化分片需要显式初始化向量。");
  }
  const value = BigInt(explicit ?? sequence);
  if (value < 0n || value >= (1n << 128n)) throw new Error("清单里的媒体序列号超出范围。");
  const iv = new Uint8Array(16);
  for (let index = 0; index < iv.length; index++) {
    iv[index] = Number((value >> BigInt((15 - index) * 8)) & 255n);
  }
  return iv;
}

export async function importLocalHLS(files, playlist, keyFile) {
  if (!files.includes(playlist) || !/\.m3u8$/i.test(playlist.name)) throw new Error("请选择文件夹里的 HLS 清单。");
  if (keyFile.size !== 16) throw new Error("请选择内容方提供的 16 字节 AES-128 密钥文件。");
  const raw = new Uint8Array(await keyFile.arrayBuffer());
  let key;
  try { key = await crypto.subtle.importKey("raw", raw, "AES-CBC", false, ["decrypt"]); }
  finally { raw.fill(0); }
  let keyURI;
  const decrypt = async (blob, encryption, sequence) => {
    if (!encryption.uri || (keyURI !== undefined && keyURI !== encryption.uri)) {
      throw new Error("这个清单使用了多个密钥。请先向内容方取得可直接导出的文件。");
    }
    keyURI = encryption.uri;
    const iv = initializationVector(encryption.iv, sequence);
    try {
      const clear = await crypto.subtle.decrypt({ name: "AES-CBC", iv }, key, await blob.arrayBuffer());
      return new Blob([clear]);
    } catch {
      throw new Error("本地分片解密失败。请核对密钥文件和播放清单是否匹配。");
    }
  };
  const result = await designerNotchHLS.collect(new URL(sidecarPath(playlist), localRoot).href,
    localRequest(files), decrypt);
  if (keyURI === undefined) throw new Error("这个清单没有 AES-128 分片。请选择对应的加密清单。");
  return result;
}
