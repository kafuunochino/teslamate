export function parseMapPoints(raw) {
  try {
    const points = JSON.parse(raw || "[]");
    if (!Array.isArray(points)) return [];
    return points
      .filter(
        (p) =>
          p &&
          ["number", "string"].includes(typeof p.latitude) &&
          ["number", "string"].includes(typeof p.longitude) &&
          String(p.latitude).trim() !== "" &&
          String(p.longitude).trim() !== "",
      )
      .map((p) => ({
        latitude: Number(p.latitude),
        longitude: Number(p.longitude),
      }))
      .filter(
        (p) =>
          Number.isFinite(p.latitude) &&
          Number.isFinite(p.longitude) &&
          Math.abs(p.latitude) <= 90 &&
          Math.abs(p.longitude) <= 180,
      );
  } catch {
    return [];
  }
}

// Display conversion only, matching the project's tm_wgs84_to_gcj02 SQL
// functions. Telemetry, exports and editable geofences remain in WGS84.
export function toGCJ02({ latitude: lat, longitude: lng }) {
  if (lng < 72.004 || lng > 137.8347 || lat < 0.8293 || lat > 55.8271)
    return [lng, lat];
  const pi = Math.PI;
  const x = lng - 105;
  const y = lat - 35;
  const common =
    ((20 * Math.sin(6 * x * pi) + 20 * Math.sin(2 * x * pi)) * 2) / 3;
  let dlat =
    -100 +
    2 * x +
    3 * y +
    0.2 * y * y +
    0.1 * x * y +
    0.2 * Math.sqrt(Math.abs(x));
  dlat +=
    common + ((20 * Math.sin(y * pi) + 40 * Math.sin((y * pi) / 3)) * 2) / 3;
  dlat +=
    ((160 * Math.sin((y * pi) / 12) + 320 * Math.sin((y * pi) / 30)) * 2) / 3;
  let dlng =
    300 + x + 2 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * Math.sqrt(Math.abs(x));
  dlng +=
    common + ((20 * Math.sin(x * pi) + 40 * Math.sin((x * pi) / 3)) * 2) / 3;
  dlng +=
    ((150 * Math.sin((x * pi) / 12) + 300 * Math.sin((x * pi) / 30)) * 2) / 3;
  const rad = (lat / 180) * pi;
  const magic = 1 - 0.00669342162296594323 * Math.sin(rad) ** 2;
  const sqrt = Math.sqrt(magic);
  dlat =
    (dlat * 180) /
    (((6378245 * (1 - 0.00669342162296594323)) / (magic * sqrt)) * pi);
  dlng = (dlng * 180) / ((6378245 / sqrt) * Math.cos(rad) * pi);
  return [lng + dlng, lat + dlat];
}

let sdk;
export function loadAMap(config, win = window, doc = document) {
  if (sdk) {
    if (sdk.key !== config.key)
      return Promise.reject(new Error("地图配置已更新，请重新加载页面"));
    return sdk.promise;
  }
  if (!config.key || config.service_host !== "/_AMapService")
    return Promise.reject(
      new Error("请在系统设置中保存高德地图 Key 和安全密钥"),
    );

  win._AMapSecurityConfig = {
    serviceHost: win.location.origin + config.service_host,
  };
  const script = doc.createElement("script");
  const callback = "__teslamateAMapReady";
  const promise = new Promise((resolve, reject) => {
    const timer = win.setTimeout(() => fail(), 15000);
    const fail = () => {
      win.clearTimeout(timer);
      script.remove();
      sdk = undefined;
      win[callback] = () => {};
      reject(new Error("高德地图加载失败，请检查网络、Key 和域名白名单"));
    };
    win[callback] = () => {
      if (!win.AMap?.Map) return fail();
      win.clearTimeout(timer);
      resolve(win.AMap);
    };
    script.onerror = fail;
    script.async = true;
    script.referrerPolicy = "strict-origin-when-cross-origin";
    script.src =
      "https://webapi.amap.com/maps?" +
      new URLSearchParams({
        v: "2.0",
        key: config.key,
        callback,
        plugin: "AMap.Scale,AMap.ToolBar",
      });
    doc.head.appendChild(script);
  });
  sdk = { key: config.key, promise };
  return promise;
}

