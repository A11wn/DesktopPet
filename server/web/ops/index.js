import { $, el, api, notice, run, confirmAction, empty, formatTime, deviceName, appearanceConfirmation } from "./common.js";
import { openStudio, hasUnsavedDraft } from "./studio.js";

const pages = {
  overview: ["设备概览", "查看雪糕的云存档、成长进度与外观设置。"],
  gifts: ["礼盒投递", "为指定设备准备留言和礼物，也可以先在预演设备上试拆。"],
  studio: ["内容工作台", "编辑回忆站草稿，在右侧预览，确认后发布。"],
  audit: ["操作审计", "核对管理员对设备和工作区做过的变更。"],
  simulation: ["双机模拟", "切换两台模拟设备，预演独立的外观指令和礼盒投递。"],
  settings: ["工作室设置", "管理通行暗号、通知渠道和养成维护指令。"],
};
const stages = {
  carrier: "待开箱",
  kitten: "幼年期",
  youth: "青年期",
  adult: "成年期",
  auto: "随成长自动显示",
};
const operations = {
  appearance: "外观指令",
  deliver_gift: "礼盒投递",
  inherit: "存档继承",
  profile: "设备档案",
  grant: "补发亲密度",
  previewLevel: "预演等级",
  previewReset: "重置预演",
  adjust: "养成维护",
};
const thresholds = [0, 1, 20, 100, 220, 400, 600, 816];
const titles = [
  "初次见面",
  "初次相识",
  "暗中观察",
  "熟悉彼此",
  "黏人小猫",
  "朝夕相伴",
  "形影不离",
  "专属偏爱",
];
let devices = [],
  selectedId = "",
  page = "",
  loadNumber = 0,
  giftLoad = 0,
  auditLoad = 0;
const selected = () => devices.find((d) => d.id === selectedId);
const pathFor = (id, suffix = "") => "/api/admin/devices/" + encodeURIComponent(id) + suffix;
const findDevice = (id) => devices.find((d) => d.id === id);
const formAt = (id) => $(id).elements;
const roleName = (d) => (d.role === "preview" ? "预演设备" : "正式设备");

function setupLogin() {
  $("#login-form").addEventListener("submit", (event) => {
    event.preventDefault();
    const form = event.currentTarget;
    run(async () => {
      await api("/api/admin/login", "POST", { password: form.elements.password.value });
      form.reset();
      location.reload();
    }, event.submitter);
  });
}

function choice(select, items, previous, placeholder = "请选择设备") {
  select.replaceChildren(...items.map((d) => el("option", { value: d.id }, deviceName(d))));
  if (!items.length || placeholder)
    select.prepend(el("option", { value: "" }, items.length ? placeholder : "暂无已配对设备"));
  const value = items.some((d) => d.id === previous) ? previous : "";
  select.value = value || (placeholder ? "" : items[0]?.id || "");
}

function selectionMenus() {
  const gifts = formAt("#gift-form"),
    inherit = formAt("#inherit-form");
  choice(gifts.target, devices, gifts.target.value || selectedId, "");
  choice($("#gifts-device"), devices, $("#gifts-device").value || selectedId, "");
  choice(inherit.source, devices, inherit.source.value || selectedId, "请选择来源设备");
  choice(inherit.target, devices, inherit.target.value, "请选择接收设备");
  choice(formAt("#audit-form").device, devices, formAt("#audit-form").device.value, "全部设备");
  choice(formAt("#adjust-form").target, devices, formAt("#adjust-form").target.value || selectedId, "");
  $("#send-gift").disabled = !devices.length;
  $("#preview-gift").disabled = !devices.some((d) => d.role === "preview");
  toggleAdjustment();
}

function metric(value, label) {
  return el("div", {}, el("small", {}, label), el("b", {}, String(value ?? "—")));
}

