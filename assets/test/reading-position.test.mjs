import assert from "node:assert/strict";
import test from "node:test";
import {
  keepReadingPosition,
  watchDashboard,
} from "../js/reading-position.mjs";

function environment(type = "reload", offset = 900) {
  const win = new EventTarget();
  const doc = { querySelector: () => doc };
  win.performance = { getEntriesByType: () => [{ type }] };
  win.setTimeout = () => 1;
  win.clearTimeout = () => {};
  win.history = {
    state: { id: "LV-1", scroll: offset },
    replaceState(state) {
      this.state = state;
    },
  };
  win.scrollY = 0;
  win.scrollTo = ({ top }) => {
    win.scrollY = top;
  };
  return { win, doc };
}

test("a reload restores the same entry and keeps LiveView history metadata", () => {
  const { win, doc } = environment();
  keepReadingPosition(win, doc);
  assert.equal(win.scrollY, 900);
  win.scrollY = 380;
  win.dispatchEvent(new Event("pagehide"));
  assert.deepEqual(win.history.state, { id: "LV-1", scroll: 380 });
});

test("fresh navigations, back/forward and non-dashboard pages are left alone", () => {
  for (const type of ["navigate", "back_forward", "reload"]) {
    const { win, doc } = environment(type);
    if (type === "reload") doc.querySelector = () => null;
    keepReadingPosition(win, doc);
    assert.equal(win.scrollY, 0);
  }
});

test("a reader scrolling while the dashboard loads cancels late repositioning", () => {
  const { win, doc } = environment();
  win.scrollTo = () => {};
  keepReadingPosition(win, doc);
  win.dispatchEvent(new Event("touchstart"));
  win.scrollTo = () => assert.fail("scroll after touch");
  win.dispatchEvent(new Event("load"));
});

test("recover a collapsed dashboard without fighting a user's new position", () => {
  for (const interacted of [false, true]) {
    const { win } = environment();
    const hook = { el: { hasAttribute: () => true } };
    const watcher = watchDashboard(hook, win);
    win.scrollY = 600;
    watcher.beforeUpdate();
    win.scrollY = 0;
    watcher.updated();
    if (interacted) win.dispatchEvent(new Event("wheel"));
    watcher.beforeUpdate();
    hook.el.hasAttribute = () => false;
    watcher.updated();
    assert.equal(win.scrollY, interacted ? 0 : 600);
    watcher.destroy();
  }
});

test("waits for a missing report fragment once without moving on later automatic updates", () => {
  const { win, doc } = environment("navigate");
  win.location = { hash: "#trip-list" };
  let rendered = false;
  let moved = 0;
  doc.getElementById = (id) =>
    id === "trip-list" && rendered && { scrollIntoView: () => moved++ };
  keepReadingPosition(win, doc);
  const event = new Event("phx:navigate");
  event.detail = { patch: false, pop: false };
  win.dispatchEvent(event);
  win.dispatchEvent(new Event("phx:page-loading-stop"));
  assert.equal(moved, 0);
  rendered = true;
  win.dispatchEvent(new Event("phx:page-loading-stop"));
  win.dispatchEvent(new Event("phx:page-loading-stop"));
  assert.equal(moved, 1);
});
