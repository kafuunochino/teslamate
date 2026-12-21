import assert from "node:assert/strict";
import test from "node:test";
import {
  parseMapPoints,
  mountMapSize,
  routeSketch,
  toGCJ02,
  createAMapAdapter,
  createVehicleMapHook,
} from "../js/vehicle-map.mjs";

test("rejects missing, malformed and out-of-range positions without placing a car at zero", () => {
  for (const value of [
    "oops",
    "null",
    "{}",
    '[{"latitude":null,"longitude":30}]',
    '[{"latitude":"","longitude":30}]',
    '[{"latitude":true,"longitude":30}]',
    '[{"latitude":91,"longitude":30}]',
    '[{"latitude":30,"longitude":181}]',
  ]) {
    assert.deepEqual(parseMapPoints(value), []);
  }
  assert.deepEqual(
    parseMapPoints(
      '[{"latitude":"0","longitude":"0"},{"latitude":"39.9","longitude":"116.3"}]',
    ),
    [
      { latitude: 0, longitude: 0 },
      { latitude: 39.9, longitude: 116.3 },
    ],
  );
});

test("matches the existing mainland coordinate conversion and leaves source data unchanged", () => {
  const point = { latitude: 39.915, longitude: 116.404 };
  const converted = toGCJ02(point);
  assert.ok(Math.abs(converted[0] - 116.41024449916938) < 1e-9);
  assert.ok(Math.abs(converted[1] - 39.91640428150164) < 1e-9);
  assert.deepEqual(point, { latitude: 39.915, longitude: 116.404 });
  assert.deepEqual(
    toGCJ02({ latitude: 48.8566, longitude: 2.3522 }),
    [2.3522, 48.8566],
  );
});

function amap() {
  const calls = { markers: [], maps: [] };
  class Map {
    constructor(_canvas, options) {
      this.options = options;
      this.events = {};
      calls.maps.push(this);
    }
    on(name, callback) {
      this.events[name] = callback;
    }
    add() {}
    setZoomAndCenter(zoom, point) {
      this.zoom = zoom;
      this.center = point;
    }
    getBounds() {
      return { contains: () => false };
    }
    setCenter(point) {
      this.center = point;
    }
    setMapStyle() {
      assert.fail("embedded browsers may ignore or reject native map styles");
    }
    resize() {
      this.resized = true;
    }
    destroy() {
      this.destroyed = true;
    }
  }
  class Marker {
    constructor(options) {
      this.position = options.position;
      calls.markers.push(this);
    }
    setPosition(position) {
      this.position = position;
    }
  }
  return { sdk: { Map, Marker }, calls };
}

test("uses a stable base layer for CSS theming even when native styles are unsupported", () => {
  const { sdk, calls } = amap();
  const adapter = createAMapAdapter(
    sdk,
    {},
    { theme: "dark", ready() {}, failed() {} },
  );
  const first = { latitude: 39.915, longitude: 116.404 };
  const next = { latitude: 39.916, longitude: 116.405 };
  adapter.render([first]);
  adapter.render([next]);
  assert.equal(calls.maps.length, 1);
  assert.equal(calls.markers.length, 1);
  assert.deepEqual(calls.markers[0].position, toGCJ02(next));
  assert.equal(calls.maps[0].options.mapStyle, "amap://styles/normal");
  adapter.resize();
  adapter.destroy();
  assert.ok(calls.maps[0].resized);
  assert.ok(calls.maps[0].destroyed);
});

function environment() {
  const element = () => ({
    dataset: {},
    classList: { add() {} },
    setAttribute() {},
    append() {},
    replaceChildren() {},
  });
  const win = new EventTarget();
  win.setTimeout = () => 1;
  win.clearTimeout = () => {};
  win.location = { reload() {} };
  const doc = {
    createElement: element,
    documentElement: { dataset: { theme: "dark" } },
  };
  return { win, doc, element };
}

