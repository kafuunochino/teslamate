import { initializeTheme } from "./theme.mjs";

const navbarBurger = document.querySelector(".navbar-burger");
if (navbarBurger) {
  navbarBurger.addEventListener("click", function () {
    const $target = document.getElementById(this.dataset.target);
    $target.classList.toggle("is-active");
    this.classList.toggle("is-active");
  });
}

const sidebar = document.getElementById("platform-sidebar");
const sidebarBackdrop = document.getElementById("sidebar-backdrop");
const sidebarOpen = document.getElementById("sidebar-open");
const sidebarClose = document.getElementById("sidebar-close");

const platformMain = document.querySelector(".platform-main");

function syncSidebarVisibility() {
  if (!sidebar) return;
  const hidden = !sidebar.classList.contains("is-open");
  if (hidden && sidebar.contains(document.activeElement)) {
    if (platformMain) platformMain.inert = false;
    sidebarOpen?.focus({ preventScroll: true });
  }
  sidebar.inert = hidden;
  sidebar.setAttribute("aria-hidden", String(hidden));
  sidebarOpen?.setAttribute("aria-expanded", String(!hidden));
  if (platformMain) platformMain.inert = !hidden;
}

syncSidebarVisibility();

function setSidebar(open) {
  if (!sidebar || !sidebarBackdrop) return;
  sidebar.classList.toggle("is-open", open);
  sidebarBackdrop.classList.toggle("is-open", open);
  document.documentElement.classList.toggle("is-clipped", open);
  syncSidebarVisibility();
  if (open) {
    sidebarClose?.focus({ preventScroll: true });
    const current = sidebar.querySelector(".is-active");
    if (current) current.parentElement.scrollTop = current.offsetTop - 186;
  }
}

document.addEventListener("keydown", (event) => {
  if (event.key === "Escape" && sidebar?.classList.contains("is-open")) {
    event.preventDefault();
    setSidebar(false);
  }
});

if (sidebarOpen) sidebarOpen.addEventListener("click", () => setSidebar(true));
if (sidebarClose)
  sidebarClose.addEventListener("click", () => setSidebar(false));
if (sidebarBackdrop)
  sidebarBackdrop.addEventListener("click", () => setSidebar(false));

// The root layout survives LiveView navigation, so update it when the URL changes.
function syncSidebarNavigation() {
  const path = window.location.pathname.replace(/\/+$/, "") || "/";

  // Read only the selection already authorized and rendered by the server.
  // Keep the car across report links without writing it to browser storage.
  const selection =
    document.querySelector("[data-current-car]")?.dataset.currentCar;
  const dashboard =
    /^\/(dashboard|driving|trips|battery|charging|analysis|calendar|sleep|controls|signals|journey|garage)$/;
  document
    .querySelectorAll(
      ".sidebar-nav a[href], [data-category], .section-switch a[href], .app-wordmark, .sidebar-brand a[href]",
    )
    .forEach((link) => {
      const target = new URL(link.href, window.location.href);
      const route = target.pathname.replace(/\/+$/, "") || "/";
      if (target.origin === window.location.origin && dashboard.test(route)) {
        if (selection && /^\d+$/.test(selection))
          target.searchParams.set("car", selection);
        else target.searchParams.delete("car");
        link.href = target.pathname + target.search + target.hash;
      }
      if (
        link.matches(".app-wordmark, [data-category]") ||
        link.closest(".sidebar-brand")
      )
        return;
      const active =
        target.origin === window.location.origin &&
        (path === route || (route !== "/" && path.startsWith(route + "/")));

      link.classList.toggle("is-active", active);
      if (active) link.setAttribute("aria-current", "page");
      else link.removeAttribute("aria-current");
    });
  let category = null;
  for (const nav of document.querySelectorAll("[data-subnav]")) {
    const here = nav.querySelector(".is-active");
    nav.hidden = !here;
    if (here) {
      category = nav.dataset.subnav;
      // Horizontal only. A vertical scroll here would reset the page on refresh.
      if (
        here.offsetLeft < nav.scrollLeft ||
        here.offsetLeft + here.offsetWidth > nav.scrollLeft + nav.clientWidth
      )
        nav.scrollLeft = Math.max(0, here.offsetLeft - 16);
    }
  }
  for (const link of document.querySelectorAll("[data-category]")) {
    const current = link.dataset.category === category;
    link.classList.toggle("is-active", current);
    if (current) link.setAttribute("aria-current", "page");
    else link.removeAttribute("aria-current");
  }
}

