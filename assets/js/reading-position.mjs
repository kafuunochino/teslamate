// LiveView takes ownership of history.scrollRestoration. A browser reload
// (including a reconnect fallback) must keep the position for *this* entry.
// Never persist vehicle IDs or share an offset between tabs or routes.
export function keepReadingPosition(win, doc) {
  const { history } = win;
  const page = () => doc.querySelector(".platform-content [data-keep-scroll]");
  // Chromium can snapshot the entry before pagehide. Use LiveView's own
  // debounced scroll value as well as our final pagehide measurement.
  const saved = history.state?.scroll;
  const navigation = win.performance?.getEntriesByType?.("navigation")?.[0];
  const restore =
    navigation?.type === "reload" &&
    saved > 0 &&
    Number.isFinite(saved) &&
    page();

  const remember = () => {
    if (!page()) return;
    try {
      history.replaceState({ ...history.state, scroll: win.scrollY }, "");
    } catch {
      // Some embedded browsers disable history writes.
    }
  };
  win.addEventListener("pagehide", remember);
  // A LiveView redirect can commit the URL before handle_params has rendered
  // the list. Follow its explicit fragment once the report is actually there.
  let fragment;
  const cancelFragment = () => {
    fragment = null;
  };
  win.addEventListener("phx:navigate", ({ detail }) => {
    cancelFragment();
    if (!detail || detail.pop) return;
    if (detail.patch && !win.location.hash) remember();
    const id = win.location.hash.slice(1);
    if (["trip-list", "charge-list"].includes(id) && !doc.getElementById(id))
      fragment = id;
  });
  win.addEventListener("phx:page-loading-stop", () => {
    if (!fragment || win.location.hash !== "#" + fragment) return;
    const target = doc.getElementById(fragment);
    if (!target) return;
    cancelFragment();
    target.scrollIntoView({ block: "start", behavior: "instant" });
  });
  for (const event of ["wheel", "pointerdown", "touchstart", "keydown"])
    win.addEventListener(event, cancelFragment, { passive: true });

  if (!restore) return;
  const activity = [
    "wheel",
    "pointerdown",
    "touchstart",
    "keydown",
    "phx:navigate",
  ];
  const finish = () => {
    for (const event of activity) win.removeEventListener(event, finish);
    win.removeEventListener("phx:page-loading-stop", reposition);
    win.removeEventListener("load", reposition);
    win.clearTimeout(timeout);
  };
  const reposition = () => {
    if (page() !== restore) return finish();
    win.scrollTo({ top: saved, behavior: "instant" });
    if (Math.abs(win.scrollY - saved) < 1) finish();
  };
  const timeout = win.setTimeout(finish, 3000);
  for (const event of activity)
    win.addEventListener(event, finish, { passive: true });
  win.addEventListener("load", reposition);
  win.addEventListener("phx:page-loading-stop", reposition);
  reposition();
}

// A failed local read can temporarily remove the whole telemetry section.
// If it returns on the next tick, restore the reader's place unless they
// interacted with the error state or navigated to another route.
export function watchDashboard(hook, win) {
  let focus;
  const clear = () => {
    hook.readingPosition = null;
  };
  const cancel = () => {
    clear();
    focus = null;
  };
  const activity = [
    "wheel",
    "touchstart",
    "pointerdown",
    "keydown",
    "phx:navigate",
  ];
  for (const event of activity)
    win.addEventListener(event, cancel, { passive: true });
  return {
    // A rejoin can recreate a conditional field (e.g. a rate discount)
    // between mount and form recovery. Only remember a cursor, never text.
    disconnected() {
      const field = win.document.activeElement;
      if (
        !field?.id ||
        !field.form?.hasAttribute("data-keep-focus") ||
        !hook.el.contains(field)
      )
        return;
      focus = {
        id: field.id,
        form: field.form.id,
        row: field.form.dataset.charge,
        start: field.selectionStart,
        end: field.selectionEnd,
      };
    },
    reconnected() {
      const saved = focus;
      if (!saved) return;
      win.requestAnimationFrame(() => {
        if (focus !== saved) return;
        focus = null;
        const doc = win.document;
        const field = doc.getElementById(saved.id);
        if (
          doc.activeElement !== doc.body ||
          !field ||
          !hook.el.contains(field) ||
          field.form?.id !== saved.form ||
          field.form.dataset.charge !== saved.row ||
          !field.form.hasAttribute("data-keep-focus") ||
          field.disabled
        )
          return;
        field.focus({ preventScroll: true });
        if (saved.start != null && field.selectionStart != null)
          field.setSelectionRange(saved.start, saved.end);
      });
    },
    beforeUpdate() {
      if (win.scrollY > 0 && !hook.readingPosition)
        hook.readingPosition = win.scrollY;
    },
    updated() {
      if (hook.el.hasAttribute("data-read-error")) return;
      if (hook.readingPosition && win.scrollY === 0)
        win.scrollTo({ top: hook.readingPosition, behavior: "instant" });
      clear();
    },
    destroy() {
      cancel();
      for (const event of activity) win.removeEventListener(event, cancel);
    },
  };
}
