import { $, el, api, notice, run, confirmAction, empty, formatTime } from "./common.js";

const blocks = { timeline: "时间轴", album: "相册", letter: "信件", sections: "自定义章节" };
const categories = ["觅食", "睡觉", "玩耍", "可爱"];
const previewRoutes = new Set(["/preview", "/preview/timeline", "/preview/keepsakes"]);
let activeCategory = categories[0],
  selectedMonth = "";
let content,
  version = 0,
  changes = false,
  media = [],
  history = [],
  bound = false,
  loading,
  busy = false,
  conflict = false;
let previewTimer,
  viewport = "desktop",
  pendingUploads = 0,
  uploadQueue = Promise.resolve();
const editor = () => $("#editor");
const btn = (label, fn, style = "mini") =>
  el("button", { type: "button", class: style, onclick: (e) => run(fn, e.currentTarget) }, label);
export const hasUnsavedDraft = () => changes;

function normalize(raw = {}) {
  const c = structuredClone(raw);
  for (const name of ["title", "intro", "startDate", "coverMediaId", "musicMediaId"]) c[name] ??= "";
  c.arrivalDate ??= "";
  c.birthDate ??= "";
  c.heroVideoId ??= "";
  c.monthPhotos ??= [];
  for (const name of ["timeline", "album", "sections", "hiddenBlocks"]) c[name] ??= [];
  c.letter = { title: "", body: "", signature: "", archive: [], ...c.letter };
  return c;
}

function updateState() {
  $("#draft-state").textContent =
    (version ? "草稿 v" + version : "初始草稿") +
    (conflict
      ? " · 版本冲突"
      : pendingUploads
        ? " · 正在上传素材"
        : changes
          ? " · 有未保存的修改"
          : " · 已同步");
  $("#save-draft").disabled = busy || pendingUploads > 0 || !content;
  $("#publish").disabled = busy || pendingUploads > 0 || !content || conflict;
}

function preview() {
  const frame = $("#preview");
  if (!content || !frame.contentWindow) return;
  try {
    if (previewRoutes.has(frame.contentWindow.location.pathname.replace(/\/$/, ""))) {
      frame.contentWindow.postMessage({ type: "xuegao-preview", content }, location.origin);
    }
  } catch {
    /* Ignore a frame that has left the administrator's origin. */
  }
}

function syncPreviewRoute() {
  const frame = $("#preview");
  try {
    const route = frame.contentWindow.location.pathname.replace(/\/$/, "");
    if (previewRoutes.has(route)) $("#preview-route").value = route;
  } catch {
    /* An untrusted navigation must never receive a draft. */
  }
  preview();
}

function changed() {
  changes = true;
  updateState();
  clearTimeout(previewTimer);
  previewTimer = setTimeout(preview, 85);
}

function resizePreview() {
  const surface = $(".preview-surface"),
    frame = $("#preview"),
    available = surface.clientWidth;
  if (!available) return;
  const width = viewport === "desktop" ? Math.max(1024, available) : Math.min(390, available);
  const ratio = Math.min(1, available / width),
    height = surface.clientHeight;
  frame.style.width = width + "px";
  frame.style.height = Math.ceil(height / ratio) + "px";
  frame.style.left = Math.max(0, (available - width * ratio) / 2) + "px";
  frame.style.transform = "scale(" + ratio + ")";
}

function bind() {
  if (bound) return;
  bound = true;
  const smallScreen = matchMedia("(max-width:760px)");
  const setSize = (size) => {
    viewport = size;
    for (const opt of $(".segmented").querySelectorAll("button"))
      opt.setAttribute("aria-pressed", String(opt.dataset.size === size));
    resizePreview();
  };
  setSize(smallScreen.matches ? "phone" : "desktop");
  smallScreen.addEventListener("change", (e) => setSize(e.matches ? "phone" : "desktop"));
  setMobileView("edit");
  $(".studio-mobile-tabs").addEventListener("click", (e) => {
    const tab = e.target.closest("button[data-mobile-view]");
    if (tab) setMobileView(tab.dataset.mobileView);
  });
  window.addEventListener("message", (e) => {
    if (
      e.origin === location.origin &&
      e.source === $("#preview").contentWindow &&
      (e.data?.type === "xuegao-ready" || e.data === "xuegao-ready")
    )
      syncPreviewRoute();
  });
  window.addEventListener("beforeunload", (e) => {
    if (changes) {
      e.preventDefault();
      e.returnValue = "";
    }
  });
  $(".segmented").addEventListener("click", (e) => {
    const b = e.target.closest("[data-size]");
    if (!b) return;
    setSize(b.dataset.size);
  });
  new ResizeObserver(resizePreview).observe($(".preview-surface"));
  $("#preview").addEventListener("load", syncPreviewRoute);
  $("#preview-route").onchange = (e) => {
    if (previewRoutes.has(e.target.value)) $("#preview").src = e.target.value;
  };
  $("#preview").src = "/preview";
  $("#save-draft").onclick = () => run(() => write("save"));
  $("#publish").onclick = () => run(() => write("publish"));
}

