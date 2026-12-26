export const $ = (selector, root = document) => root.querySelector(selector);

export function el(tag, attrs = {}, ...children) {
  const node = document.createElement(tag);
  for (const [key, value] of Object.entries(attrs)) {
    if (key === "class") node.className = value;
    else if (key.startsWith("on")) node.addEventListener(key.slice(2), value);
    else if (value !== undefined && value !== null && value !== false)
      node.setAttribute(key, value === true ? "" : String(value));
  }
  node.append(...children.flat().filter((child) => child !== null && child !== undefined));
  return node;
}

export async function api(path, method = "GET", data) {
  const headers = { Accept: "application/json", "X-CSRF-Protection": "1" };
  const init = { method, headers, credentials: "same-origin", cache: "no-store" };
  if (data instanceof FormData) init.body = data;
  else if (data !== undefined) {
    headers["Content-Type"] = "application/json";
    init.body = JSON.stringify(data);
  }
  const response = await fetch(path, init);
  const result = response.status === 204 ? {} : await response.json().catch(() => ({}));
  if (!response.ok) {
    const fallback = {
      400: "提交内容有误",
      401: "请重新登录",
      403: "无权执行此操作",
      404: "记录不存在",
      409: "数据已更新或已有待处理指令",
      413: "文件太大",
      429: "操作过于频繁",
      503: "服务暂不可用",
    };
    const detail = typeof result.error === "string" ? result.error : null;
    const error = new Error((fallback[response.status] || "请求失败") + (detail ? " · " + detail : ""));
    error.status = response.status;
    throw error;
  }
  return result;
}

export function notice(message = "", error = false) {
  const node = $("#page-status") || $("#login-status");
  node.textContent = message;
  node.classList.toggle("error", error);
}

export async function run(fn, button) {
  if (button?.dataset.busy) return;
  if (button) {
    button.dataset.busy = "1";
    button.disabled = true;
  }
  try {
    await fn();
  } catch (error) {
    notice(error.message || "请求失败，请稍后重试", true);
  } finally {
    if (button) {
      delete button.dataset.busy;
      button.disabled = false;
    }
  }
}

export function confirmAction(title, message) {
  const dialog = $("#confirm-dialog");
  if (dialog.open) return Promise.resolve(false);
  $("#confirm-title").textContent = title;
  $("#confirm-message").textContent = message;
  dialog.returnValue = "cancel";
  return new Promise((resolve) => {
    dialog.addEventListener("close", () => resolve(dialog.returnValue === "confirm"), { once: true });
    dialog.showModal();
  });
}

export function empty(title, text = "") {
  return el("div", { class: "empty" }, el("b", {}, title), text ? el("span", {}, text) : null);
}

export function formatTime(value) {
  if (!value) return "—";
  const raw = typeof value === "number" ? (value < 1e12 ? value * 1000 : value) : value;
  const date = new Date(
    typeof raw === "string" && /^\d{4}-\d\d-\d\d \d\d:/.test(raw) ? raw.replace(" ", "T") + "Z" : raw,
  );
  return Number.isNaN(date.valueOf()) ? "—" : date.toLocaleString("zh-CN", { hour12: false });
}

export function deviceName(d) {
  return d?.name || (d ? (d.role === "preview" ? "预演设备 " : "正式设备 ") + d.id.slice(0, 8) : "未知设备");
}

export function appearanceConfirmation(device) {
  const { appearanceControl, reportedAppearance, save } = device;
  if (!reportedAppearance) return "等待 Mac 上报外观";
  const applied = reportedAppearance.appliedAppearanceVersion;
  const { mode, version } = appearanceControl;
  if (applied < 0) return "等待 Mac 应用";
  if (applied < version) return "等待 Mac 应用，上次上报 v" + applied;
  if (applied > version) return "Mac 上报版本 v" + applied + " 与指令不一致";
  if (save) {
    const expectedStage = !save.adopted ? "carrier" : mode === "auto" ? save.actualStage : mode;
    if (reportedAppearance.displayStage !== expectedStage) return "版本已确认，上报外观与目标不符";
  }
  return "Mac 已确认指令版本";
}
