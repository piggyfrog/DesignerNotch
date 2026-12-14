import { importLocalHLS } from "./local-hls-import.js";

const folder = document.getElementById("folder");
const playlist = document.getElementById("playlist");
const key = document.getElementById("key");
const save = document.getElementById("save");
const status = document.getElementById("status");
let files = [];
let playlists = [];
let running = false;

function updateForm() {
  folder.disabled = key.disabled = running;
  playlist.disabled = running || !playlists.length;
  save.disabled = running || !playlists.length || !key.files.length;
}

folder.addEventListener("change", () => {
  files = [...folder.files];
  playlists = files.filter(file => /\.m3u8$/i.test(file.name));
  playlist.replaceChildren();
  playlists.forEach((file, index) => {
    playlist.add(new Option(file.webkitRelativePath || file.name, String(index)));
  });
  status.textContent = playlists.length ? "" : "所选文件夹里没有 .m3u8 播放清单。";
  updateForm();
});

key.addEventListener("change", updateForm);
save.form.addEventListener("submit", async event => {
  event.preventDefault();
  if (save.disabled) return;
  running = true;
  updateForm();
  status.textContent = "正在处理本地分片…";
  let port;
  try {
    const selected = playlists[Number(playlist.value)];
    const title = selected.name.replace(/\.m3u8$/i, "");
    const payload = await importLocalHLS(files, selected, key.files[0]);
    key.value = "";
    status.textContent = "正在保存到灵感库…";
    port = chrome.runtime.connect({ name: "designer-notch.local-hls" });
    const send = designerNotchPortRequest(port, "设计岛接收端已断开，请重试。");
    const result = await designerNotchTransfer.sendCapture({ kind: "video", title }, payload, send);
    status.textContent = `已导入 ${result.title}。`;
  } catch (error) {
    status.textContent = error.message || "无法导入本地 HLS 视频。";
  } finally {
    port?.disconnect();
    running = false;
    updateForm();
  }
});