async function load() {
  const [draft, library, published] = await Promise.all([
    api("/api/admin/cms/draft"),
    api("/api/admin/media"),
    api("/api/admin/cms/history"),
  ]);
  version = draft.version;
  content = normalize(draft.content);
  media = library.items || [];
  history = published.versions || [];
  changes = false;
  conflict = false;
  draw();
  preview();
}

export async function openStudio(refresh = false) {
  bind();
  resizePreview();
  if (loading) return loading;
  if (busy || pendingUploads) return;
  if (content && !refresh) {
    preview();
    return;
  }
  if (changes && !(await confirmAction("重新载入草稿", "将放弃本页尚未保存的修改，重新读取服务器草稿。")))
    return;
  loading = load().finally(() => {
    loading = null;
  });
  return loading;
}

async function write(kind, sourceVersion) {
  if (!content || busy || pendingUploads) return;
  if (
    kind === "publish" &&
    !(await confirmAction("发布到回忆站", "访客将看到当前草稿。发布后可从历史版本恢复。"))
  )
    return;
  if (
    kind === "restore" &&
    !(await confirmAction(
      "恢复历史版本",
      "版本 " + sourceVersion + " 将作为新草稿载入。当前草稿中的修改会被替换。",
    ))
  )
    return;
  busy = true;
  editor().inert = true;
  updateState();
  try {
    if (kind === "restore") {
      const d = await api("/api/admin/cms/restore", "POST", { version, sourceVersion });
      version = d.version;
      content = normalize(d.content);
      changes = false;
      conflict = false;
      draw();
      preview();
      notice("历史版本已恢复到草稿，发布后对访客生效。");
      return;
    }
    if (kind === "save" || changes || !version) {
      const d = await api("/api/admin/cms/draft", "PUT", { version, content });
      version = d.version;
      content = normalize(d.content);
      changes = false;
      conflict = false;
    }
    if (kind === "publish") {
      const d = await api("/api/admin/cms/publish", "POST", { version });
      version = d.version;
      content = normalize(d.content);
      changes = false;
      conflict = false;
      notice("版本 " + d.publishedVersion + " 已发布。");
      draw();
      preview();
      history = (await api("/api/admin/cms/history")).versions || [];
    } else notice("草稿已保存。");
    draw();
    preview();
  } catch (error) {
    if (error.status === 409) {
      conflict = true;
      draw();
      throw new Error("草稿版本已变化。你的修改仍保留在本页，请先处理版本冲突。");
    }
    throw error;
  } finally {
    busy = false;
    editor().inert = false;
    updateState();
  }
}

function field(obj, key, label, kind = "text", max = 160) {
  const node =
    kind === "area"
      ? el("textarea", { rows: 3, maxlength: max })
      : el("input", { type: kind, maxlength: max });
  node.value = obj[key] || "";
  node.oninput = () => {
    obj[key] = node.value;
    changed();
  };
  return el("label", {}, label, node);
}
function toggle(label, on, apply) {
  const input = el("input", { type: "checkbox" });
  input.checked = on;
  input.onchange = () => {
    apply(input.checked);
    changed();
  };
  return el("label", { class: "check" }, input, label);
}
const mediaName = (m) =>
  m.caption || ({ video: "视频 ", image: "图片 ", audio: "音乐 " }[m.kind] || "素材 ") + m.id.slice(0, 8);
