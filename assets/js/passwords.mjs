// These forms belong to static controller pages. Keep LiveView-owned DOM and
// CAPTCHA, token and API key fields untouched.
export function mountPasswordControls(win, doc) {
  const inputs = doc.querySelectorAll(
    '.auth-form input[type="password"], .account-page input[type="password"]',
  );
  for (const input of inputs) {
    if (input.disabled || input.closest(".password-control")) continue;
    let control = input.closest(".control");
    if (!control) {
      control = doc.createElement("div");
      input.before(control);
      control.append(input);
    }
    control.classList.add("password-control");
    const button = doc.createElement("button");
    button.type = "button";
    button.className = "password-toggle";
    if (input.id) button.setAttribute("aria-controls", input.id);
    const icon = doc.createElement("i");
    icon.setAttribute("aria-hidden", "true");
    button.append(icon);

    function reveal(visible) {
      input.type = visible ? "text" : "password";
      button.title = visible ? "隐藏密码" : "显示密码";
      button.setAttribute("aria-label", button.title);
      icon.className = visible
        ? "mdi mdi-eye-off-outline"
        : "mdi mdi-eye-outline";
    }
    reveal(false);
    button.addEventListener("click", () => reveal(input.type === "password"));
    const hide = () => reveal(false);
    doc.addEventListener("visibilitychange", () => {
      if (doc.hidden) hide();
    });
    win.addEventListener("pagehide", hide);
    input.form?.addEventListener("submit", hide);
    control.append(button);
  }
}