function overview() {
  $("#device-count").textContent = devices.length;
  $("#save-count").textContent = devices.filter((d) => d.save).length;
  $("#gift-count").textContent = devices.reduce(
    (n, d) => n + (Array.isArray(d.pendingGifts) ? d.pendingGifts.length : Number(d.pendingGifts) || 0),
    0,
  );
  const list = $("#device-list"),
    d = selected();
  list.replaceChildren(
    ...devices.map((device) => {
      const button = el(
        "button",
        { type: "button", class: "device-item", "aria-pressed": String(device.id === selectedId) },
        el("span", { class: "device-avatar" }, device.role === "preview" ? "预" : "猫"),
        el(
          "span",
          {},
          el("b", {}, deviceName(device)),
          el("small", {}, roleName(device) + (device.primary ? " · 主关注" : "")),
        ),
      );
      button.onclick = () => {
        selectedId = device.id;
        overview();
      };
      return button;
    }),
  );
  if (!devices.length) list.append(empty("还没有配对设备", "桌宠启用云存档并完成配对后会出现在这里。"));
  const details = $("#growth-details");
  details.replaceChildren();
  $("#profile-edit").hidden = !d;
  $("#appearance-card").hidden = !d;
  $("#profile-title").textContent = d ? deviceName(d) : "等待第一份养成档案";
  $("#profile-note").textContent = d
    ? roleName(d) + (d.primary ? " · 主关注" : "")
    : "已配对设备的雪糕会在这里留下成长进度。";
  if (!d) {
    details.append(empty("暂无养成数据"));
    return;
  }
  const save = d.save;
  const online = d.online === true ? "在线" : d.online === false ? "离线" : "未共享";
  const desired = d.appearanceControl?.mode || "auto";
  formAt("#appearance-form").mode.value = desired;
  const version = d.appearanceControl.version;
  const reported = d.reportedAppearance;
  $("#appearance-status").textContent = stages[desired] + " · 指令 v" + version + " · " + appearanceConfirmation(d);
  details.append(
    el(
      "div",
      { class: "card-title" },
      el("h2", {}, "养成进度"),
      el("span", { class: "tag" }, "连接状态 · " + online),
    ),
  );
  if (!save) {
    details.append(empty("尚未同步云存档", "设备首次发送养成数据后显示。"));
    return;
  }
  const level = Number(save.level),
    score = Number(save.intimacy),
    max = thresholds[level + 1] ?? 816;
  const percent =
    level === 7
      ? 100
      : Math.max(0, Math.min(100, (100 * (score - thresholds[level])) / (max - thresholds[level])));
  const progress = el("progress", {
    class: "progress",
    max: 100,
    value: percent,
    "aria-label": "本级亲密度进度",
  });
  details.append(
    el(
      "div",
      { class: "record-head" },
      el("b", {}, "Lv." + level + " · " + (titles[level] || "")),
      el("b", {}, score + " / " + max),
    ),
    progress,
    el(
      "div",
      { class: "growth-grid" },
      metric(stages[save.actualStage], "真实时期"),
      metric(reported ? stages[reported.displayStage] : "等待上报", "上次同步外观"),
      metric(save.drawQuota?.remaining, "可用抽奖"),
      metric("Lv." + (save.maxUnlockedLevel ?? level), "最高解锁"),
    ),
  );
  if (save.todayCounts) {
    const c = save.todayCounts;
    details.append(
      el(
        "div",
        { class: "record" },
        el(
          "p",
          {},
          "今日额度　摸头 " +
            c.petHead +
            "/3　喂食 " +
            c.feed +
            "/2　添水 " +
            c.water +
            "/1　陪玩 " +
            c.play +
            "/1",
        ),
      ),
    );
  }
  if (online !== "未共享" && (d.mode || d.appVersion)) {
    const mode = { desktop: "桌面", pinned: "置顶", sleeping: "睡眠" }[d.mode] || "";
    details.append(
      el(
        "p",
        { class: "hint" },
        ["设备共享状态", mode, d.appVersion ? "客户端 " + d.appVersion : ""].filter(Boolean).join(" · "),
      ),
    );
  }
}

async function refreshDevices() {
  const version = ++loadNumber;
  const result = await api("/api/admin/devices");
  if (version !== loadNumber) return;
  devices = result.devices || [];
  if (!findDevice(selectedId)) selectedId = (devices.find((d) => d.primary) || devices[0])?.id || "";
  selectionMenus();
  overview();
}