export function createAMapAdapter(
  AMap,
  canvas,
  { mode, ready, failed, directional },
) {
  const map = new AMap.Map(canvas, {
    viewMode: "2D",
    zoom: 15,
    // Some embedded browsers render the map but ignore native map styles.
    // Keep one base style; CSS themes only the map layers from html[data-theme].
    mapStyle: "amap://styles/normal",
    scrollWheel: false,
    showIndoorMap: false,
  });
  map.on("complete", ready);
  map.on("error", failed);
  if (AMap.Scale) map.addControl(new AMap.Scale());
  if (AMap.ToolBar) map.addControl(new AMap.ToolBar({ position: "LT" }));
  let marker, route, start, end, focus;
  return {
    render(points) {
      const coordinates = points.map(toGCJ02);
      if (mode === "route" && coordinates.length > 1) {
        if (!route) {
          route = new AMap.Polyline({
            path: coordinates,
            strokeColor: "#078b78",
            strokeWeight: 5,
            strokeOpacity: 0.9,
          });
          start = new AMap.Marker({
            position: coordinates[0],
            title: "行程起点",
          });
          end = new AMap.Marker({
            position: coordinates.at(-1),
            title: "行程终点",
          });
          map.add([route, start, end]);
        } else {
          route.setPath(coordinates);
          start.setPosition(coordinates[0]);
          end.setPosition(coordinates.at(-1));
        }
        map.setFitView([route], true, [28, 28, 28, 28], 16);
      } else if (coordinates.length) {
        if (!marker) {
          marker = new AMap.Marker({
            position: coordinates[0],
            title: "车辆位置",
            ...(directional
              ? {
                  content: '<span class="vehicle-pointer"></span>',
                  anchor: "center",
                }
              : {}),
          });
          map.add(marker);
          map.setZoomAndCenter(15, coordinates[0], true);
        } else {
          marker.setPosition(coordinates[0]);
          if (!map.getBounds().contains(coordinates[0]))
            map.setCenter(coordinates[0], true);
        }
      }
    },
    focus(point) {
      if (!point) {
        if (focus) map.remove(focus);
        focus = null;
        return;
      }
      const position = toGCJ02(point);
      if (focus) focus.setPosition(position);
      else {
        focus = new AMap.Marker({
          position,
          title: "当前采样点",
          zIndex: 150,
          content: '<span class="route-focus-marker"></span>',
          anchor: "center",
        });
        map.add(focus);
      }
    },
    resize() {
      map.resize();
    },
    destroy() {
      map.destroy();
    },
  };
}

// Local, approximate equirectangular projection for a route sketch when
// the configured map provider cannot load. Coordinates never leave the page.
function projectRoute(points) {
  if (points.length < 2) return null;
  const { latitude, longitude } = points[0];
  const ratio = Math.cos((latitude * Math.PI) / 180);
  const offset = (p) => [
    (((p.longitude - longitude + 540) % 360) - 180) * ratio,
    latitude - p.latitude,
  ];
  const offsets = points.map(offset);
  const xs = offsets.map(([x]) => x);
  const ys = offsets.map(([, y]) => y);
  const x0 = Math.min(...xs);
  const y0 = Math.min(...ys);
  const width = Math.max(...xs) - x0;
  const height = Math.max(...ys) - y0;
  if (!width && !height) return null;
  const scale = Math.min(354 / width, 142 / height);
  return (point) => {
    const [x, y] = offset(point);
    return [
      200 + (x - x0 - width / 2) * scale,
      90 + (y - y0 - height / 2) * scale,
    ]
      .map((value) => value.toFixed(1))
      .join(",");
  };
}