function mediaSelect(obj, key, label, kind, callback) {
  const select = el(
    "select",
    {},
    el("option", { value: "" }, key === "heroVideoId" ? "使用项目默认桌宠影片" : "不选择素材"),
    ...media
      .filter((m) => (kind === "album" ? ["image", "video"].includes(m.kind) : m.kind === kind))
      .map((m) => el("option", { value: m.id }, mediaName(m))),
  );
  select.value = obj[key] || "";
  select.onchange = () => {
    obj[key] = select.value;
    callback?.(media.find((m) => m.id === select.value));
    changed();
  };
  return el("label", {}, label, select);
}

function group(key, label, ...children) {
  return el(
    "details",
    { "data-group": key, class: "edit-group" },
    el("summary", {}, label),
    el("div", { class: "stack" }, ...children),
  );
}

function sectionToggle(key) {
  return toggle("在回忆站显示" + blocks[key], !content.hiddenBlocks.includes(key), (show) => {
    content.hiddenBlocks = content.hiddenBlocks.filter((v) => v !== key);
    if (!show) content.hiddenBlocks.push(key);
  });
}
function changeStructure(fn) {
  fn();
  changed();
  draw();
}

function entries(items, fields, newItem, addLabel, options = {}) {
  const container = el("div", { class: "stack" });
  const source = options.source || items;
  let dragging = null;
  function move(from, to) {
    if (from === to || to < 0 || to >= items.length) return;
    changeStructure(() => {
      const start = source.indexOf(items[from]),
        end = source.indexOf(items[to]);
      source.splice(end, 0, source.splice(start, 1)[0]);
    });
  }
  items.forEach((item, index) => {
    const up = btn("上移", () => move(index, index - 1));
    up.disabled = index === 0;
    const down = btn("下移", () => move(index, index + 1));
    down.disabled = index === items.length - 1;
    const drag = el(
      "span",
      { class: "drag-handle", draggable: "true", title: "拖动调整顺序", "aria-hidden": "true" },
      "⠿",
    );
    drag.ondragstart = (e) => {
      dragging = index;
      e.dataTransfer.effectAllowed = "move";
      e.dataTransfer.setData("text/plain", "xuegao-order");
    };
    drag.ondragend = () => (dragging = null);
    const remove = btn("移除", async () => {
      if (await confirmAction("移除条目", "将从当前草稿中移除这一项。保存并发布后，回忆站才会更新。"))
        changeStructure(() => source.splice(source.indexOf(item), 1));
    });
    const card = el(
      "div",
      { class: "entry" },
      ...fields(item),
      el("div", { class: "entry-actions" }, drag, up, down, remove),
    );
    card.ondragover = (e) => {
      if (dragging !== null) e.preventDefault();
    };
    card.ondrop = (e) => {
      if (dragging !== null) {
        e.preventDefault();
        move(dragging, index);
        dragging = null;
      }
    };
    container.append(card);
  });
  if (!newItem) return container;
  const add = btn(
    addLabel,
    () => {
      const item = newItem();
      if (item) changeStructure(() => source.push(item));
    },
    "subtle",
  );
  if (options.disabled) add.disabled = true;
  container.append(add);
  return container;
}

