// Selection always refers to an actual sample, never an interpolated value.
export function nearestPoint(points, x, y) {
  return points.reduce((nearest, point, index) => {
    const current = points[nearest];
    const dx = Math.abs(point.x - x) - Math.abs(current.x - x);
    // Overlaid series may have the same timestamp. At that x, prefer the
    // measured value nearest the user's finger.
    if (dx === 0 && Number.isFinite(y) && point.x === current.x)
      return Math.abs(point.y - y) < Math.abs(current.y - y) ? index : nearest;
    return dx < 0 ? index : nearest;
  }, 0);
}

// Playback follows the measured timeline, including gaps, at a compressed
// rate. Pointer, keyboard and scrubbing always take priority over playback.
export function playbackIndex(points, time) {
  let lo = 0;
  let hi = points.length - 1;
  while (lo < hi) {
    const mid = Math.ceil((lo + hi) / 2);
    if (points[mid].time <= time) lo = mid;
    else hi = mid - 1;
  }
  return lo;
}

export const LineChart = {
  mounted() {
    this.renderChart();
  },

  updated() {
    this.renderChart();
  },

  destroyed() {
    this.removeChartListeners?.();
  },

  renderChart() {
    this.removeChartListeners?.();
    if (this.chartContext !== this.el.dataset.chartContext) {
      this.chartContext = this.el.dataset.chartContext;
      this.chartTime = undefined;
      this.chartInspecting = false;
    }
    const points = JSON.parse(this.el.dataset.points || "[]");
    const plot = this.el.querySelector("[data-chart-plot]");
    if (!plot || !points.length) {
      this.chartTime = undefined;
      this.chartInspecting = false;
      return;
    }

    const label = this.el.querySelector("[data-chart-label]");
    const value = this.el.querySelector("[data-chart-value]");
    const marker = this.el.querySelector("[data-chart-marker]");
    const guide = this.el.querySelector("[data-chart-guide]");
    const tooltip = this.el.querySelector("[data-chart-tooltip]");
    const tooltipLabel = this.el.querySelector("[data-tooltip-label]");
    const tooltipValue = this.el.querySelector("[data-tooltip-value]");
    const tooltipDetails = this.el.querySelector("[data-tooltip-details]");
    const steps = this.el.querySelector("[data-chart-steps]");
    const previous = this.el.querySelector("[data-chart-prev]");
    const next = this.el.querySelector("[data-chart-next]");
    const position = this.el.querySelector("[data-chart-index]");
    const play = this.el.querySelector("[data-chart-play]");
    const seek = this.el.querySelector("[data-chart-seek]");
    const doc = this.el.ownerDocument;
    const target = this.el.dataset.mapTarget;
    const win = doc?.defaultView;
    let frame = null;
    let selected = points.findIndex(
      (point) =>
        point.time === this.chartTime && point.series === this.chartSeries,
    );
    if (selected < 0) this.chartInspecting = false;
    if (selected < 0 && seek && this.chartTime != null)
      selected = playbackIndex(points, this.chartTime);
    if (selected < 0 || (this.chartFollowLatest && !this.chartInspecting))
      selected = points.length - 1;

    const playing = (active) => {
      if (!play) return;
      play.setAttribute("aria-pressed", String(active));
      play.querySelector("span").textContent = active ? "暂停" : "回放";
      play.querySelector("i").className = active
        ? "mdi mdi-pause"
        : "mdi mdi-play";
      this.el
        .querySelector(".line-chart__readout")
        .setAttribute("aria-live", active ? "off" : "polite");
    };
    const stop = () => {
      if (frame === null) return;
      win.cancelAnimationFrame(frame);
      frame = null;
      playing(false);
    };

    const select = (index, showTooltip = true) => {
      selected = Math.max(0, Math.min(points.length - 1, index));
      const point = points[selected];
      this.chartTime = point.time;
      this.chartSeries = point.series;
      if (point.series) this.el.dataset.activeSeries = point.series;
      this.chartFollowLatest = selected === points.length - 1;
      if (label) label.textContent = point.label;
      if (value) value.textContent = point.formatted;
      if (steps) {
        position.textContent = selected + 1 + " / " + points.length;
        previous.setAttribute("aria-disabled", String(selected === 0));
        next.setAttribute(
          "aria-disabled",
          String(selected === points.length - 1),
        );
      }
      if (tooltipDetails) tooltipDetails.textContent = point.details;
      plot.setAttribute("aria-valuenow", String(selected + 1));
      plot.setAttribute(
        "aria-valuetext",
        [point.label, point.formatted, point.details]
          .filter(Boolean)
          .join(" · "),
      );
      tooltipLabel.textContent = point.label;
      tooltipValue.textContent = point.formatted;
      marker.style.left = `${(point.x / 720) * 100}%`;
      marker.style.top = `${(point.y / 200) * 100}%`;
      guide.setAttribute("x1", point.x);
      guide.setAttribute("x2", point.x);
      tooltip.style.left = `clamp(var(--tooltip-half, 78px), ${(point.x / 720) * 100}%, calc(100% - var(--tooltip-half, 78px)))`;
      this.chartInspecting = showTooltip;
      tooltip.hidden = !showTooltip;
      if (showTooltip && tooltipDetails && win) {
        const rect = plot.getBoundingClientRect();
        const height = tooltip.offsetHeight;
        tooltip.classList.toggle(
          "is-below",
          rect.top < height + 68 && win.innerHeight - rect.bottom > height + 94,
        );
      }
      if (seek) {
        seek.value = selected;
        seek.setAttribute(
          "aria-valuetext",
          point.label + " · " + point.formatted,
        );
      }
      if (target)
        doc
          .getElementById(target)
          ?.dispatchEvent(
            new win.CustomEvent("route-focus", { detail: point }),
          );
    };
    const toggle = () => {
      if (frame !== null) return stop();
      if (selected === points.length - 1) select(0, false);
      const start = win.performance.now();
      const from = points[selected].time;
      const span = points.at(-1).time - points[0].time;
      const duration = Math.max(5, Math.min(points.length / 4, 45));
      const step = (time) => {
        const targetTime = from + ((time - start) / 1000) * (span / duration);
        const index = playbackIndex(points, targetTime);
        if (index !== selected) select(index, false);
        if (selected === points.length - 1) return stop();
        frame = win.requestAnimationFrame(step);
      };
      playing(true);
      frame = win.requestAnimationFrame(step);
    };
    const scrub = () => {
      stop();
      select(Number(seek.value), false);
    };
    const pointer = (event) => {
      // Let vertical touch gestures continue to scroll the page normally.
      if (
        event.type === "pointermove" &&
        event.pointerType === "touch" &&
        !event.buttons
      )
        return;
      stop();
      const rect = plot.getBoundingClientRect();
      if (rect.width > 0)
        select(
          nearestPoint(
            points,
            ((event.clientX - rect.left) / rect.width) * 720,
            ((event.clientY - rect.top) / rect.height) * 200,
          ),
        );
    };
    const hide = (event) => {
      // Browsers dispatch pointerleave immediately after a tap. Keep the
      // reading visible until the next tap outside or a vertical scroll.
      if (event?.type === "pointerleave" && event.pointerType === "touch")
        return;
      this.chartInspecting = false;
      tooltip.hidden = true;
    };
    const dismiss = (event) => {
      if (
        !tooltip.hidden &&
        !plot.contains(event.target) &&
        !steps?.contains(event.target)
      )
        hide();
    };
    const step = (event) => {
      stop();
      select(selected + (event.currentTarget === previous ? -1 : 1));
    };
    const key = (event) => {
      const next = {
        ArrowLeft: selected - 1,
        ArrowDown: selected - 1,
        ArrowUp: selected + 1,
        ArrowRight: selected + 1,
        Home: 0,
        End: points.length - 1,
      }[event.key];
      if (Number.isInteger(next)) {
        event.preventDefault();
        stop();
        select(next);
      } else if (event.key === "Escape") hide();
    };
    const events = {
      pointermove: pointer,
      pointerdown: pointer,
      pointerleave: hide,
      pointercancel: hide,
      keydown: key,
      blur: hide,
    };
    for (const [name, listener] of Object.entries(events))
      plot.addEventListener(name, listener);
    previous?.addEventListener("click", step);
    next?.addEventListener("click", step);
    steps?.addEventListener("keydown", key);
    play?.addEventListener("click", toggle);
    seek?.addEventListener("input", scrub);
    if (play) doc.addEventListener("visibilitychange", stop);
    doc?.addEventListener("pointerdown", dismiss, true);
    this.removeChartListeners = () => {
      stop();
      previous?.removeEventListener("click", step);
      next?.removeEventListener("click", step);
      steps?.removeEventListener("keydown", key);
      play?.removeEventListener("click", toggle);
      seek?.removeEventListener("input", scrub);
      if (play) doc.removeEventListener("visibilitychange", stop);
      doc?.removeEventListener("pointerdown", dismiss, true);
      for (const [name, listener] of Object.entries(events))
        plot.removeEventListener(name, listener);
    };
    select(selected, Boolean(this.chartInspecting));
  },
};