test("reads the newest position after asynchronous map startup and follows theme changes", async () => {
  const { win, doc, element } = environment();
  let resolve;
  const pending = new Promise((r) => {
    resolve = r;
  });
  const points = [],
    themes = [];
  let destroyed = false;
  const hook = createVehicleMapHook(
    (_canvas, options) => {
      assert.equal(options.theme, "dark");
      return {
        render(value) {
          points.push(value);
        },
        setTheme(value) {
          themes.push(value);
        },
        destroy() {
          destroyed = true;
        },
      };
    },
    { window: win, document: doc, fetchConfig: () => pending },
  );
  hook.el = element();
  hook.el.dataset.points = '[{"latitude":30,"longitude":110}]';
  hook.mounted();
  hook.el.dataset.points = '[{"latitude":31,"longitude":111}]';
  hook.updated();
  resolve({ provider: "openstreetmap" });
  await hook.loading;
  assert.deepEqual(points, [[{ latitude: 31, longitude: 111 }]]);
  doc.documentElement.dataset.theme = "light";
  win.dispatchEvent(new Event("themechange"));
  assert.deepEqual(themes, ["light"]);
  hook.destroyed();
  win.dispatchEvent(new Event("themechange"));
  assert.equal(themes.length, 1);
  assert.ok(destroyed);
});

test("does not create a map after navigating away while the SDK is loading", async () => {
  const { win, doc, element } = environment();
  let resolve;
  const pending = new Promise((r) => {
    resolve = r;
  });
  const { sdk, calls } = amap();
  const hook = createVehicleMapHook(() => assert.fail("unexpected fallback"), {
    window: win,
    document: doc,
    fetchConfig: async () => ({ provider: "amap" }),
    loadSDK: () => pending,
  });
  hook.el = element();
  hook.el.dataset.points = '[{"latitude":30,"longitude":110}]';
  hook.mounted();
  await Promise.resolve();
  hook.destroyed();
  resolve(sdk);
  await hook.loading;
  assert.equal(calls.maps.length, 0);
});

test("shows a recoverable error instead of silently falling back to a foreign provider", async () => {
  const { win, doc, element } = environment();
  const hook = createVehicleMapHook(() => assert.fail("unexpected fallback"), {
    window: win,
    document: doc,
    fetchConfig: async () => ({ provider: "amap" }),
    loadSDK: async () => {
      throw new Error("高德地图加载失败");
    },
  });
  hook.el = element();
  hook.mounted();
  await hook.loading;
  assert.equal(hook.statusText.textContent, "高德地图加载失败");
  assert.equal(hook.reload.hidden, false);
  hook.destroyed();
});

test("resizes maps through ResizeObserver and ignores notifications after teardown", async () => {
  const { win, doc, element } = environment();
  let notify,
    observed,
    disconnected = false,
    resized = 0;
  win.ResizeObserver = class {
    constructor(callback) {
      notify = callback;
    }
    observe(target) {
      observed = target;
    }
    disconnect() {
      disconnected = true;
    }
  };
  const hook = createVehicleMapHook(
    () => ({
      render() {},
      resize() {
        resized++;
      },
      destroy() {},
    }),
    {
      window: win,
      document: doc,
      fetchConfig: async () => ({ provider: "openstreetmap" }),
    },
  );
  hook.el = element();
  hook.mounted();
  notify();
  assert.equal(resized, 0);
  await hook.loading;
  assert.equal(observed, hook.el);
  notify();
  assert.equal(resized, 1);
  hook.destroyed();
  notify();
  assert.equal(resized, 1);
  assert.ok(disconnected);
});

test("falls back to window resize and removes the listener on navigation", async () => {
  const { win, doc, element } = environment();
  let resized = 0;
  const hook = createVehicleMapHook(
    () => ({
      render() {},
      resize() {
        resized++;
      },
      destroy() {},
    }),
    {
      window: win,
      document: doc,
      fetchConfig: async () => ({ provider: "openstreetmap" }),
    },
  );
  hook.el = element();
  hook.mounted();
  await hook.loading;
  win.dispatchEvent(new Event("resize"));
  assert.equal(resized, 1);
  hook.destroyed();
  win.dispatchEvent(new Event("resize"));
  assert.equal(resized, 1);
});