function albumEntry(m, category = activeCategory) {
  return {
    mediaId: m.id,
    kind: m.kind,
    caption: m.caption || "",
    category,
    hidden: false,
    featured: false,
  };
}
function timelineImages(item) {
  const records = [...new Set([item.mediaId, ...(item.mediaIds || [])].filter(Boolean))];
  const images = media.filter((m) => m.kind === "image");
  function setImages(ids) {
    item.mediaIds = ids;
    item.mediaId = ids[0] || "";
  }
  const picker = el(
    "select",
    { "aria-label": "添加章节图片" },
    el("option", { value: "" }, "选择要添加的图片"),
    ...images.filter((m) => !records.includes(m.id)).map((m) => el("option", { value: m.id }, mediaName(m))),
  );
  picker.disabled = records.length >= 12;
  picker.onchange = () => {
    if (picker.value) changeStructure(() => setImages([...records, picker.value]));
  };
  const list = el("div", { class: "stack" });
  records.forEach((id, index) => {
    const m = images.find((x) => x.id === id),
      up = btn("上移", () =>
        changeStructure(() => {
          const next = [...records];
          [next[index], next[index - 1]] = [next[index - 1], next[index]];
          setImages(next);
        }),
      );
    up.disabled = index === 0;
    list.append(
      el(
        "div",
        { class: "record-head" },
        el("small", {}, (index === 0 ? "主图 · " : "") + (m ? mediaName(m) : id.slice(0, 8))),
        el(
          "div",
          { class: "actions" },
          up,
          btn("移除", () => changeStructure(() => setImages(records.filter((x) => x !== id)))),
        ),
      ),
    );
  });
  return el("div", { class: "stack" }, el("label", {}, "章节图片（最多 12 张）", picker), list);
}
function mediaInput({
  label = "拖入素材，或选择文件",
  kinds = ["image", "video", "audio"],
  multiple = true,
  apply,
} = {}) {
  const accepted = {
    image: "image/jpeg,image/png,image/webp",
    video: "video/mp4,.mp4",
    audio: "audio/wav,audio/x-wav,.wav",
  };
  const input = el("input", {
    type: "file",
    multiple,
    accept: kinds.map((k) => accepted[k]).join(","),
  });
  const status = el("p", { class: "editor-status", "aria-live": "polite" });
  const progress = el("progress", { class: "progress", max: 100, value: 0, hidden: true });
  const zone = el("label", { class: "dropzone" }, label, input, progress, status);
  function enqueue(files) {
    if (busy || !files.length) return;
    if (!multiple && files.length !== 1) {
      notice("此处每次只接受一个文件。", true);
      return;
    }
    pendingUploads++;
    updateState();
    input.disabled = true;
    uploadQueue = uploadQueue
      .then(() => upload(files))
      .finally(() => {
        pendingUploads--;
        draw();
        preview();
      });
  }
  async function upload(files) {
    progress.hidden = false;
    let succeeded = 0;
    try {
      for (const file of files) {
        if (file.size > 64 * 1024 * 1024) throw new Error(file.name + " 超过 64 MB");
        const allowedExtensions = { image: /\.(png|jpe?g|webp)$/i, video: /\.mp4$/i, audio: /\.wav$/i };
        if (
          !kinds.some((kind) => file.type.startsWith(kind + "/") || allowedExtensions[kind].test(file.name))
        )
          throw new Error(file.name + " 的文件类型不适用于这一项。");
        status.textContent = "正在上传 " + (succeeded + 1) + "/" + files.length + " · " + file.name;
        progress.value = 0;
        const data = new FormData();
        data.set("file", file);
        data.set("caption", file.name.replace(/\.[^.]+$/, "").slice(0, 160));
        const m = await new Promise((resolve, reject) => {
          const xhr = new XMLHttpRequest();
          xhr.open("POST", "/api/admin/media");
          xhr.responseType = "json";
          xhr.setRequestHeader("X-CSRF-Protection", "1");
          xhr.upload.onprogress = (e) => {
            if (e.lengthComputable) progress.value = (100 * e.loaded) / e.total;
          };
          xhr.onload = () =>
            xhr.status >= 200 && xhr.status < 300 && xhr.response?.id
              ? resolve(xhr.response)
              : reject(new Error(file.name + " 上传失败 · " + (xhr.response?.error || xhr.status)));
          xhr.onerror = () => reject(new Error("网络中断，请重试 " + file.name));
          xhr.send(data);
        });
        media.unshift(m);
        if (!kinds.includes(m.kind)) throw new Error("该素材的实际类型不适用于这一项。");
        if (apply) {
          apply(m);
          changed();
        }
        succeeded++;
      }
      notice("已上传 " + succeeded + " 个素材" + (apply ? "并更新草稿。" : "。"));
    } catch (error) {
      notice((succeeded ? "已上传 " + succeeded + " 个素材。" : "") + error.message, true);
    }
  }
  input.onchange = () => enqueue(Array.from(input.files));
  zone.ondragover = (e) => {
    e.preventDefault();
    zone.classList.add("drag");
  };
  zone.ondragleave = () => zone.classList.remove("drag");
  zone.ondrop = (e) => {
    e.preventDefault();
    zone.classList.remove("drag");
    enqueue(Array.from(e.dataTransfer.files));
  };
  return zone;
}

