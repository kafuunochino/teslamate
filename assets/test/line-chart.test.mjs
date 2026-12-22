import assert from "node:assert/strict";
import test from "node:test";
import { LineChart, nearestPoint, playbackIndex } from "../js/line-chart.mjs";

const samples = [
  { x: 12, y: 120, time: 10, label: "2026-09-20", formatted: "61.27 kWh" },
  { x: 200, y: 70, time: 20, label: "2026-09-21", formatted: "62.45 kWh" },
  { x: 708, y: 90, time: 30, label: "2026-09-22", formatted: "61.98 kWh" },
];

function chart(points = samples) {
  const listeners = new Map();
  const nodes = Object.fromEntries(
    ["label", "value", "marker", "guide", "tooltip", "plot"].map((key) => [
      key,
      {
        style: {},
        textContent: "",
        hidden: false,
        attrs: {},
        setAttribute(key, value) {
          this.attrs[key] = value;
        },
        addEventListener(key, fn) {
          listeners.set(key, fn);
        },
        removeEventListener(key, fn) {
          if (listeners.get(key) === fn) listeners.delete(key);
        },
        getBoundingClientRect() {
          return { left: 100, width: 360 };
        },
      },
    ]),
  );
  nodes.tooltipLabel = { textContent: "" };
  nodes.tooltipValue = { textContent: "" };
  nodes.tooltipDetails = { textContent: "" };
  const context = {
    ...LineChart,
    el: {
      dataset: { points: JSON.stringify(points) },
      querySelector(selector) {
        if (selector === "[data-tooltip-label]") return nodes.tooltipLabel;
        if (selector === "[data-tooltip-value]") return nodes.tooltipValue;
        if (selector === "[data-tooltip-details]") return nodes.tooltipDetails;
        return nodes[selector.slice(12, -1)];
      },
    },
  };
  context.mounted();
  return {
    context,
    nodes,
    listeners,
    event(name, args = {}) {
      listeners.get(name)?.({ type: name, preventDefault() {}, ...args });
    },
  };
}

test("nearest sample uses the time-scaled x position including the chart edges", () => {
  assert.equal(nearestPoint(samples, -50), 0);
  assert.equal(nearestPoint(samples, 300), 1);
  assert.equal(nearestPoint(samples, 1000), 2);
});

test("hover and touch show the exact sample with date and units", () => {
  const c = chart();
  assert.equal(c.nodes.value.textContent, "61.98 kWh");
  c.event("pointermove", { clientX: 200, pointerType: "mouse" });
  assert.equal(c.nodes.value.textContent, "62.45 kWh");
  assert.equal(c.nodes.tooltipLabel.textContent, "2026-09-21");
  assert.equal(c.nodes.tooltip.hidden, false);
  c.event("pointerdown", { clientX: 106, pointerType: "touch" });
  assert.equal(c.nodes.value.textContent, "61.27 kWh");
  assert.equal(c.nodes.guide.attrs.x1, 12);
  c.event("pointerleave");
  assert.equal(c.nodes.tooltip.hidden, true);
  assert.equal(c.nodes.value.textContent, "61.27 kWh");
});

test("keyboard navigation clamps at first and last samples", () => {
  const c = chart();
  c.event("keydown", { key: "Home" });
  c.event("keydown", { key: "ArrowLeft" });
  assert.equal(c.nodes.value.textContent, "61.27 kWh");
  c.event("keydown", { key: "ArrowRight" });
  assert.equal(c.nodes.value.textContent, "62.45 kWh");
  c.event("keydown", { key: "End" });
  c.event("keydown", { key: "ArrowRight" });
  assert.equal(c.nodes.value.textContent, "61.98 kWh");
});

test("LiveView refresh preserves an inspected sample and removes old listeners", () => {
  const c = chart();
  c.event("keydown", { key: "Home" });
  c.context.el.dataset.points = JSON.stringify([
    ...samples,
    { ...samples[2], time: 40, formatted: "63.01 kWh" },
  ]);
  c.context.updated();
  assert.equal(c.nodes.value.textContent, "61.27 kWh");
  assert.equal(c.listeners.size, 6);
  c.context.destroyed();
  assert.equal(c.listeners.size, 0);
});

test("latest selection follows new samples and recovers after empty data", () => {
  const c = chart();
  c.context.el.dataset.points = JSON.stringify([
    ...samples,
    { ...samples[2], time: 40, formatted: "63.01 kWh" },
  ]);
  c.context.updated();
  assert.equal(c.nodes.value.textContent, "63.01 kWh");
  c.context.el.dataset.points = "[]";
  c.context.updated();
  assert.equal(c.listeners.size, 0);
  c.context.el.dataset.points = JSON.stringify(samples);
  c.context.updated();
  assert.equal(c.nodes.value.textContent, "61.98 kWh");
});

