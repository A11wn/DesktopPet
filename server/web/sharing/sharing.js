const ticket = new URLSearchParams(location.hash.slice(1)).get("ticket");
history.replaceState(null, "", location.pathname);
const status = document.querySelector("#result");
const buttons = [...document.querySelectorAll("button")];
const lock = value => buttons.forEach(button => { button.disabled = value; });
if (!ticket) { lock(true); status.textContent = "请从已配对的桌宠打开共享入口。"; }
buttons.forEach(button => button.addEventListener("click", async () => {
  lock(true);
  const enabled = button.id === "start";
  try {
    const response = await fetch("/api/pet/status-sharing", {method:"POST", headers:{"Content-Type":"application/json","X-CSRF-Protection":"1"}, body:JSON.stringify({ticket, enabled})});
    status.textContent = response.ok ? (enabled ? "已开始共享，一小时后自动结束。" : "共享已停止。") : "共享链接已失效，请从桌宠重新打开。";
  } catch { status.textContent = "网络连接失败，请重试。"; lock(false); }
}));