syncSidebarNavigation();
window.addEventListener("phx:navigate", () => {
  window.requestAnimationFrame(syncSidebarNavigation);
  setSidebar(false);
});

window.addEventListener("phx:page-loading-stop", syncSidebarNavigation);
window.addEventListener("vehicle-selected", syncSidebarNavigation);

for (const navDropdown of document.querySelectorAll(
  ".navbar-item.has-dropdown",
)) {
  navDropdown.addEventListener("click", function () {
    if (document.querySelector(".navbar-menu.is-active")) {
      this.classList.toggle("active");
    }
  });
}

// Open Statistics dashboard with the browser time zone
const statistics = document.querySelector("a[data-uid='1EZnXszMk']");
const tz = Intl && Intl.DateTimeFormat().resolvedOptions().timeZone;

if (statistics && tz)
  statistics.href = `${statistics.href}?var-timezone=${decodeURIComponent(tz)}`;

// Fix sticky hover on iOS
document.addEventListener("click", () => 0);

// Address dynamic viewport units on mobile
function setCustomVh() {
  let vh = window.innerHeight * 0.01;
  document.documentElement.style.setProperty("--vh", `${vh}px`);
}

window.addEventListener("resize", setCustomVh);
setCustomVh();

initializeTheme(window, document);

// Build results from the server-authorized navigation on every open. This
// keeps both permissions and the active car in sync without more requests.
const quickNav = document.getElementById("quick-nav");
if (quickNav?.showModal) {
  const input = document.getElementById("quick-nav-input");
  const results = document.getElementById("quick-nav-results");
  const empty = document.getElementById("quick-nav-empty");
  const open = document.getElementById("quick-nav-open");
  if (/Mac|iPad|iPhone/.test(navigator.platform))
    open.querySelector("kbd").textContent = "⌘ K";

  function filterPages() {
    const keyword = input.value.trim().toLowerCase();
    const links = [...document.querySelectorAll(".sidebar-nav a")];
    const matches = links.filter((link) =>
      [link.textContent.trim(), link.getAttribute("aria-label"), link.pathname]
        .join(" ")
        .toLowerCase()
        .includes(keyword),
    );
    results.replaceChildren(
      ...matches.map((link) => {
        const item = link.cloneNode(true);
        if (!item.textContent.trim())
          item.append(item.getAttribute("aria-label"));
        item.removeAttribute("class");
        item.addEventListener("click", () => quickNav.close());
        return item;
      }),
    );
    empty.hidden = matches.length > 0;
  }

  function showPages() {
    if (
      quickNav.open ||
      document.querySelector("dialog[open], .modal.is-active, #command-overlay")
    )
      return;
    setSidebar(false);
    input.value = "";
    filterPages();
    quickNav.showModal();
    input.focus({ preventScroll: true });
  }

  open.addEventListener("click", showPages);
  document
    .getElementById("quick-nav-close")
    .addEventListener("click", () => quickNav.close());
  input.addEventListener("input", filterPages);
  quickNav.addEventListener("click", (event) => {
    if (event.target === quickNav) quickNav.close();
  });
  quickNav.addEventListener("keydown", (event) => {
    if (event.isComposing) return;
    if (event.target === input && event.key === "Enter") {
      event.preventDefault();
      results.firstElementChild?.click();
    }
    if (["ArrowDown", "ArrowUp"].includes(event.key)) {
      event.preventDefault();
      const links = [input, ...results.querySelectorAll("a")];
      const offset = event.key === "ArrowDown" ? 1 : -1;
      links[
        (links.indexOf(document.activeElement) + offset + links.length) %
          links.length
      ].focus();
    }
  });
  document.addEventListener("keydown", (event) => {
    if ((event.ctrlKey || event.metaKey) && event.key.toLowerCase() === "k") {
      event.preventDefault();
      if (quickNav.open) quickNav.close();
      else showPages();
    }
  });
  window.addEventListener("phx:navigate", () => quickNav.close());
}