test("playback follows recorded times, holding the last sample across a gap", () => {
  const series = [0, 1, 5, 60, 67].map((time) => ({ time }));
  assert.equal(playbackIndex(series, -1), 0);
  assert.equal(playbackIndex(series, 5), 2);
  assert.equal(playbackIndex(series, 59), 2);
  assert.equal(playbackIndex(series, 60), 3);
  assert.equal(playbackIndex(series, 92), 4);
});

test("battery readings stay visible after lifting a finger and across a live refresh", () => {
  const series = samples.map((p, i) => ({
    ...p,
    formatted: "压差 8.0 mV",
    details: "最低 4.016 V · #" + i + "\n最高 4.024 V",
  }));
  const c = chart(series);
  c.event("pointerdown", { clientX: 457, pointerType: "touch" });
  c.event("pointerleave", { pointerType: "touch" });
  assert.equal(c.nodes.tooltip.hidden, false);
  assert.equal(c.nodes.tooltipDetails.textContent, series[2].details);
  assert.match(c.nodes.plot.attrs["aria-valuetext"], /4.016 V · #2/);
  c.context.el.dataset.points = JSON.stringify([
    ...series,
    { ...series[1], label: "2026-09-23", time: 40 },
  ]);
  c.context.updated();
  assert.equal(c.nodes.tooltip.hidden, false);
  assert.equal(c.nodes.plot.attrs["aria-valuenow"], "3");
  assert.equal(c.nodes.tooltipLabel.textContent, series[2].label);
  c.event("pointerdown", { clientX: 103, pointerType: "touch" });
  c.event("pointermove", { clientX: 192, pointerType: "touch", buttons: 1 });
  assert.equal(c.nodes.tooltipDetails.textContent, series[1].details);
  c.event("pointercancel");
  assert.equal(c.nodes.tooltip.hidden, true);
});

test("a single measurement has keyboard and pointer access with no interpolated reading", () => {
  const c = chart([{ ...samples[1], x: 360, y: 100 }]);
  c.event("pointerdown", { clientX: 300, pointerType: "touch" });
  c.event("keydown", { key: "ArrowUp" });
  assert.equal(c.nodes.plot.attrs["aria-valuenow"], "1");
  assert.equal(c.nodes.marker.style.left, "50%");
  assert.equal(c.nodes.tooltipLabel.textContent, samples[1].label);
  c.event("keydown", { key: "Escape" });
  assert.equal(c.nodes.tooltip.hidden, true);
});

test("the small-screen buttons step through every point, preserve units and release listeners", () => {
  const c = chart();
  const handlers = new Map();
  const button = (name) => ({
    attrs: {},
    setAttribute(key, value) {
      this.attrs[key] = value;
    },
    addEventListener(key, fn) {
      handlers.set(name + key, fn);
    },
    removeEventListener(key, fn) {
      if (handlers.get(name + key) === fn) handlers.delete(name + key);
    },
  });
  Object.assign(c.nodes, {
    steps: button("steps"),
    prev: button("prev"),
    next: button("next"),
    index: {},
  });
  c.context.updated();
  assert.equal(c.nodes.index.textContent, "3 / 3");
  assert.equal(c.nodes.next.attrs["aria-disabled"], "true");
  const click = (name) =>
    handlers.get(name + "click")({ currentTarget: c.nodes[name] });
  click("prev");
  assert.equal(c.nodes.index.textContent, "2 / 3");
  assert.equal(c.nodes.tooltip.hidden, false);
  assert.equal(c.nodes.tooltipValue.textContent, "62.45 kWh");
  click("prev");
  click("prev");
  assert.equal(c.nodes.prev.attrs["aria-disabled"], "true");
  assert.equal(c.nodes.tooltipLabel.textContent, samples[0].label);
  click("next");
  assert.equal(c.nodes.plot.attrs["aria-valuenow"], "2");
  handlers.get("stepskeydown")({ key: "Escape" });
  assert.equal(c.nodes.tooltip.hidden, true);
  c.context.destroyed();
  assert.equal(handlers.size, 0);
});

test("overlaid signals use y only to break ties and retain the selected signal on refresh", () => {
  const points = [
    { ...samples[0], series: "fl" },
    { ...samples[1], series: "rl", y: 150 },
    { ...samples[1], series: "rr", y: 40, formatted: "右后 2.90 bar" },
  ];
  assert.equal(nearestPoint(points, 200, 42), 2);
  assert.equal(nearestPoint(points, 202, 165), 1);
  assert.equal(nearestPoint(points, 32, 42), 0);
  const { context, nodes, event } = chart(points);
  event("keydown", { key: "End" });
  assert.equal(nodes.value.textContent, "右后 2.90 bar");
  assert.equal(context.el.dataset.activeSeries, "rr");
  context.el.dataset.points = JSON.stringify([
    ...points,
    { ...samples[2], series: "rr" },
  ]);
  context.updated();
  assert.equal(nodes.value.textContent, "右后 2.90 bar");
  context.el.dataset.chartContext = "another-vehicle";
  context.updated();
  assert.equal(nodes.value.textContent, samples[2].formatted);
});