async function showPage(refresh = false) {
  const id = location.hash.slice(1);
  const next = Object.hasOwn(pages, id) ? id : "overview";
  page = next;
  $(".pages")
    .querySelectorAll(".page")
    .forEach((s) => (s.hidden = s.id !== next));
  $(".rail nav")
    .querySelectorAll("a")
    .forEach((a) => {
      if (a.hash === "#" + next) a.setAttribute("aria-current", "page");
      else a.removeAttribute("aria-current");
    });
  $("#page-title").textContent = pages[next][0];
  $("#crumb").textContent = pages[next][0];
  $("#page-description").textContent = pages[next][1];
  notice();
  if (next === "studio") {
    await openStudio(refresh);
    return;
  }
  if (next === "simulation") {
    simulationView();
    return;
  }
  await refreshDevices();
  if (page !== next) return;
  if (next === "gifts") await giftHistory();
  if (next === "audit") await auditHistory();
  if (next === "settings") await Promise.all([channels(), letterReceipts()]);
}

function submit(selector, handler) {
  $(selector).addEventListener("submit", (e) => {
    e.preventDefault();
    run(() => handler(e.target), e.submitter);
  });
}

function rewardRow(item = {}) {
  const id = el("input", {
    "aria-label": "奖励物品编号",
    maxlength: 128,
    placeholder: "物品编号",
    required: true,
  });
  const qty = el("input", { type: "number", min: 1, max: 9999, "aria-label": "数量", required: true });
  id.value = item.itemId || "";
  qty.value = item.quantity || 1;
  const row = el(
    "div",
    { class: "reward-row" },
    id,
    qty,
    el("button", { class: "mini", type: "button", onclick: () => row.remove() }, "移除"),
  );
  $("#reward-rows").append(row);
}

async function stableId(kind, payload) {
  const digest = new Uint8Array(
    await crypto.subtle.digest("SHA-256", new TextEncoder().encode(JSON.stringify(payload))),
  );
  const fingerprint = Array.from(digest, (n) => n.toString(16).padStart(2, "0")).join("");
  const key = "xuegao.operation." + kind;
  let record;
  try {
    record = JSON.parse(sessionStorage.getItem(key));
  } catch {}
  if (record?.fingerprint === fingerprint) return record.id;
  const id = crypto.randomUUID();
  sessionStorage.setItem(key, JSON.stringify({ fingerprint, id }));
  return id;
}

async function sendGift(form) {
  const f = form.elements,
    d = findDevice(f.target.value);
  if (!d) throw new Error("请选择投递设备");
  const data = {
    title: f.title.value.trim(),
    message: f.message.value.trim(),
    rewards: Array.from($("#reward-rows").children, (row) => {
      const [item, qty] = row.querySelectorAll("input");
      return { itemId: item.value.trim(), quantity: Number(qty.value) };
    }),
  };
  if (f.timing.value === "schedule") {
    const date = new Date(f.due.value);
    if (!Number.isFinite(date.valueOf()) || date.valueOf() <= Date.now())
      throw new Error("请选择未来的送达时间");
    data.deliverAt = date.toISOString();
  }
  if (
    !(await confirmAction(
      "确认投递礼盒",
      "将「" +
        data.title +
        "」发送至「" +
        deviceName(d) +
        "」" +
        (data.deliverAt ? "，送达时间 " + formatTime(data.deliverAt) : "，立即送达") +
        "。",
    ))
  )
    return;
  data.giftId = await stableId("gift", [d.id, data]);
  await api(pathFor(d.id, "/gifts"), "POST", data);
  sessionStorage.removeItem("xuegao.operation.gift");
  form.reset();
  $("#reward-rows").replaceChildren();
  form.elements.target.value = d.id;
  $("#schedule-row").hidden = true;
  f.due.required = false;
  $("#gifts-device").value = d.id;
  await giftHistory();
  notice("礼盒已提交至「" + deviceName(d) + "」。");
}

function copyGift(gift) {
  const f = formAt("#gift-form");
  f.title.value = gift.title;
  f.message.value = gift.message || "";
  f.timing.value = "now";
  f.due.required = false;
  $("#schedule-row").hidden = true;
  $("#reward-rows").replaceChildren();
  (gift.rewards || []).forEach(rewardRow);
  notice("已复制礼盒内容，请选择投递设备。");
  f.target.focus();
}