function mediaLibrary() {
  const grid = el("div", { class: "media-grid" });
  for (const m of media) {
    const url = "/api/admin/media/" + encodeURIComponent(m.id);
    const thumb =
      m.kind === "audio"
        ? el("span", { class: "audio-thumb" }, "♫")
        : m.kind === "video"
          ? el("video", { src: url, preload: "none", muted: true, "aria-label": mediaName(m) })
          : el("img", { src: url + "?thumb=1", alt: "", loading: "lazy" });
    grid.append(
      el(
        "div",
        { class: "media-tile" },
        thumb,
        el("small", { title: mediaName(m) }, mediaName(m)),
        m.kind === "audio"
          ? btn(
              "设为配乐",
              () => {
                changeStructure(() => (content.musicMediaId = m.id));
                notice("已设为草稿背景音乐。");
              },
              "text",
            )
          : btn(
              "加入" + activeCategory,
              () => {
                changeStructure(() => content.album.push(albumEntry(m)));
                notice("已加入相册草稿。");
              },
              "text",
            ),
      ),
    );
  }
  return group(
    "media",
    "媒体库 · " + media.length,
    mediaInput(),
    media.length ? grid : empty("媒体库为空", "可上传 JPEG、PNG、WebP、MP4 或 WAV，单文件最大 64 MB。"),
  );
}

function conflictPanel() {
  return el(
    "div",
    { class: "conflict" },
    el("b", {}, "草稿版本冲突"),
    el("p", { class: "hint" }, "其他编辑已保存到服务器。可先下载本页草稿，再读取最新版本。"),
    el(
      "div",
      { class: "actions" },
      btn("下载本页草稿", () => {
        const blob = new Blob([JSON.stringify(content, null, 2)], { type: "application/json" }),
          url = URL.createObjectURL(blob);
        const a = el("a", { href: url, download: "雪糕回忆站草稿.json" });
        a.click();
        setTimeout(() => URL.revokeObjectURL(url), 1000);
      }),
      btn("载入最新草稿", async () => {
        if (pendingUploads) return;
        if (await confirmAction("载入服务器草稿", "将替换本页草稿。请先保存需要保留的修改。")) {
          await load();
          notice("已载入服务器最新草稿。");
        }
      }),
    ),
  );
}

function setMobileView(view) {
  $("#studio").dataset.mobileView = view;
  for (const tab of $(".studio-mobile-tabs").querySelectorAll("button")) {
    tab.setAttribute("aria-pressed", String(tab.dataset.mobileView === view));
  }
  resizePreview();
}

function openPreview(route) {
  if (!previewRoutes.has(route)) return;
  $("#preview-route").value = route;
  $("#preview").src = route;
  if (matchMedia("(max-width:760px)").matches) {
    setMobileView("preview");
    $(".studio-mobile-tabs").scrollIntoView({ block: "start" });
  }
}

function thumbnail(key, caption) {
  return el("img", {
    class: "edit-photo",
    src: "/api/admin/media/" + encodeURIComponent(key) + "?thumb=1",
    alt: caption || "",
    loading: "lazy",
  });
}

function monthlyEditor(c) {
  const months = [...c.monthPhotos].sort((a, b) => b.month.localeCompare(a.month));
  if (!selectedMonth) {
    const today = new Date();
    selectedMonth =
      months[0]?.month || today.getFullYear() + "-" + String(today.getMonth() + 1).padStart(2, "0");
  }
  const month = selectedMonth,
    record = c.monthPhotos.find((p) => p.month === month);
  const monthInput = el("input", {
    type: "month",
    value: month,
    pattern: "[0-9]{4}-(0[1-9]|1[0-2])",
    placeholder: "YYYY-MM",
  });
  monthInput.onchange = () => {
    if (!/^[0-9]{4}-(0[1-9]|1[0-2])$/.test(monthInput.value) || monthInput.value.startsWith("0000")) {
      monthInput.value = month;
      notice("请选择有效的年月。", true);
      return;
    }
    selectedMonth = monthInput.value;
    draw();
  };
  const chips = el("div", { class: "month-chips", "aria-label": "已有照片的月份" });
  for (const item of months) {
    const b = btn(item.month, () => {
      selectedMonth = item.month;
      draw();
    });
    b.setAttribute("aria-pressed", String(item.month === month));
    chips.append(b);
  }
  const replaceImage = (m) => {
    const saved = c.monthPhotos.find((p) => p.month === month);
    if (saved) saved.mediaId = m.id;
    else c.monthPhotos.push({ month, mediaId: m.id, caption: "" });
    c.monthPhotos.sort((a, b) => a.month.localeCompare(b.month));
  };
  const picker = el(
    "select",
    { "aria-label": "本月照片" },
    el("option", { value: "" }, "选择已上传的图片"),
    ...media.filter((m) => m.kind === "image").map((m) => el("option", { value: m.id }, mediaName(m))),
  );
  picker.value = record?.mediaId || "";
  picker.onchange = () => {
    const m = media.find((m) => m.id === picker.value);
    if (m) changeStructure(() => replaceImage(m));
    else picker.value = record?.mediaId || "";
  };
  const groupNode = group(
    "months",
    "月度成长轨迹 · " + c.monthPhotos.length + " 张",
    sectionToggle("timeline"),
    el("label", {}, "选择月份", monthInput),
    chips,
    record
      ? thumbnail(record.mediaId, record.caption)
      : el("p", { class: "hint" }, "该月还没有照片。每月可选一张，再次选择会替换本月图片。"),
    el("label", {}, "本月照片", picker),
    mediaInput({ label: "上传本月照片", kinds: ["image"], multiple: false, apply: replaceImage }),
    record ? field(record, "caption", "照片文字", "area", 1000) : null,
    record
      ? btn("移除该月照片", async () => {
          if (
            await confirmAction(
              "移除月度照片",
              "将从成长轨迹移除 " + month + " 的这张照片。素材仍保存在媒体库。",
            )
          )
            changeStructure(() => c.monthPhotos.splice(c.monthPhotos.indexOf(record), 1));
        })
      : null,
    btn("预览月度成长轨迹", () => openPreview("/preview/timeline"), "text"),
  );
  return groupNode;
}