export function routeSketch(points) {
  const project = projectRoute(points);
  return project ? points.map(project).join(" ") : "";
}

function localPreview(doc, points, mode) {
  const project = mode === "route" && projectRoute(points);
  const coordinates = project ? points.map(project).join(" ") : "";
  const preview = doc.createElement("div");
  preview.className = "vehicle-map__offline";
  if (coordinates) {
    const svg = doc.createElementNS("http://www.w3.org/2000/svg", "svg");
    svg.setAttribute("viewBox", "0 0 400 180");
    svg.setAttribute("aria-label", "行程轨迹示意图，无底图");
    svg.setAttribute("role", "img");
    const line = doc.createElementNS(svg.namespaceURI, "polyline");
    line.setAttribute("points", coordinates);
    line.setAttribute("fill", "none");
    line.setAttribute("stroke", "currentColor");
    line.setAttribute("stroke-width", "3");
    line.setAttribute("stroke-linejoin", "round");
    line.setAttribute("stroke-linecap", "round");
    svg.append(line);
    const path = coordinates.split(" ");
    for (const [point, color] of [
      [path[0], "#058771"],
      [path.at(-1), "#ed8348"],
    ]) {
      const [x, y] = point.split(",");
      const dot = doc.createElementNS(svg.namespaceURI, "circle");
      dot.setAttribute("cx", x);
      dot.setAttribute("cy", y);
      dot.setAttribute("fill", color);
      dot.setAttribute("stroke", "#ffffff");
      dot.setAttribute("stroke-width", "2");
      dot.setAttribute("r", "5");
      svg.append(dot);
    }
    const current = doc.createElementNS(svg.namespaceURI, "circle");
    current.setAttribute("fill", "#f5af42");
    current.setAttribute("stroke", "#102e2a");
    current.setAttribute("stroke-width", "2");
    current.setAttribute("r", "6");
    current.setAttribute("visibility", "hidden");
    svg.append(current);
    preview.focusPoint = (point) => {
      current.setAttribute("visibility", point ? "visible" : "hidden");
      if (point) {
        const [x, y] = project(point).split(",");
        current.setAttribute("cx", x);
        current.setAttribute("cy", y);
      }
    };
    preview.append(svg);
  } else if (points.length) {
    const pin = doc.createElement("i");
    pin.className = "mdi mdi-map-marker-radius-outline";
    const label = doc.createElement("span");
    const { latitude, longitude } = points.at(-1);
    label.textContent =
      latitude.toFixed(5) + "°, " + longitude.toFixed(5) + "°";
    preview.append(pin, label);
  }
  return preview;
}

// The map stays mounted while expanded, preserving its position and zoom.
// CSS expansion also works inside embedded browsers without Fullscreen API.
export function mountMapSize(el, button, win) {
  const enter = button.getAttribute("aria-label") || "放大地图";
  const exit = button.dataset.exitLabel || "缩小地图";
  const icon = button.querySelector(".mdi");
  const set = (expanded) => {
    el.classList.toggle("vehicle-map--expanded", expanded);
    button.setAttribute("aria-pressed", String(expanded));
    button.setAttribute("aria-label", expanded ? exit : enter);
    button.dataset.tooltip = expanded ? exit : enter;
    if (icon)
      icon.className = expanded
        ? "mdi mdi-fullscreen-exit"
        : "mdi mdi-fullscreen";
  };
  const toggle = () => set(!el.classList.contains("vehicle-map--expanded"));
  const dismiss = (event) => {
    if (!el.classList.contains("vehicle-map--expanded")) return;
    if (event.key === "Escape") {
      set(false);
      button.focus({ preventScroll: true });
    } else if (event.key === "Tab") {
      // Keep keyboard focus inside the visible map and its close control.
      const items = Array.from(
        el.querySelectorAll("a[href], button:not(:disabled), [tabindex='0']"),
      ).filter((node) => node.getClientRects().length);
      const next = event.shiftKey ? items.at(-1) : items[0];
      const edge = event.shiftKey ? items[0] : items.at(-1);
      if (event.target === edge || !el.contains(event.target)) {
        event.preventDefault();
        next?.focus({ preventScroll: true });
      }
    }
  };
  button.addEventListener("click", toggle);
  win.addEventListener("keydown", dismiss);
  return () => {
    button.removeEventListener("click", toggle);
    win.removeEventListener("keydown", dismiss);
    set(false);
  };
}