async function giftHistory() {
  const id = $("#gifts-device").value,
    box = $("#gift-history"),
    version = ++giftLoad;
  box.replaceChildren();
  if (!id) {
    box.append(empty("暂无设备礼盒"));
    return;
  }
  const data = await api(pathFor(id, "/gifts"));
  if (version !== giftLoad) return;
  for (const gift of data.gifts || []) {
    const future =
      gift.deliverAt &&
      new Date(typeof gift.deliverAt === "number" ? gift.deliverAt * 1000 : gift.deliverAt) > new Date();
    box.append(
      el(
        "div",
        { class: "record" },
        el(
          "div",
          { class: "record-head" },
          el("b", {}, gift.title),
          el("span", { class: "tag" }, gift.claimed ? "已领取" : future ? "待定时送达" : "待领取"),
        ),
        gift.message ? el("p", {}, gift.message) : null,
        gift.deliverAt ? el("small", {}, formatTime(gift.deliverAt)) : null,
        el(
          "div",
          { class: "actions" },
          el("button", { type: "button", class: "mini", onclick: () => copyGift(gift) }, "复制礼盒"),
        ),
      ),
    );
  }
  if (!box.children.length) box.append(empty("还没有礼盒", "本设备的投递记录会在这里显示。"));
}

async function auditHistory() {
  const version = ++auditLoad,
    f = formAt("#audit-form"),
    query = new URLSearchParams({ limit: 100 });
  if (f.device.value) query.set("deviceId", f.device.value);
  if (f.action.value) query.set("action", f.action.value);
  const data = await api("/api/admin/audit?" + query);
  if (version !== auditLoad) return;
  const box = $("#audit-rows");
  box.replaceChildren();
  for (const item of data.events || []) {
    const d = findDevice(item.targetId);
    box.append(
      el(
        "div",
        { class: "record" },
        el(
          "div",
          { class: "record-head" },
          el("b", {}, operations[item.action] || item.action),
          el("small", {}, formatTime(item.createdAt)),
        ),
        el(
          "p",
          {},
          [
            d ? deviceName(d) : item.targetId,
            typeof item.detail === "string" ? item.detail : JSON.stringify(item.detail || ""),
          ]
            .filter(Boolean)
            .join(" · "),
        ),
      ),
    );
  }
  if (!box.children.length) box.append(empty("没有匹配的操作记录"));
}

function toggleAdjustment() {
  const f = formAt("#adjust-form"),
    d = findDevice(f.target.value),
    preview = d?.role === "preview";
  for (const o of f.action.options) o.disabled = o.value !== "grant" && !preview;
  if (!preview && f.action.value !== "grant") f.action.value = "grant";
  $("#points-row").hidden = f.action.value !== "grant";
  f.points.required = f.action.value === "grant";
  $("#level-row").hidden = f.action.value !== "previewLevel";
}

// These two simulated devices never enter the live device collection or any API request.
const simulated = ["A", "B"].map((name) => ({
  name: "模拟设备 " + name,
  adopted: false,
  score: 0,
  mode: "auto",
  version: 0,
  gifts: 0,
  claimed: 0,
}));
let simulationId = 0;
function simulationView() {
  const d = simulated[simulationId],
    list = $("#sim-devices");
  list.replaceChildren(
    ...simulated.map((item, i) =>
      el(
        "button",
        {
          class: "device-item",
          type: "button",
          "aria-pressed": String(i === simulationId),
          onclick: () => {
            simulationId = i;
            simulationView();
          },
        },
        el("span", { class: "device-avatar" }, i ? "B" : "A"),
        el(
          "span",
          {},
          el("b", {}, item.name),
          el("small", {}, "外观 v" + item.version + " · " + item.gifts + " 个待领礼盒"),
        ),
      ),
    ),
  );
  const level = Math.max(
      0,
      thresholds.findLastIndex((n) => d.score >= n),
    ),
    real = !d.adopted ? "carrier" : level >= 5 ? "adult" : level >= 3 ? "youth" : "kitten";
  $("#sim-state").replaceChildren(
    el("div", { class: "record" }, el("h3", {}, d.name)),
    el(
      "div",
      { class: "growth-grid" },
      metric(d.score, "亲密度"),
      metric("Lv." + level, "等级"),
      metric(stages[real], "真实时期"),
      metric(stages[!d.adopted || d.mode === "auto" ? real : d.mode], "模拟显示"),
      metric("v" + d.version, "外观版本"),
      metric(d.claimed, "已领礼盒"),
    ),
  );
  $("#sim-adopt").disabled = d.adopted;
  $("#sim-score").disabled = !d.adopted || d.score === 816;
  $("#sim-claim").disabled = d.gifts === 0;
  $("#sim-mode").value = d.mode;
}

