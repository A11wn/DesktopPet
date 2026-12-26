"use strict";

const byId = id => document.getElementById(id);
const mode = document.body.dataset.mode;
const mediaBase = document.body.dataset.mediaBase;
const categories = [["觅食", "food"], ["睡觉", "sleep"], ["玩耍", "play"], ["可爱", "cute"]];
const calendar = new Intl.DateTimeFormat("en-CA", {
  timeZone: "Asia/Shanghai", year: "numeric", month: "2-digit", day: "2-digit",
});

function element(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text) node.textContent = text;
  return node;
}

function write(url, data) {
  const headers = { "X-CSRF-Protection": "1" };
  if (data !== undefined) headers["Content-Type"] = "application/json";
  return fetch(url, {
    method: "POST", headers, credentials: "same-origin", mode: "same-origin",
    referrerPolicy: "same-origin", body: data === undefined ? undefined : JSON.stringify(data),
  });
}

function setupGate() {
  const form = byId("gate-form");
  const input = byId("passphrase");
  const reveal = byId("reveal");
  const button = form.querySelector("[type=submit]");
  reveal.addEventListener("click", () => {
    const visible = input.type === "password";
    input.type = visible ? "text" : "password";
    reveal.textContent = visible ? "隐藏" : "显示";
    reveal.setAttribute("aria-pressed", String(visible));
  });
  form.addEventListener("submit", async event => {
    event.preventDefault();
    if (button.disabled) return;
    button.disabled = true;
    byId("gate-status").textContent = "正在打开…";
    try {
      const response = await write("/api/memory/login", { passphrase: input.value });
      if (response.ok) { location.reload(); return; }
      byId("gate-status").textContent = response.status === 429 ? "尝试次数较多，请稍后再试。" :
        response.status === 401 ? "暗号没有对上，再试一次吧。" : "暂时无法打开手账，请稍后重试。";
    } catch {
      byId("gate-status").textContent = "连接中断，请重新尝试。";
    }
    button.disabled = false;
    input.focus();
  });
  button.disabled = false;
}