test("AMap keeps its theme target across LiveView refreshes and theme changes", async () => {
  const { win, doc, element } = environment();
  const { sdk, calls } = amap();
  const hook = createVehicleMapHook(() => assert.fail("unexpected fallback"), {
    window: win,
    document: doc,
    fetchConfig: async () => ({ provider: "amap" }),
    loadSDK: async () => sdk,
  });
  hook.el = element();
  hook.el.dataset.points = '[{"latitude":30,"longitude":110}]';
  hook.mounted();
  await hook.loading;
  calls.maps[0].events.complete();
  for (const theme of ["light", "dark", "light", "dark"]) {
    // LiveView merges server data attributes even on phx-update="ignore" roots.
    hook.el.dataset = { points: hook.el.dataset.points };
    doc.documentElement.dataset.theme = theme;
    win.dispatchEvent(new Event("themechange"));
    hook.updated();
    assert.equal(hook.canvas.dataset.mapProvider, "amap");
  }
  assert.equal(calls.maps.length, 1);
  assert.equal(calls.markers.length, 1);
  assert.equal(hook.status.hidden, true);
  hook.destroyed();
  assert.ok(calls.maps[0].destroyed);
});

test("retries only the map and ignores a late callback from the old adapter", async () => {
  const { win, doc, element } = environment();
  win.location.reload = () => assert.fail("must not reload the page");
  const adapters = [];
  const hook = createVehicleMapHook(
    (_canvas, options) => {
      const adapter = {
        options,
        render() {},
        destroy() {
          this.destroyed = true;
        },
      };
      adapters.push(adapter);
      return adapter;
    },
    {
      window: win,
      document: doc,
      fetchConfig: async () => ({ provider: "openstreetmap" }),
    },
  );
  hook.el = element();
  hook.el.dataset.points = JSON.stringify([{ latitude: 35, longitude: 121 }]);
  hook.mounted();
  await hook.loading;
  adapters[0].options.failed();
  assert.equal(hook.fallback.hidden, false);
  await hook.reload.onclick();
  assert.equal(adapters[0].destroyed, true);
  adapters[1].options.ready();
  adapters[0].options.failed();
  assert.equal(hook.status.hidden, true);
  assert.equal(hook.fallback.hidden, true);
  hook.el.dataset.points = "[]";
  hook.updated();
  assert.equal(hook.canvas.hidden, true);
  hook.destroyed();
});

test("a local route sketch is bounded and handles one point or crossing the date line", () => {
  const p = { latitude: 30, longitude: 179 };
  assert.equal(routeSketch([p]), "");
  assert.equal(routeSketch([p, p]), "");
  assert.equal(
    routeSketch([p, { ...p, longitude: -179 }]),
    "23.0,90.0 377.0,90.0",
  );
});

test("expanding a map keeps the live map node and escape restores keyboard focus", () => {
  const win = new EventTarget();
  const button = new EventTarget();
  const icon = {};
  let expanded = false;
  let focused = false;
  const el = {
    classList: {
      toggle(name, enabled) {
        assert.equal(name, "vehicle-map--expanded");
        expanded = enabled;
      },
      contains() {
        return expanded;
      },
    },
  };
  button.dataset = { exitLabel: "收起" };
  button.getAttribute = () => "展开";
  button.setAttribute = (key, value) => {
    button[key] = value;
  };
  button.querySelector = () => icon;
  button.focus = () => {
    focused = true;
  };
  const release = mountMapSize(el, button, win);
  button.dispatchEvent(new Event("click"));
  assert.equal(button["aria-label"], "收起");
  assert.equal(expanded, true);
  win.dispatchEvent(Object.assign(new Event("keydown"), { key: "Escape" }));
  assert.equal(button["aria-label"], "展开");
  assert.equal(expanded, false);
  assert.equal(focused, true);
  release();
  button.dispatchEvent(new Event("click"));
  assert.equal(expanded, false);
});