function categorySelect(item) {
  const select = el("select", {}, ...categories.map((name) => el("option", { value: name }, name)));
  if (!categories.includes(item.category))
    select.prepend(el("option", { value: item.category }, item.category || "未分类"));
  select.value = item.category;
  select.onchange = () =>
    changeStructure(() => {
      item.category = select.value;
      item.featured = false;
    });
  return el("label", {}, "归入分类", select);
}

function coverChoice(c, item) {
  const control = el("input", { type: "checkbox", disabled: item.hidden });
  control.checked = !!item.featured;
  control.onchange = () =>
    changeStructure(() => {
      if (control.checked)
        c.album.filter((a) => a.category === item.category).forEach((a) => (a.featured = false));
      item.featured = control.checked;
    });
  return el("label", { class: "check" }, control, "设为此类封面");
}

function keepsakeEditor(c) {
  const tabBar = el("div", { class: "category-tabs", "aria-label": "相册分类" });
  for (const name of categories) {
    const b = btn(name, () => {
      activeCategory = name;
      draw();
    });
    b.setAttribute("aria-pressed", String(name === activeCategory));
    tabBar.append(b);
  }
  const category = activeCategory,
    rows = c.album.filter((item) => item.category === category);
  const mediaPicker = el(
    "select",
    { "aria-label": "添加到" + category },
    el("option", { value: "" }, "从媒体库中选择"),
    ...media.filter((m) => m.kind !== "audio").map((m) => el("option", { value: m.id }, mediaName(m))),
  );
  mediaPicker.onchange = () => {
    const m = media.find((m) => m.id === mediaPicker.value);
    if (m) changeStructure(() => c.album.push(albumEntry(m, category)));
  };
  return group(
    "keepsakes",
    "四格相册",
    sectionToggle("album"),
    tabBar,
    el("label", {}, "添加到「" + category + "」", mediaPicker),
    mediaInput({
      label: "上传到「" + category + "」",
      kinds: ["image", "video"],
      apply: (m) => c.album.push(albumEntry(m, category)),
    }),
    rows.length ? null : el("p", { class: "hint" }, "这个分类还没有内容。"),
    entries(
      rows,
      (item) => [
        item.kind === "image"
          ? thumbnail(item.mediaId, item.caption)
          : el("video", {
              class: "edit-photo",
              src: "/api/admin/media/" + encodeURIComponent(item.mediaId),
              controls: true,
              preload: "none",
            }),
        field(item, "caption", "照片／视频批注", "area", 1000),
        categorySelect(item),
        coverChoice(c, item),
        toggle("隐藏此项", !!item.hidden, (on) => {
          item.hidden = on;
          if (on) item.featured = false;
          draw();
        }),
      ],
      null,
      null,
      { source: c.album },
    ),
    btn("预览回忆珍藏", () => openPreview("/preview/keepsakes"), "text"),
  );
}