function setupJournal() {
  const preview = mode === "preview";
  const page = document.body.dataset.page || "home";
  const mediaURL = id => typeof id === "string" && /^[a-zA-Z0-9_-]{1,128}$/.test(id) ? mediaBase + encodeURIComponent(id) : "";
  const list = value => Array.isArray(value) ? value.filter(row => row && typeof row === "object") : [];
  const word = value => typeof value === "string" ? value.trim() : "";
  const empty = text => element("p", "empty", text);
  let dayTimer, modalItems = [], index = 0, currentLetter = null;
  let version = null, role = document.body.dataset.role || "", deliveredVersion = null;
  let readingPublishedLetter = false;
  const lightbox = byId("lightbox");
  const letterDialog = byId("letter-dialog");
  const categoryDialog = byId("category-dialog");
  const audio = byId("soundtrack");
  const musicToggle = byId("music-toggle");

  function musicState() {
    musicToggle.setAttribute("aria-pressed", String(!audio.paused));
    byId("music-label").textContent = audio.paused ? "播放音乐" : "暂停音乐";
  }
  function setMusic(id) {
    const url = mediaURL(id);
    musicToggle.hidden = !url;
    if (url === (audio.getAttribute("src") || "")) return;
    audio.pause(); audio.muted = true;
    if (url) audio.setAttribute("src", url);
    else audio.removeAttribute("src");
    audio.load();
    musicState();
  }
  for (const name of ["play", "pause", "ended"]) audio.addEventListener(name, musicState);
  musicToggle.addEventListener("click", async () => {
    if (!audio.paused) { audio.pause(); return; }
    if (!audio.getAttribute("src")) return;
    try {
      audio.muted = false;
      await audio.play();
    } catch {
      audio.muted = true;
      byId("page-status").textContent = "这段音乐暂时无法播放。";
      musicState();
    }
  });

  const film = byId("home-film");
  const viewer = byId("film-viewer");
  const previewFrame = preview ? window.frameElement : null;
  const reduced = matchMedia("(prefers-reduced-motion: reduce)");
  let wantsFilm = !reduced.matches;
  let expanded = false, inlineView = false, changingView = false;
  const outsideViewer = [];

  function previewInsets() {
    if (!previewFrame) return;
    const frameRect = previewFrame.getBoundingClientRect();
    if (!frameRect.height) return;
    const scale = window.innerHeight / frameRect.height;
    const parentHeight = previewFrame.ownerDocument.documentElement.clientHeight;
    viewer.style.setProperty("--film-clipped-top", Math.max(0, -frameRect.top * scale) + "px");
    viewer.style.setProperty("--film-clipped-bottom", Math.max(0, (frameRect.bottom - parentHeight) * scale) + "px");
  }
  function stopPreviewTracking() {
    if (!previewFrame) return;
    const outer = previewFrame.ownerDocument.defaultView;
    outer.removeEventListener("scroll", previewInsets, true);
    outer.removeEventListener("resize", previewInsets);
  }
  function labelButton(button, label) {
    button.title = label;
    button.setAttribute("aria-label", label);
  }
  function filmState() {
    const button = byId("film-control");
    labelButton(button, film.error ? "重试播放" : film.paused ? "播放视频" : "暂停视频");
    button.dataset.icon = film.error ? "retry" : film.paused ? "play" : "pause";
    button.setAttribute("aria-pressed", String(!film.paused));
    const sound = byId("film-sound");
    labelButton(sound, film.muted ? "开启视频原声" : "关闭视频原声");
    sound.setAttribute("aria-pressed", String(!film.muted));
  }
  function setViewerState() {
    const active = inlineView || document.fullscreenElement === viewer;
    if (active === expanded) return;
    expanded = active;
    const button = byId("film-expand");
    button.setAttribute("aria-expanded", String(active));
    labelButton(button, active ? "退出放大" : "放大观看");
    viewer.setAttribute("role", active ? "dialog" : "group");
    document.documentElement.classList.toggle("film-inline", inlineView);
    if (previewFrame) {
      const outer = previewFrame.ownerDocument.defaultView;
      if (active) {
        previewInsets();
        outer.addEventListener("scroll", previewInsets, { capture: true, passive: true });
        outer.addEventListener("resize", previewInsets);
      } else {
        stopPreviewTracking();
        viewer.style.removeProperty("--film-clipped-top");
        viewer.style.removeProperty("--film-clipped-bottom");
      }
    }
    if (active) {
      viewer.setAttribute("aria-modal", "true");
      for (let current = viewer; current && current !== document.body; current = current.parentElement) {
        for (const sibling of current.parentElement.children) {
          if (sibling !== current && !sibling.inert) { sibling.inert = true; outsideViewer.push(sibling); }
        }
      }
    } else {
      viewer.removeAttribute("aria-modal");
      for (const sibling of outsideViewer.splice(0)) sibling.inert = false;
      viewer.dispatchEvent(new Event("viewerclose"));
    }
    button.focus({ preventScroll: true });
  }
  async function toggleViewer() {
    if (changingView) return;
    changingView = true;
    try {
      if (inlineView) { inlineView = false; setViewerState(); }
      else if (document.fullscreenElement === viewer) {
        try { await document.exitFullscreen(); } catch { /* The browser may already be leaving fullscreen. */ }
        setViewerState();
      }
      else {
        if (!preview && window.parent === window && document.fullscreenEnabled && viewer.requestFullscreen) {
          try { await viewer.requestFullscreen(); setViewerState(); return; }
          catch { /* Native fullscreen may be unavailable inside an embedded browser. */ }
        }
        inlineView = true; setViewerState();
      }
    } finally { changingView = false; }
  }
  function playWhenVisible() {
    if (document.hidden || !wantsFilm) film.pause();
    else if (film.readyState >= 1) film.play().catch(filmState);
  }
  if (film) {
    film.addEventListener("loadedmetadata", () => {
      byId("opening").dataset.orientation = film.videoHeight > film.videoWidth ? "portrait" : "landscape";
      if (film.videoWidth && film.videoHeight) film.parentElement.style.setProperty("--film-ratio", film.videoWidth + " / " + film.videoHeight);
      playWhenVisible();
    });
    for (const type of ["play", "pause", "error", "volumechange"]) film.addEventListener(type, filmState);
    byId("film-control").addEventListener("click", () => {
      wantsFilm = film.paused || Boolean(film.error);
      if (film.error) film.load();
      playWhenVisible();
    });
    byId("film-sound").addEventListener("click", () => {
      film.muted = !film.muted;
      if (!film.muted) {
        if (film.volume === 0) film.volume = 1;
        wantsFilm = true;
        playWhenVisible();
      }
      filmState();
    });
    byId("film-expand").addEventListener("click", toggleViewer);
    document.addEventListener("fullscreenchange", setViewerState);
    if (previewFrame) window.addEventListener("pagehide", stopPreviewTracking);
    document.addEventListener("keydown", event => {
      if (!expanded) return;
      if (event.key === "Escape") { event.preventDefault(); toggleViewer(); return; }
      if (event.key !== "Tab") return;
      const first = byId("film-control"), last = byId("film-expand");
      if (event.shiftKey && document.activeElement === first) { event.preventDefault(); last.focus(); }
      else if (!event.shiftKey && document.activeElement === last) { event.preventDefault(); first.focus(); }
    });
    document.addEventListener("visibilitychange", playWhenVisible);
    reduced.addEventListener("change", () => { wantsFilm = !reduced.matches; playWhenVisible(); });
  }
  function setFilm(content) {
    const custom = mediaURL(content.heroVideoId);
    const url = custom || "/assets/memory/home-loop.mp4";
    if (film.getAttribute("src") === url) return;
    byId("opening").dataset.orientation = custom ? "portrait" : "landscape";
    film.parentElement.style.removeProperty("--film-ratio");
    byId("film-caption").textContent = custom ? "雪糕 · 生活影像" : "雪糕 · 桌宠动画";
    film.muted = true;
    film.src = url;
    film.load();
    filmState();
  }

  function setAlbumDates(content, timelineVisible) {
    clearInterval(dayTimer);
    const raw = date => Date.parse(date + "T00:00:00Z");
    const validDay = value => typeof value === "string" && /^\d{4}-\d{2}-\d{2}$/.test(value) &&
      Number.isFinite(raw(value)) && new Date(raw(value)).toISOString().startsWith(value + "T") ? value : "";
    const arrival = validDay(content.arrivalDate);
    const birth = validDay(content.birthDate);
    let previousDay = "";
    const update = () => {
      const parts = Object.fromEntries(calendar.formatToParts(new Date()).map(item => [item.type, item.value]));
      const today = parts.year + "-" + parts.month + "-" + parts.day;
      if (today === previousDay) return;
      previousDay = today;
      if (page === "home") {
        for (const [key, date] of [["arrival", arrival], ["birth", birth]]) {
          const delta = date ? Math.round((raw(today) - raw(date)) / 86400000) : null;
          const count = byId(key + "-days");
          if (delta === null) count.textContent = "—";
          else count.replaceChildren(element("span", "day-prefix", delta < 0 ? "还有 " : "第 "), String(delta < 0 ? -delta : delta + 1));
          byId(key + "-unit").textContent = date ? " 天" : "";
          byId(key + "-date").hidden = !date;
          byId(key + "-date").dateTime = date;
          byId(key + "-date").textContent = date.replaceAll("-", ".");
        }
        byId("mark-year").textContent = parts.year;
        byId("mark-month").textContent = parts.month;
        byId("month-span").textContent = birth ? birth.slice(0, 7).replace("-", ".") + " — " + today.slice(0, 7).replace("-", ".") : "每月一张";
      } else if (page === "timeline") renderMonths(birth, today, timelineVisible ? list(content.monthPhotos) : [], timelineVisible);
    };
    update();
    dayTimer = setInterval(update, 30000);
  }

  function renderMonths(birth, today, photos, visible) {
    const target = byId("month-list");
    const intro = byId("month-intro");
    if (!visible) { intro.textContent = "这本月度相册暂未开放。"; target.replaceChildren(); return; }
    if (!birth) { intro.textContent = "等待破壳日期。"; target.replaceChildren(); return; }
    intro.textContent = "从 " + birth.slice(0, 7).replace("-", ".") + " 到 " + today.slice(0, 7).replace("-", ".") + "，每月一张。";
    const byMonth = new Map(photos.filter(row => mediaURL(row.mediaId)).map(row => [row.month, row]));
    const monthIndex = date => Number(date.slice(0, 4)) * 12 + Number(date.slice(5, 7)) - 1;
    const months = [], pictures = [];
    let grid;
    for (let i = monthIndex(birth); i <= monthIndex(today); i++) {
      const year = Math.floor(i / 12), month = i % 12 + 1;
      const key = year + "-" + String(month).padStart(2, "0");
      if (!grid || month === 1) {
        const group = element("section", "month-year");
        grid = element("ol", "month-grid");
        group.append(element("h2", "", String(year)), grid);
        months.push(group);
      }
      const photo = byMonth.get(key);
      const entry = element("li", photo ? "month-cell has-photo" : "month-cell");
      const time = element("time", "", month + " 月");
      time.dateTime = key;
      entry.append(time);
      if (photo) {
        const caption = word(photo.caption) || year + " 年 " + month + " 月";
        const position = pictures.length;
        pictures.push({ mediaId: photo.mediaId, caption, kind: "image" });
        const button = element("button", "month-photo");
        button.type = "button";
        button.setAttribute("aria-label", "查看 " + key + " 的照片，" + caption);
        const img = element("img"); img.alt = ""; img.src = mediaURL(photo.mediaId) + "?thumb=1"; img.loading = "lazy";
        button.append(img);
        if (word(photo.caption)) button.append(element("span", "", photo.caption));
        button.addEventListener("click", () => openGallery(pictures, position));
        entry.append(button);
      } else entry.append(element("span", "month-pending", "照片待补"));
      grid.append(entry);
    }
    target.replaceChildren(...months);
  }

  function renderTimeline(rows) {
    const target = byId("timeline-list");
    if (!rows.length) { target.replaceChildren(empty("第一段故事还没有写下。")); return; }
    const items = element("ol", "timeline-list");
    for (const row of rows) {
      const article = element("li", "timeline-entry");
      const date = element("time", "", word(row.date).replaceAll("-", "."));
      if (row.date) date.dateTime = row.date;
      const copy = element("div");
      if (word(row.title)) copy.append(element("h3", "", row.title));
      if (word(row.body)) copy.append(element("p", "prose", row.body));
      article.append(date, copy);
      const ids = [...new Set([row.mediaId, ...(Array.isArray(row.mediaIds) ? row.mediaIds : [])])].filter(mediaURL);
      if (ids.length) {
        const pictures = element("div", "timeline-pictures");
        const photos = ids.map(mediaId => ({mediaId, kind: "image", caption: word(row.title) || "时光轴配图"}));
        photos.forEach((photo, position) => {
          const button = element("button");
          button.type = "button";
          button.setAttribute("aria-label", "打开" + photo.caption + "，第 " + (position + 1) + " 张");
          const image = element("img");
          image.src = mediaURL(photo.mediaId) + "?thumb=1";
          image.alt = "";
          image.loading = "lazy";
          button.append(image);
          button.addEventListener("click", () => openGallery(photos, position));
          pictures.append(button);
        });
        article.append(pictures);
      }
      items.append(article);
    }
    target.replaceChildren(items);
  }

  function openGallery(items, position) {
    modalItems = items;
    showMedia(position);
  }

  function showMedia(position) {
    if (!modalItems.length) return;
    index = (position + modalItems.length) % modalItems.length;
    const row = modalItems[index];
    const video = row.kind === "video";
    const media = element(video ? "video" : "img");
    byId("light-title").textContent = word(row.caption) || (video ? "日常视频" : "相册照片");
    media.src = mediaURL(row.mediaId);
    if (video) { media.controls = true; media.playsInline = true; media.preload = "metadata"; }
    else media.alt = word(row.caption) || "相册照片";
    byId("light-media").replaceChildren(media);
    byId("light-count").textContent = (index + 1) + " / " + modalItems.length;
    byId("previous").disabled = byId("next").disabled = modalItems.length === 1;
    if (!lightbox.open) lightbox.showModal();
  }
  byId("previous").addEventListener("click", () => showMedia(index - 1));
  byId("next").addEventListener("click", () => showMedia(index + 1));
  lightbox.addEventListener("keydown", event => {
    if (event.target.tagName === "VIDEO") return;
    if (event.key === "ArrowLeft" || event.key === "ArrowRight") {
      event.preventDefault();
      showMedia(index + (event.key === "ArrowLeft" ? -1 : 1));
    }
  });
  lightbox.addEventListener("close", () => {
    if (!lightbox.open) byId("light-media").replaceChildren();
  });
  document.querySelectorAll("[data-close]").forEach(button => {
    button.addEventListener("click", () => button.closest("dialog").close());
  });

  function renderCards(target, items) {
    const cards = items.map((row, position) => {
      const video = row.kind === "video";
      const card = element("button", "album-card");
      card.type = "button";
      const caption = word(row.caption) || (video ? "查看视频" : "查看照片");
      card.setAttribute("aria-label", (video ? "打开视频，" : "打开照片，") + caption);
      const media = element(video ? "video" : "img");
      if (video) {
        media.preload = "metadata"; media.playsInline = true; media.muted = true;
        media.src = mediaURL(row.mediaId) + "#t=0.01";
      } else {
        media.src = mediaURL(row.mediaId) + "?thumb=1"; media.alt = ""; media.loading = "lazy";
      }
      media.setAttribute("aria-hidden", "true");
      card.append(media, element("span", "caption", caption));
      if (video) card.append(element("span", "video-mark", "视频"));
      card.addEventListener("click", () => openGallery(items, position));
      return card;
    });
    target.replaceChildren(...(cards.length ? cards : [empty("这个分类还没有发布照片或视频。首页封面是雪糕的桌宠示意图。")]));
  }

  function renderCategories(rows) {
    const cards = categories.map(([name, file]) => {
      const items = rows.filter(row => word(row.category) === name);
      const cover = items[0];
      const fallback = "/assets/memory/" + file + ".webp";
      const button = element("button", "category-card");
      button.type = "button";
      button.setAttribute("aria-label", "打开" + name + "，" + items.length + " 项");
      const photo = element("span", "category-image");
      const video = cover?.kind === "video";
      const image = element(video ? "video" : "img");
      if (video) {
        image.muted = true; image.playsInline = true; image.preload = "metadata"; image.poster = fallback;
        image.src = mediaURL(cover.mediaId) + "#t=0.01";
      } else {
        image.src = cover ? mediaURL(cover.mediaId) + "?thumb=1" : fallback;
        image.alt = cover ? "" : "雪糕桌宠示意图";
        image.loading = "lazy";
      }
      photo.append(image);
      const label = element("span", "category-label");
      label.append(element("strong", "", name));
      button.append(photo, label);
      button.addEventListener("click", () => {
        byId("category-title").textContent = name;
        renderCards(byId("category-items"), items);
        categoryDialog.showModal();
      });
      return button;
    });
    byId("category-grid").replaceChildren(...cards);
  }

  function receiptAvailability() {
    const allowed = !preview && role === "visitor" && readingPublishedLetter && Number.isInteger(version) && version > 0;
    byId("receipt-area").hidden = !allowed;
    byId("send-receipt").disabled = deliveredVersion === version && allowed;
    byId("receipt-status").textContent = allowed && deliveredVersion === version ? "回执已送达。" : "";
  }
  function openLetter(letter, isCurrent) {
    readingPublishedLetter = isCurrent;
    byId("opened-title").textContent = word(letter.title) || "一封来信";
    byId("opened-body").textContent = word(letter.body);
    byId("opened-signature").textContent = word(letter.signature);
    receiptAvailability();
    letterDialog.showModal();
  }
  byId("send-receipt").addEventListener("click", async () => {
    if (preview || role !== "visitor" || !readingPublishedLetter || !letterDialog.open || !currentLetter ||
        !Number.isInteger(version) || version < 1 || deliveredVersion === version) return;
    const button = byId("send-receipt");
    if (button.disabled) return;
    button.disabled = true;
    try {
      const response = await write("/api/memory/letter-receipt", { version });
      if (response.ok) { deliveredVersion = version; byId("receipt-status").textContent = "回执已送达。"; return; }
      byId("receipt-status").textContent = response.status === 409 ? "来信已有更新，请刷新后阅读最新一封。" : "回执暂未送达，请稍后重试。";
    } catch { byId("receipt-status").textContent = "连接中断，可以重试。"; }
    button.disabled = false;
  });
  letterDialog.addEventListener("close", () => {
    if (!letterDialog.open) readingPublishedLetter = false;
  });

  function renderLetter(letter) {
    currentLetter = word(letter.body) ? letter : null;
    const target = byId("mailbox");
    target.replaceChildren();
    if (currentLetter) {
      const card = element("button", "mailbox-card");
      const envelope = element("span", "envelope");
      const wax = element("i", "wax");
      wax.append(element("i", "paw")); envelope.append(wax);
      envelope.setAttribute("aria-hidden", "true");
      const copy = element("span");
      copy.append(element("strong", "", word(letter.title) || "一封来信"), element("small", "", "轻触火漆，展开信纸"));
      card.type = "button";
      card.append(envelope, copy);
      card.addEventListener("click", () => openLetter(letter, true));
      target.append(card);
    }
    const archive = list(letter.archive).filter(row => word(row.body));
    if (archive.length) {
      const details = element("details", "archive");
      details.append(element("summary", "", "往期来信"));
      for (const row of archive) {
        const button = element("button", "text-action", [word(row.date), word(row.title) || "一封来信"].filter(Boolean).join(" · "));
        button.type = "button";
        button.addEventListener("click", () => openLetter(row, false));
        details.append(button);
      }
      target.append(details);
    }
  }

  function render(content = {}) {
    const hidden = new Set(Array.isArray(content.hiddenBlocks) ? content.hiddenBlocks : []);
    if (lightbox.open) lightbox.close();
    if (letterDialog.open) letterDialog.close();
    if (categoryDialog.open) categoryDialog.close();
    const title = word(content.title) || "雪糕的回忆手账";
    document.title = page === "home" ? title : (page === "timeline" ? "成长月轴" : "手账珍藏") + " · " + title;
    setMusic(content.musicMediaId);
    const rows = hidden.has("album") ? [] : list(content.album).filter(row => !row.hidden && mediaURL(row.mediaId))
      .sort((a, b) => Number(Boolean(b.featured)) - Number(Boolean(a.featured)));
    const legacy = rows.filter(row => !categories.some(([name]) => name === word(row.category)));
    const stories = hidden.has("timeline") ? [] : list(content.timeline).filter(row => !row.hidden);
    const letter = hidden.has("letter") ? {} : content.letter || {};
    const hasMail = Boolean(word(letter.body)) || list(letter.archive).some(item => word(item.body));
    const sections = hidden.has("sections") ? [] : list(content.sections).filter(row => !row.hidden);
    const hasKeepsakes = hasMail || legacy.length || stories.length || sections.length;
    byId("keepsakes-link").hidden = !hasKeepsakes;
    byId("timeline-link").hidden = hidden.has("timeline");
    if (page !== "keepsakes") setAlbumDates(content, !hidden.has("timeline"));
    if (page === "home") {
      const heading = byId("journal-title");
      if (title === "雪糕的回忆手账") heading.replaceChildren("雪糕的", element("span", "title-noun", "回忆手账"));
      else heading.textContent = title;
      byId("journal-intro").textContent = word(content.intro);
      byId("journal-intro").hidden = !word(content.intro);
      setFilm(content);
      byId("timeline").hidden = hidden.has("timeline");
      byId("album").hidden = hidden.has("album");
      if (!hidden.has("album")) renderCategories(rows);
    } else if (page === "keepsakes") {
      byId("timeline").hidden = !stories.length;
      if (stories.length) renderTimeline(stories);
      byId("album").hidden = !legacy.length;
      if (legacy.length) renderCards(byId("gallery"), legacy);
      byId("letter").hidden = !hasMail;
      if (hasMail) renderLetter(letter);
      byId("keepsakes-empty").hidden = Boolean(hasKeepsakes);
      byId("extra-sections").replaceChildren(...sections.map(row => {
        const section = element("section", "chapter extra-section");
        if (word(row.title)) section.append(element("h2", "", row.title));
        if (word(row.body)) section.append(element("p", "prose", row.body));
        return section;
      }));
    }
    byId("load-status").hidden = true;
    byId("retry-content").hidden = true;
    byId("chapters").hidden = false;
  }

  if (preview) {
    if (window.parent !== window) {
      window.addEventListener("message", event => {
        if (event.origin === location.origin && event.source === window.parent &&
            event.data?.type === "xuegao-preview" && event.data.content && typeof event.data.content === "object") {
          render(event.data.content);
        }
      });
      window.parent.postMessage({ type: "xuegao-ready", page }, location.origin);
    } else render();
    return;
  }

  let loading = false, checking = false, hasUpdate = false, updateNoticeTimer;
  const reading = () => expanded || (film && !film.paused && !film.muted) || lightbox.open || letterDialog.open || categoryDialog.open ||
    [...document.querySelectorAll("audio, video:not(#home-film)")].some(player => !player.paused && !player.ended);
  const refreshWhenIdle = () => {
    if (hasUpdate && !document.hidden && !reading()) loadContent(true);
  };

  async function loadContent(refresh = false) {
    if (loading || (refresh && (reading() || document.hidden))) return;
    loading = true;
    if (!refresh) {
      byId("retry-content").hidden = true;
      byId("load-status").hidden = false;
      byId("load-status").textContent = "正在翻开手账…";
    }
    try {
      const response = await fetch("/api/memory/content", { credentials: "same-origin", cache: "no-store" });
      if (refresh && (reading() || document.hidden)) return;
      if (response.status === 401) { location.reload(); return; }
      if (!response.ok) throw new Error();
      const data = await response.json();
      if (refresh && (reading() || document.hidden)) return;
      hasUpdate = false;
      if (refresh && data.version === version) return;
      version = data.version;
      render(data.content || {});
      if (refresh) {
        const notice = byId("version-status");
        notice.hidden = false;
        notice.textContent = "手账已更新。";
        clearTimeout(updateNoticeTimer);
        updateNoticeTimer = setTimeout(() => { notice.hidden = true; }, 4000);
      }
      if (!role) {
        const session = await fetch("/api/memory/session", { credentials: "same-origin", cache: "no-store" });
        if (session.ok) { role = (await session.json()).role; receiptAvailability(); }
      }
    } catch {
      if (!byId("chapters").hidden) return;
      byId("load-status").textContent = "暂时无法读取手账，请检查连接后重试。";
      byId("retry-content").hidden = false;
    } finally { loading = false; }
  }
  async function checkPublished() {
    if (document.hidden || checking || loading || version === null) return;
    checking = true;
    try {
      const response = await fetch("/api/memory/version", { credentials: "same-origin", cache: "no-store" });
      if (response.status === 401) hasUpdate = true;
      else if (response.ok) {
        const latest = (await response.json()).version;
        hasUpdate = Number.isInteger(latest) && latest !== version;
      }
      refreshWhenIdle();
    } catch { /* An interrupted connection can recover on the next visible check. */ }
    finally { checking = false; }
  }
  setInterval(checkPublished, 20000);
  document.addEventListener("visibilitychange", () => { if (!document.hidden) checkPublished(); });
  for (const dialog of [lightbox, letterDialog, categoryDialog]) dialog.addEventListener("close", refreshWhenIdle);
  if (viewer) viewer.addEventListener("viewerclose", refreshWhenIdle);
  if (film) for (const type of ["pause", "volumechange"]) film.addEventListener(type, refreshWhenIdle);
  audio.addEventListener("pause", refreshWhenIdle);
  audio.addEventListener("ended", refreshWhenIdle);
  byId("retry-content").addEventListener("click", () => loadContent());
  byId("logout").addEventListener("click", async event => {
    event.currentTarget.disabled = true;
    try {
      const response = await write("/api/memory/logout");
      if (response.ok || response.status === 401) { location.reload(); return; }
    } catch { /* Keep the current page available for retry. */ }
    byId("page-status").textContent = "暂时无法退出，请重试。";
    byId("logout").disabled = false;
  });
  loadContent();
}

if (mode === "gate") setupGate();
else setupJournal();
