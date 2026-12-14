import "./browser-media.js";

const media = globalThis.designerNotchMedia;
const notice = document.getElementById("notice");
const siteButtons = ["pick", "crop", "batch", "importPinterest"]
  .map(action => document.getElementById(action));
const commands = document.getElementById("commands");
const review = document.getElementById("batchReview");
const list = document.getElementById("batchList");
const back = document.getElementById("batchBack");
const selectAll = document.getElementById("batchSelectAll");
const confirm = document.getElementById("batchConfirm");
const count = document.getElementById("batchCount");
const empty = document.getElementById("batchEmpty");
let tab;
let batchToken;
let opener;
let checks = [];
let submitting = false;

function show(message) {
  notice.textContent = message;
  notice.hidden = !message;
}

async function command(action, options) {
  const reply = await chrome.runtime.sendMessage({ scope: "designer-notch", tabId: tab?.id, action, ...options });
  if (!reply?.ok) throw new Error(reply?.error || "当前页面无法使用网页收藏。");
  return reply;
}

async function run(action) {
  siteButtons.forEach(button => { button.disabled = true; });
  show("");
  try {
    await command(action);
    window.close();
  } catch (error) {
    show(error.message);
  } finally {
    siteButtons.forEach(button => { button.disabled = false; });
  }
}

function updateSelection() {
  const selected = checks.filter(check => check.checked).length;
  count.textContent = `已选 ${selected} / ${checks.length}`;
  selectAll.textContent = selected === checks.length ? "取消全选" : "全选";
  selectAll.disabled = submitting;
  back.disabled = submitting;
  confirm.disabled = submitting || selected === 0;
}

function makeItem({ id, kind, title, previewURL, drm }) {
  const row = document.createElement("li");
  const label = document.createElement("label");
  const check = document.createElement("input");
  check.type = "checkbox";
  check.value = String(id);
  checks.push(check);

  const type = kind === "video" ? "视频" : "图片";
  const thumbnail = document.createElement("span");
  thumbnail.className = "batch-thumbnail";
  thumbnail.setAttribute("aria-hidden", "true");
  const placeholder = document.createElement("span");
  placeholder.textContent = type;
  thumbnail.append(placeholder);
  if (previewURL) {
    const image = document.createElement("img");
    image.alt = "";
    image.loading = "lazy";
    image.referrerPolicy = "no-referrer";
    image.addEventListener("load", () => { placeholder.hidden = true; }, { once: true });
    image.addEventListener("error", () => image.remove(), { once: true });
    image.src = previewURL;
    thumbnail.append(image);
  }

  const details = document.createElement("span");
  const name = document.createElement("span");
  name.className = "batch-title";
  name.textContent = title;
  name.title = title;
  const kindLabel = document.createElement("span");
  kindLabel.className = "batch-kind";
  kindLabel.textContent = drm ? `${type} · DRM` : type;
  details.append(name, kindLabel);
  label.append(check, thumbnail, details);
  row.append(label);
  return row;
}

async function openReview(button) {
  const pinterest = button.id === "importPinterest";
  siteButtons.forEach(button => { button.disabled = true; });
  show("正在查找本页素材…");
  try {
    const { token, items } = await command("previewBatch", { pinterest });
    batchToken = token;
    opener = button;
    checks = [];
    const rows = document.createDocumentFragment();
    items.forEach(item => rows.append(makeItem(item)));
    list.replaceChildren(rows);
    list.scrollTop = 0;
    list.hidden = !items.length;
    confirm.hidden = !items.length;
    selectAll.hidden = !items.length;
    count.hidden = !items.length;
    empty.hidden = Boolean(items.length);
    empty.textContent = pinterest ? "本页没有已加载的 Pin 图片。" : "本页没有可收藏的素材。";
    commands.hidden = true;
    review.hidden = false;
    document.body.classList.add("reviewing");
    show("");
    updateSelection();
    back.focus();
  } catch (error) {
    show(error.message);
  } finally {
    siteButtons.forEach(button => { button.disabled = false; });
  }
}

list.addEventListener("change", updateSelection);
selectAll.addEventListener("click", () => {
  const select = checks.some(check => !check.checked);
  checks.forEach(check => { check.checked = select; });
  updateSelection();
});

back.addEventListener("click", () => {
  batchToken = undefined;
  checks = [];
  list.replaceChildren();
  document.body.classList.remove("reviewing");
  review.hidden = true;
  commands.hidden = false;
  show("");
  opener?.focus();
});

confirm.addEventListener("click", async () => {
  const ids = checks.filter(check => check.checked).map(check => Number(check.value));
  if (!ids.length || submitting) return;
  submitting = true;
  checks.forEach(check => { check.disabled = true; });
  updateSelection();
  show("");
  try {
    await command("saveBatch", { token: batchToken, ids });
    window.close();
  } catch (error) {
    show(error.message);
  } finally {
    submitting = false;
    checks.forEach(check => { check.disabled = false; });
    updateSelection();
  }
});

for (const button of siteButtons) {
  button.disabled = true;
  if (button.id === "batch" || button.id === "importPinterest") {
    button.addEventListener("click", () => openReview(button));
  } else {
    button.addEventListener("click", () => run(button.id));
  }
}

document.getElementById("importLocalHLS").addEventListener("click", async () => {
  try {
    await chrome.tabs.create({ url: chrome.runtime.getURL("local-hls.html") });
    window.close();
  } catch (error) { show(error.message); }
});

try {
  [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  const url = media.webURL(tab?.url);
  if (url) {
    document.getElementById("importPinterest").hidden = !media.pinterestPage(url);
    siteButtons.forEach(button => { button.disabled = false; });
  } else { show("请打开普通网页后使用。"); }
} catch (error) { show(error.message); }