function setupSimulation() {
  $("#sim-adopt").onclick = () => {
    simulated[simulationId].adopted = true;
    simulationView();
  };
  $("#sim-score").onclick = () => {
    simulated[simulationId].score = Math.min(816, simulated[simulationId].score + 1);
    simulationView();
  };
  $("#sim-appearance").onclick = () => {
    const d = simulated[simulationId],
      mode = $("#sim-mode").value;
    if (mode !== d.mode) {
      d.mode = mode;
      d.version++;
    }
    simulationView();
  };
  $("#sim-send").onclick = () => {
    const d = simulated[Number($("#sim-target").value)];
    d.gifts++;
    simulationView();
    notice("模拟礼盒已投递给「" + d.name + "」。");
  };
  $("#sim-claim").onclick = () => {
    const d = simulated[simulationId];
    if (d.gifts) {
      d.gifts--;
      d.claimed++;
    }
    simulationView();
  };
}

async function channels() {
  const data = await api("/api/admin/notifications"),
    box = $("#channels");
  box.replaceChildren();
  for (const [key, label] of [
    ["bark", "Bark"],
    ["wecom", "企业微信机器人"],
  ]) {
    const state = data.channels?.[key] || {};
    const field = el("input", {
      type: "password",
      autocomplete: "new-password",
      placeholder: state.configured ? "已配置，留空保留原密钥" : "输入渠道密钥",
    });
    const enabled = el("input", { type: "checkbox" });
    enabled.checked = !!state.enabled;
    const save = el("button", { class: "subtle", type: "submit" }, "保存设置");
    const test = el(
      "button",
      { class: "mini", type: "button", disabled: !state.configured || !state.enabled },
      "发送测试",
    );
    const form = el(
      "form",
      { class: "channel" },
      el("h3", {}, label, el("span", { class: "tag" }, state.enabled ? "已启用" : "已关闭")),
      el("label", {}, key === "bark" ? "设备键" : "Webhook 密钥", field),
      el("label", { class: "check" }, enabled, "启用通知"),
      el("p", { class: "hint" }, "用于主动来信回执，以及主关注正式设备在自愿共享期间的升级提醒。"),
      el("div", { class: "actions" }, save, test),
    );
    form.onsubmit = (e) => {
      e.preventDefault();
      run(async () => {
        const payload = { channel: key, enabled: enabled.checked };
        if (field.value.trim()) payload.key = field.value.trim();
        await api("/api/admin/notifications", "PUT", payload);
        field.value = "";
        await channels();
        notice(label + " 设置已保存。");
      }, save);
    };
    test.onclick = () =>
      run(async () => {
        await api("/api/admin/notifications/test", "POST", { channel: key });
        notice(label + " 测试通知已发送。");
      }, test);
    box.append(form);
  }
}

async function letterReceipts() {
  const { receipts = [] } = await api("/api/admin/letter-receipts"),
    box = $("#letter-receipts");
  box.replaceChildren();
  for (const r of receipts)
    box.append(
      el(
        "div",
        { class: "record" },
        el("b", {}, "版本 " + r.version + " · " + r.count + " 份回执"),
        el("p", {}, "最近一次 " + formatTime(r.latestAt)),
      ),
    );
  if (!receipts.length) box.append(empty("暂无主动回执"));
}