function draw() {
  const root = editor(),
    previous = new Set([...root.querySelectorAll("details[open]")].map((d) => d.dataset.group));
  if (!root.children.length) previous.add("cover");
  const c = content;
  const cover = group(
    "cover",
    "首页 · 陪伴日历",
    field(c, "arrivalDate", "到家日期", "date"),
    field(c, "birthDate", "破壳日期", "date"),
    mediaSelect(c, "heroVideoId", "首页循环视频", "video"),
    el("p", { class: "hint" }, "留空时使用项目自带的桌宠循环影片。"),
    mediaInput({
      label: "上传首页 MP4",
      kinds: ["video"],
      multiple: false,
      apply: (m) => (c.heroVideoId = m.id),
    }),
    btn("预览首页", () => openPreview("/preview"), "text"),
    group(
      "heading",
      "标题、介绍与配乐",
      field(c, "title", "首页标题"),
      field(c, "intro", "首页介绍", "area", 8000),
      mediaSelect(c, "musicMediaId", "背景配乐", "audio"),
    ),
  );
  const timeline = group(
    "timeline",
    "成长时间轴 · " + c.timeline.length,
    entries(
      c.timeline,
      (item) => [
        field(item, "date", "日期或时期", "text", 64),
        field(item, "title", "章节标题"),
        field(item, "body", "故事", "area", 8000),
        timelineImages(item),
      ],
      () => ({ date: "", title: "", body: "", mediaId: "", mediaIds: [] }),
      "添加时间轴章节",
    ),
  );
  const album = group(
    "album",
    "旧分类与未归档素材 · " + c.album.filter((item) => !categories.includes(item.category)).length,
    entries(
      c.album.filter((item) => !categories.includes(item.category)),
      (item) => [
        mediaSelect(item, "mediaId", "图片或视频", "album", (m) => {
          if (m) item.kind = m.kind;
        }),
        field(item, "caption", "照片／视频批注", "area", 1000),
        categorySelect(item),
        el(
          "div",
          { class: "actions" },
          toggle("精选置顶", !!item.featured, (on) => (item.featured = on)),
          toggle("隐藏", !!item.hidden, (on) => (item.hidden = on)),
        ),
      ],
      null,
      null,
      { source: c.album },
    ),
  );
  const letter = group(
    "letter",
    "彩蛋信与往期来信",
    sectionToggle("letter"),
    field(c.letter, "title", "信封标题"),
    field(c.letter, "body", "信件正文", "area", 20000),
    field(c.letter, "signature", "落款"),
    entries(
      c.letter.archive,
      (item) => [
        field(item, "title", "往期信标题"),
        field(item, "date", "日期", "text", 64),
        field(item, "body", "正文", "area", 20000),
        field(item, "signature", "落款"),
      ],
      () => ({ title: "", date: "", body: "", signature: "" }),
      "添加往期信",
    ),
  );
  const sections = group(
    "sections",
    "自定义章节 · " + c.sections.length,
    sectionToggle("sections"),
    entries(
      c.sections,
      (item) => [
        field(item, "title", "章节标题"),
        field(item, "body", "章节内容", "area", 16000),
        toggle("隐藏章节", !!item.hidden, (on) => (item.hidden = on)),
      ],
      () => ({ title: "", body: "", hidden: false }),
      "添加自定义章节",
    ),
  );
  const versions = group(
    "history",
    "发布历史 · " + history.length,
    ...(history.length
      ? history.map((item) =>
          el(
            "div",
            { class: "record" },
            el("b", {}, "v" + item.version + " · " + (item.title || "回忆站")),
            el("p", {}, formatTime(item.publishedAt) + (item.current ? " · 当前线上版本" : "")),
            btn("恢复到草稿", () => write("restore", item.version)),
          ),
        )
      : [empty("尚无已发布版本")]),
  );
  const archived = group(
    "archive",
    "收纳 · 旧版内容",
    group(
      "legacy-cover",
      "旧版首屏资料",
      field(c, "startDate", "旧版起始日期", "date"),
      mediaSelect(c, "coverMediaId", "旧版封面", "image"),
    ),
    timeline,
    album,
    letter,
    sections,
  );
  root.replaceChildren(
    ...[
      conflict ? conflictPanel() : null,
      cover,
      monthlyEditor(c),
      keepsakeEditor(c),
      mediaLibrary(),
      versions,
      archived,
    ].filter(Boolean),
  );
  for (const d of root.querySelectorAll("details")) d.open = previous.has(d.dataset.group);
  updateState();
}