export function createVehicleMapHook(createLeaflet, dependencies = {}) {
  const win = dependencies.window || globalThis.window;
  const doc = dependencies.document || globalThis.document;
  const fetchConfig =
    dependencies.fetchConfig ||
    (async (signal) => {
      const response = await win.fetch("/maps/config", {
        signal,
        credentials: "same-origin",
        cache: "no-store",
      });
      if (!response.ok)
        throw new Error("无法读取地图设置，请重新登录或刷新页面");
      return response.json();
    });
  const loadSDK = dependencies.loadSDK || loadAMap;
  const createAMap = dependencies.createAMap || createAMapAdapter;

  return {
    mounted() {
      this.disposed = false;
      this.el.classList.add("vehicle-map");
      this.fallback = doc.createElement("div");
      this.fallback.className = "vehicle-map__fallback";
      this.fallback.hidden = true;
      this.canvas = doc.createElement("div");
      this.canvas.className = "vehicle-map__canvas";
      this.canvas.setAttribute(
        "aria-label",
        this.el.dataset.mapLabel || "车辆位置地图",
      );
      this.status = doc.createElement("div");
      this.status.className = "vehicle-map__status";
      this.status.setAttribute("role", "status");
      this.statusText = doc.createElement("span");
      this.reload = doc.createElement("button");
      this.reload.type = "button";
      this.reload.className = "button is-small";
      this.reload.textContent = "重试地图";
      this.reload.onclick = () => this.restart();
      this.status.append(this.statusText, this.reload);
      const existing = this.el.querySelector?.(".map-fullscreen-button");
      this.el.replaceChildren(this.canvas, this.fallback, this.status);
      if (this.el.querySelector) {
        const button = existing || doc.createElement("button");
        if (!existing) {
          button.type = "button";
          button.className = "map-fullscreen-button button is-small";
          button.setAttribute("aria-label", "放大地图");
          const icon = doc.createElement("i");
          icon.className = "mdi mdi-fullscreen";
          button.append(icon);
        }
        this.el.append(button);
        this.removeSizeControl = mountMapSize(this.el, button, win);
      }
      this.onTheme = () =>
        this.adapter?.setTheme?.(doc.documentElement.dataset.theme || "light");
      win.addEventListener("themechange", this.onTheme);
      this.onResize = () => {
        if (!this.disposed) this.adapter?.resize();
      };
      this.resizeObserver = win.ResizeObserver
        ? new win.ResizeObserver(this.onResize)
        : null;
      if (this.resizeObserver) this.resizeObserver.observe(this.el);
      else win.addEventListener("resize", this.onResize);
      if (this.el.dataset.mode === "route") {
        this.routeFocus = ({ detail }) => {
          this.focusPoint = parseMapPoints(JSON.stringify([detail]))[0];
          this.adapter?.focus?.(this.focusPoint);
          this.fallback.firstChild?.focusPoint?.(this.focusPoint);
        };
        this.el.addEventListener?.("route-focus", this.routeFocus);
      }
      this.restart();
    },

    restart() {
      if (this.disposed) return;
      this.abort?.abort();
      win.clearTimeout(this.timeout);
      this.adapter?.destroy();
      this.adapter = undefined;
      this.canvas.replaceChildren();
      this.lastPoints = null;
      this.ready = false;
      this.showStatus("正在加载地图…");
      this.abort = new AbortController();
      this.loading = this.startMap(this.abort);
      return this.loading;
    },

    showStatus(message, error = false) {
      this.failed = error;
      const points = error ? parseMapPoints(this.el.dataset.points) : [];
      this.fallback.hidden = !points.length;
      if (points.length) {
        const preview = localPreview(doc, points, this.el.dataset.mode);
        preview.focusPoint?.(this.focusPoint);
        this.fallback.replaceChildren(preview);
      } else {
        this.fallback.replaceChildren();
      }
      this.status.hidden = !message;
      this.statusText.textContent = message;
      this.reload.hidden = !error;
    },

    async startMap(controller) {
      const current = () => !this.disposed && this.abort === controller;
      this.timeout = win.setTimeout(() => controller.abort(), 15000);
      try {
        const config = await fetchConfig(controller.signal);
        if (!current()) return;
        win.clearTimeout(this.timeout);
        const AMap =
          config.provider === "amap" ? await loadSDK(config, win, doc) : null;
        if (!current()) return;
        if (!["amap", "openstreetmap"].includes(config.provider))
          throw new Error("地图提供商配置无效");
        // LiveView refreshes data attributes on the hook element. Keep provider
        // state inside the ignored subtree alongside the SDK-owned map layers.
        this.canvas.dataset.mapProvider = config.provider;
        const options = {
          theme: doc.documentElement.dataset.theme || "light",
          mode: this.el.dataset.mode,
          directional: this.el.dataset.directional === "true",
          ready: () => {
            if (current()) {
              win.clearTimeout(this.timeout);
              this.ready = true;
              this.showStatus("");
            }
          },
          failed: () => {
            if (current() && !this.failed) {
              win.clearTimeout(this.timeout);
              this.ready = false;
              this.showStatus(
                this.el.dataset.mode === "route"
                  ? "底图未加载 · 轨迹示意"
                  : this.el.dataset.mode === "point"
                    ? "底图未加载 · 已保存坐标"
                    : "底图加载失败",
                true,
              );
            }
          },
        };
        this.timeout = win.setTimeout(options.failed, 20000);
        this.adapter = AMap
          ? createAMap(AMap, this.canvas, options)
          : createLeaflet(this.canvas, options);
        this.updated();
      } catch (error) {
        if (!current()) return;
        win.clearTimeout(this.timeout);
        this.showStatus(
          error.name === "AbortError"
            ? "读取地图设置超时，请重试"
            : /[\u4e00-\u9fa5]/.test(error.message)
              ? error.message
              : "地图加载失败，请检查网络后重试",
          true,
        );
      }
    },

    updated() {
      if (this.el.dataset.directional === "true") {
        const raw = this.el.dataset.heading;
        const heading = raw && Number(raw);
        const known =
          Number.isFinite(heading) && heading >= 0 && heading <= 360;
        this.canvas.classList.toggle("has-heading", known);
        this.canvas.style.setProperty(
          "--vehicle-heading",
          (known ? heading : 0) + "deg",
        );
      }
      if (this.lastPoints === this.el.dataset.points) return;
      const points = parseMapPoints(this.el.dataset.points);
      if (!points.length) {
        this.canvas.hidden = true;
        this.lastPoints = null;
        this.showStatus("暂无有效的位置坐标");
        return;
      }
      this.canvas.hidden = false;
      if (this.failed) this.showStatus(this.statusText.textContent, true);
      if (!this.adapter) return;
      this.lastPoints = this.el.dataset.points;
      this.adapter.render(points);
      if (this.focusPoint) this.adapter.focus?.(this.focusPoint);
      if (this.ready) this.showStatus("");
    },

    destroyed() {
      this.disposed = true;
      this.removeSizeControl?.();
      if (this.routeFocus)
        this.el.removeEventListener?.("route-focus", this.routeFocus);
      this.abort?.abort();
      win.clearTimeout(this.timeout);
      win.removeEventListener("themechange", this.onTheme);
      this.resizeObserver?.disconnect();
      win.removeEventListener("resize", this.onResize);
      this.adapter?.destroy();
      if (this.reload) this.reload.onclick = null;
      this.fallback.replaceChildren();
    },
  };
}