function setup() {
  setupSimulation();
  $("#today").textContent = new Date().toLocaleDateString("zh-CN", {
    month: "long",
    day: "numeric",
    weekday: "long",
  });
  $("#refresh").onclick = (e) => run(() => showPage(true), e.currentTarget);
  window.addEventListener("hashchange", () => run(() => showPage()));
  // Refresh only the displayed overview, while controls aren't being edited.
  window.setInterval(() => {
    const savedMode = selected()?.appearanceControl?.mode || "auto";
    if (
      page === "overview" &&
      !document.hidden &&
      !document.querySelector("dialog[open]") &&
      formAt("#appearance-form").mode.value === savedMode &&
      !document.activeElement?.closest("input, select, textarea, #appearance-form")
    ) {
      run(refreshDevices);
    }
  }, 60_000);
  $("#logout").onclick = (e) =>
    run(async () => {
      if (hasUnsavedDraft() && !(await confirmAction("退出工作室", "草稿还有未保存的修改，确认退出？")))
        return;
      await api("/api/admin/logout", "POST", {});
      location.reload();
    }, e.currentTarget);
  const dialog = $("#device-dialog");
  $("[data-close]", dialog).onclick = () => dialog.close();
  $("#profile-edit").onclick = () => {
    const d = selected();
    if (!d) return;
    const f = formAt("#device-form");
    f.name.value = d.name || deviceName(d);
    f.role.value = d.role;
    f.primary.checked = !!d.primary;
    dialog.showModal();
  };
  submit("#device-form", async (form) => {
    const f = form.elements,
      d = selected();
    if (!d) return;
    await api(pathFor(d.id), "PATCH", {
      name: f.name.value.trim(),
      role: f.role.value,
      primary: f.primary.checked,
    });
    dialog.close();
    await refreshDevices();
    notice("设备档案已保存。");
  });
  submit("#appearance-form", async (f) => {
    const d = selected();
    if (!d) return;
    await api(pathFor(d.id, "/appearance"), "PUT", { mode: f.elements.mode.value });
    await refreshDevices();
    notice("外观指令已保存，等待设备同步。");
  });
  $("#add-reward").onclick = () => rewardRow();
  formAt("#gift-form").timing.onchange = (e) => {
    const show = e.target.value === "schedule";
    $("#schedule-row").hidden = !show;
    formAt("#gift-form").due.required = show;
  };
  $("#preview-gift").onclick = () => {
    const d = devices.find((d) => d.role === "preview");
    if (d) {
      formAt("#gift-form").target.value = d.id;
      notice("已选择预演设备「" + deviceName(d) + "」，确认内容后投递。");
    }
  };
  $("#gifts-device").onchange = () => run(giftHistory);
  submit("#gift-form", sendGift);
  submit("#audit-form", auditHistory);
  submit("#codes-form", async (form) => {
    const f = form.elements;
    if (f.passphrase.value !== f.confirm.value) throw new Error("两次输入的暗号不一致");
    if (!(await confirmAction("更换通行暗号", "该角色已有的会话将退出，需要使用新暗号重新登录。"))) return;
    await api("/api/admin/memory-codes", "POST", { role: f.role.value, passphrase: f.passphrase.value });
    form.reset();
    notice("通行暗号已更换。");
  });
  submit("#inherit-form", async (form) => {
    const f = form.elements,
      src = findDevice(f.source.value),
      dst = findDevice(f.target.value);
    if (!src || !dst || src.id === dst.id) throw new Error("请选择不同的来源设备和接收设备");
    if (dst.save && !f.overwrite.checked) throw new Error("接收设备已有存档，请确认允许覆盖");
    if (
      !(await confirmAction(
        "创建换机继承指令",
        "从「" + deviceName(src) + "」继承至「" + deviceName(dst) + "」。",
      ))
    )
      return;
    const data = { sourceDeviceId: src.id, confirmOverwrite: f.overwrite.checked };
    data.requestId = await stableId("inherit", [dst.id, data]);
    const out = await api(pathFor(dst.id, "/inherit"), "POST", data);
    sessionStorage.removeItem("xuegao.operation.inherit");
    f.overwrite.checked = false;
    notice("已创建 v" + out.version + " 继承指令，等待接收设备确认。");
  });
  const adj = formAt("#adjust-form");
  adj.target.onchange = adj.action.onchange = toggleAdjustment;
  submit("#adjust-form", async (form) => {
    const f = form.elements,
      d = findDevice(f.target.value);
    if (!d) throw new Error("请选择目标设备");
    const data = { action: f.action.value, confirmed: true };
    if (data.action === "grant") data.points = Number(f.points.value);
    if (data.action === "previewLevel") data.level = Number(f.level.value);
    if (
      !(await confirmAction(
        "创建养成维护指令",
        "对「" +
          deviceName(d) +
          "」执行" +
          f.action.selectedOptions[0].textContent +
          (data.points ? " " + data.points + " 分" : data.level !== undefined ? " Lv." + data.level : "") +
          "。",
      ))
    )
      return;
    data.requestId = await stableId("adjust", [d.id, data]);
    await api(pathFor(d.id, "/adjust"), "POST", data);
    sessionStorage.removeItem("xuegao.operation.adjust");
    notice("维护指令已创建，等待客户端确认。");
  });
  run(() => showPage());
}

if ($("#login-form")) setupLogin();
else setup();
