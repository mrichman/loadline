/// <reference path="api.d.ts" />
// Loadline UI. Nim binds typed functions on `window` (__ll_*, typed in
// api.d.ts, which is generated from the Nim procs) and pushes samples to
// window.llOnSample from its sampler thread. Opened directly in a browser,
// the page uses a mock backend so the UI can be developed without a rebuild.
"use strict";

const $ = (id) => document.getElementById(id);
const native = typeof window.__ll_appInfo === "function";

// ------------------------------------------------------------ backend bridge

const api = native ? {
  appInfo: () => window.__ll_appInfo(),
  systemInfo: () => window.__ll_systemInfo(),
  loadSettings: () => window.__ll_loadSettings(),
  /** @param {Settings} s */
  saveSettings: (s) => window.__ll_saveSettings(s),
  /** @param {ThemeMode} mode @param {boolean} dark */
  setNativeTheme: (mode, dark) => window.__ll_setNativeTheme(mode, dark),
  // Drives the sampler thread (interval, pause) and the native menu check marks.
  /** @param {UiState} st */
  setUiState: (st) => window.__ll_setUiState(st),
  /** @param {number} pid @param {string} name @param {boolean} force */
  quitProcess: (pid, name, force) => window.__ll_quitProcess(pid, name, force),
  /** @param {number} pid @param {string} name */
  revealProcess: (pid, name) => window.__ll_revealProcess(pid, name),
  /** @param {number[]} pids */
  processCommands: (pids) => window.__ll_processCommands(pids),
  /** @param {number[]} pids */
  processPorts: (pids) => window.__ll_processPorts(pids),
  /** @param {number} pid @param {string} name */
  processDetails: (pid, name) => window.__ll_processDetails(pid, name),
  relaunchAsAdmin: () => window.__ll_relaunchAsAdmin(),
} : createMockBackend();

// What the tray icon is called where it lives.
const TRAY_LABELS = { macos: "Show in menu bar", windows: "Show in system tray", linux: "Show in panel" };
const TRAY_ITEMS_LABELS = { macos: "Menu bar items", windows: "Tray tooltip items", linux: "Panel items" };

// ------------------------------------------------------------ formatting

const UNITS = ["B", "KB", "MB", "GB", "TB", "PB"];
function fmtBytes(n, digits = 1) {
  if (!n || n < 1) return "0 B";
  const i = Math.min(Math.floor(Math.log(n) / Math.log(1024)), UNITS.length - 1);
  const v = n / Math.pow(1024, i);
  return `${v.toFixed(i === 0 ? 0 : v >= 100 ? 0 : digits)} ${UNITS[i]}`;
}
const fmtRate = (n) => `${fmtBytes(n)}/s`;
const fmtPct = (v, digits = 0) => `${(v ?? 0).toFixed(digits)}%`;
function fmtUptime(s) {
  s = Math.floor(s);
  const d = Math.floor(s / 86400), h = Math.floor((s % 86400) / 3600), m = Math.floor((s % 3600) / 60);
  if (d > 0) return `${d}d ${h}h ${m}m`;
  if (h > 0) return `${h}h ${m}m`;
  return `${m}m ${s % 60}s`;
}
const level = (pct) => (pct >= 90 ? "crit" : pct >= 75 ? "hot" : "");
const fmtFreq = (mhz) => (mhz == null ? "—" : mhz >= 1000
  ? `${(mhz / 1000).toFixed(2)}<small>GHz</small>` : `${mhz.toFixed(0)}<small>MHz</small>`);
const fmtFreqText = (mhz) => fmtFreq(mhz).replace(/<\/?small>/g, (t) => (t[1] === "/" ? "" : " "));
function fmtTemp(c, html = false) {
  if (c == null) return "—";
  const f = state.settings.tempUnit === "F";
  const v = (f ? c * 9 / 5 + 32 : c).toFixed(0);
  return html ? `${v}<small>°${f ? "F" : "C"}</small>` : `${v} °${f ? "F" : "C"}`;
}

// ------------------------------------------------------------ state

const state = {
  // The native app injects saved settings before the page loads, so the
  // right theme is applied on the very first paint.
  /** @type {Settings} */
  settings: Object.assign({ theme: "system", interval: 1000, tempUnit: null, tray: false,
                            trayItems: { cpu: true, ram: true, ssd: true, net: true },
                            showCommands: false, showPorts: false },
                          window.__LL_SETTINGS__ || {}),
  paused: false,
  /** @type {Snapshot | null} */
  last: null,
  sort: { key: "cpu", asc: false },
  filter: "",
  view: "list",                 // or "tree"
  canElevate: false,            // can be relaunched as administrator
  /** @type {Set<number>} */
  collapsed: new Set(),         // tree view: PIDs whose children are hidden
  /** @type {{pid: number, name: string} | null} */
  selected: null,
  /** @type {number[]} */
  rowPids: [],                  // rows in display order, for arrow keys
};

const charts = {
  cpu: new TimeChart($("cpuChart"), {
    series: [{ key: "user", label: "User", color: "--cpu" },
             { key: "sys", label: "System", color: "--cpu-sys" }],
    max: 100, stacked: true, timeAxis: true,
    format: (v, tip) => `${v.toFixed(tip ? 1 : 0)}%`,
  }),
  mem: new TimeChart($("memChart"), {
    series: [{ key: "mem", label: "Memory", color: "--mem" }],
    max: 100, axis: false, format: (v) => `${v.toFixed(1)}%`,
  }),
  net: new TimeChart($("netChart"), {
    series: [{ key: "rx", label: "Download", color: "--rx" },
             { key: "tx", label: "Upload", color: "--tx" }],
    minMax: 1024,
    format: (v, tip) => (tip ? fmtRate(v) : fmtBytes(v, 0)),
  }),
};

// ------------------------------------------------------------ theme

const systemDark = window.matchMedia("(prefers-color-scheme: dark)");

function applyTheme() {
  const mode = state.settings.theme;
  const dark = mode === "dark" || (mode === "system" && systemDark.matches);
  document.documentElement.dataset.theme = dark ? "dark" : "light";
  setSegmented("theme", mode);
  api.setNativeTheme(mode, dark).catch(() => {});
  syncState();
  Object.values(charts).forEach((c) => c.draw());
}
systemDark.addEventListener("change", () => state.settings.theme === "system" && applyTheme());

// ------------------------------------------------------------ controls

// Every segmented control with data-setting="x" edits state.settings.x; the
// top bar and the Settings sheet share settings, so all copies stay in sync.
function setSegmented(setting, value) {
  for (const seg of document.querySelectorAll(`.segmented[data-setting="${setting}"]`)) {
    for (const b of seg.querySelectorAll("button")) {
      b.setAttribute("aria-checked", String(b.dataset.value === String(value)));
    }
  }
}

function saveSettings() { api.saveSettings(state.settings).catch(() => {}); }

// Fahrenheit where people expect it, unless the user picked a unit (click the
// temperature tile or use Settings).
const localeTempUnit = () => (/^en-(US|LR|MM)$|^en$/.test(navigator.language) ? "F" : "C");

function syncState() {
  api.setUiState({ theme: state.settings.theme, interval: state.settings.interval,
                   paused: state.paused, tray: state.settings.tray,
                   trayItems: state.settings.trayItems,
                   tempUnit: state.settings.tempUnit ?? localeTempUnit() }).catch(() => {});
}

function setSetting(key, value) {
  state.settings[key] = value;
  setSegmented(key, value);
  saveSettings();
  if (key === "theme") applyTheme();
  if (key === "interval" || key === "tray" || key === "tempUnit") syncState();
  if (key === "tray") showTrayOptions();
  if (key === "tempUnit" && state.last) render(state.last, false);
}

document.addEventListener("click", (e) => {
  const b = e.target.closest(".segmented[data-setting] button");
  if (!b) return;
  const key = b.closest(".segmented").dataset.setting;
  const v = b.dataset.value;
  setSetting(key, key === "interval" ? Number(v) : key === "tray" ? v === "true" : v);
});

// The readings shown by the tray icon: independent switches, not a choice of one.
function showTrayOptions() {
  const on = !$("trayField").hidden && state.settings.tray;
  $("trayItemsField").hidden = $("trayNote").hidden = !on;
  for (const b of $("trayItems").querySelectorAll("button")) {
    b.setAttribute("aria-pressed", String(state.settings.trayItems[b.dataset.item]));
  }
}

$("trayItems").addEventListener("click", (e) => {
  const b = e.target.closest("button");
  if (!b) return;
  const items = state.settings.trayItems;
  items[b.dataset.item] = !items[b.dataset.item];
  showTrayOptions();
  saveSettings();
  syncState();
});

$("tempStat").addEventListener("click", () =>
  setSetting("tempUnit", state.settings.tempUnit === "F" ? "C" : "F"));

function setPaused(p) {
  state.paused = p;
  $("pauseBtn").classList.toggle("paused", p);
  $("pauseBtn").title = p ? "Resume updates (Space)" : "Pause updates (Space)";
  updateStatus();
  syncState();
}
$("pauseBtn").addEventListener("click", () => setPaused(!state.paused));

function updateStatus() {
  const el = $("status");
  el.classList.toggle("paused", state.paused);
  el.classList.toggle("preview", !native);
  $("statusText").textContent = state.paused ? "Paused" : native ? "Live" : "Preview data";
}

const isMac = /Mac/.test(navigator.platform) || window.__LL_PLATFORM__ === "macos";
const mod = isMac ? "⌘" : "Ctrl+";
$("findKey").textContent = isMac ? "⌘F" : "Ctrl F";
$("shortcutList").innerHTML = [
  ["Pause or resume", "Space"], ["Filter processes", `${mod}F`],
  ["Details of the selected process", "Enter"],
  ["Clear filter", "Esc"], ["Settings", `${mod},`],
].map(([what, key]) => `<dt>${what}</dt><dd><kbd>${key}</kbd></dd>`).join("");

// ------------------------------------------------------------ settings sheet

function openSettings() {
  const d = $("settings");
  if (!d.open) d.showModal();
}
$("settingsBtn").addEventListener("click", openSettings);

// Commands from the native menu bar (see src/loadline/menu.nim).
window.llCommand = (cmd) => {
  const [name, arg] = cmd.split(":");
  if (name === "settings") openSettings();
  else if (name === "pause") setPaused(!state.paused);
  else if (name === "theme") setSetting("theme", arg);
  else if (name === "interval") setSetting("interval", Number(arg));
  else if (name === "find") { $("procFilter").focus(); $("procFilter").select(); }
};

document.addEventListener("keydown", (e) => {
  const inInput = e.target instanceof HTMLInputElement;
  if ($("settings").open) return;   // the dialog handles its own keys (Esc closes it)
  if ((e.metaKey || e.ctrlKey) && e.key === ",") {
    e.preventDefault();
    openSettings();
  } else if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "f") {
    e.preventDefault();
    $("procFilter").focus();
    $("procFilter").select();
  } else if (e.key === "Escape" && inInput) {
    e.target.value = "";
    state.filter = "";
    e.target.blur();
    renderProcs();
  } else if (e.key === " " && !inInput) {
    e.preventDefault();
    setPaused(!state.paused);
  }
});

$("procFilter").addEventListener("input", (e) => {
  state.filter = e.target.value.trim().toLowerCase();
  renderProcs();
});

document.querySelector(".proc-table thead").addEventListener("click", (e) => {
  const th = e.target.closest("th");
  if (!th) return;
  const key = th.dataset.sort;
  if (state.sort.key === key) state.sort.asc = !state.sort.asc;
  else state.sort = { key, asc: key === "name" || key === "pid" };
  renderProcs();
});

// ------------------------------------------------------------ samples

// Nim's sampler thread pushes every snapshot here; nothing polls.
window.llOnSample = (snapshot) => {
  if (state.paused) return;   // one may already be on its way when pausing
  try {
    recordHistory(snapshot);
    render(snapshot);
    updateDetails(snapshot);
  } catch (err) {
    console.error("render failed", err);
  }
};

// ------------------------------------------------------------ rendering

const KIND_NAMES = { E: "efficiency", P: "performance" };

/** @param {SystemInfo} info @param {AppMeta} app */
function renderStatic(info, app) {
  $("hostLine").textContent = `${info.hostname} · ${info.os}`;
  // "Apple M4 Pro · 4 efficiency · 10 performance" on hybrid CPUs.
  const counts = {};
  for (const k of info.coreKinds || "") counts[k] = (counts[k] || 0) + 1;
  const kinds = Object.entries(counts).map(([k, n]) => `${n} ${KIND_NAMES[k] || "other"}`);
  $("cpuModel").textContent = [info.cpuModel, ...kinds].join(" · ");
  $("osName").textContent = info.os;
  $("kernel").textContent = info.kernel;
  $("arch").textContent = info.arch;
  $("cores2").textContent = info.physicalCores === info.logicalCores
    ? `${info.logicalCores}`
    : `${info.physicalCores} physical · ${info.logicalCores} logical`;
  $("memTotal").textContent = `${fmtBytes(info.totalMemory)} installed`;
  $("builtWith").textContent = `Nim ${app.nim ?? "—"} · v${app.version ?? "—"}`;
  $("aboutLine").textContent = `${app.name} ${app.version} · Nim ${app.nim}`;
  $("trayField").hidden = !app.tray;
  $("adminBadge").hidden = !app.admin;
  $("adminField").hidden = !app.canElevate;
  state.canElevate = app.canElevate;
  const reveal = { macos: "Show in Finder", windows: "Show in Explorer" }[app.platform] ?? "Show in File Manager";
  for (const el of document.querySelectorAll("[data-reveal-label]")) el.textContent = reveal;
  if (app.platform === "windows") {
    // GetProcessIoCounters counts all I/O, not just storage.
    document.querySelector("th.col-disk").title = "All I/O (files, network, devices) per second";
  }
  $("trayLabel").textContent = TRAY_LABELS[app.platform] ?? "Show tray icon";
  $("trayItemsLabel").textContent = TRAY_ITEMS_LABELS[app.platform] ?? "Tray items";
  showTrayOptions();
  document.documentElement.dataset.platform = app.platform;
}

// Core groups are rebuilt only when the grouping changes; tiles are reused
// between samples so their bars animate.
let coreGroupsKey = "";
const coreEls = [];
function renderCores(cpu) {
  const groups = cpu.groups && cpu.groups.length
    ? cpu.groups : [{ kind: "", name: "Cores", cores: cpu.cores.map((_, i) => i), load: cpu.total, freq: null }];
  const key = groups.map((g) => `${g.kind}${g.cores.length}`).join(",");
  const host = $("coreGroups");
  if (key !== coreGroupsKey) {
    coreGroupsKey = key;
    host.textContent = "";
    coreEls.length = 0;
    for (const g of groups) {
      const el = document.createElement("div");
      el.className = "core-group";
      el.dataset.kind = g.kind;
      el.style.flex = `${g.cores.length} 1 ${Math.max(220, Math.min(g.cores.length, 6) * 42)}px`;
      el.innerHTML = '<div class="cores-head"><span class="label"></span><span class="group-stats"></span></div>' +
                     '<div class="cores"></div>';
      el.querySelector(".label").textContent = g.kind
        ? `${g.name} cores` : groups.length === 1 ? "Per core" : g.name;
      const tiles = el.querySelector(".cores");
      for (const i of g.cores) {
        const t = document.createElement("div");
        t.className = "core";
        t.innerHTML = '<div class="bar-v"><div class="fill"></div></div><span></span>';
        tiles.appendChild(t);
        coreEls[i] = t;
      }
      host.appendChild(el);
    }
  }
  groups.forEach((g, gi) => {
    const el = host.children[gi];
    const n = g.cores.length;
    el.querySelector(".group-stats").innerHTML = `${n} ${n === 1 ? "core" : "cores"} · <b>${fmtPct(g.load)}</b>` +
      (g.freq != null ? ` · <b>${fmtFreqText(g.freq)}</b>` : "");
    g.cores.forEach((i, k) => {
      const t = coreEls[i], pct = cpu.cores[i] ?? 0, mhz = cpu.freq ? cpu.freq[i] : null;
      t.className = `core ${level(pct)}`;
      t.firstChild.firstChild.style.height = `${pct}%`;
      t.lastChild.textContent = Math.round(pct);
      const what = g.kind ? `${g.name} core ${k + 1}` : `Core ${i + 1}`;
      t.title = `${what}: ${pct.toFixed(1)}%` + (mhz != null ? ` · ${fmtFreqText(mhz)}` : "");
    });
  });
}

function renderCpu(s) {
  const c = s.cpu;
  $("cpuValue").innerHTML = `${c.total.toFixed(0)}<small>%</small>`;
  const user = c.user ?? c.total, sys = c.system ?? 0;
  $("splitUser").style.width = `${user}%`;
  $("splitSys").style.width = `${sys}%`;
  $("cpuUser").textContent = fmtPct(user, 1);
  $("cpuSys").textContent = fmtPct(sys, 1);
  $("cpuIdle").textContent = fmtPct(c.idle ?? 100 - c.total, 1);

  // Tiles appear once the platform reports the value (temperature and load
  // average aren't available everywhere).
  if (c.temp != null) {
    $("tempStat").hidden = false;
    $("cpuTemp").innerHTML = fmtTemp(c.temp, true);
    $("cpuTemp").className = `stat-value ${c.temp >= 95 ? "crit" : c.temp >= 85 ? "hot" : ""}`;
  }
  if (c.freqAvg !== undefined && (c.freqAvg != null || (c.freq && c.freq.length))) {
    $("freqStat").hidden = false;
    $("cpuFreq").innerHTML = fmtFreq(c.freqAvg);
    const parts = (c.groups || []).filter((g) => g.kind && g.freq != null)
      .map((g) => `${g.kind} ${fmtFreqText(g.freq)}`);
    $("cpuFreqNote").textContent = parts.length ? parts.join(" · ")
      : c.freqAvg == null ? "all cores idle" : "average of active cores";
  }
  if (s.load && s.load.length === 3) {
    $("loadStat").hidden = false;
    ["load1", "load5", "load15"].forEach((id, i) => { $(id).textContent = s.load[i].toFixed(2); });
  }
  $("cpuUptime").textContent = fmtUptime(s.uptime);
  $("procCountNote").textContent = `${s.procCount} processes`;
  renderCores(c);
}

function render(s, fresh = true) {
  state.last = s;

  // CPU
  renderCpu(s);
  if (fresh) charts.cpu.push(s.time, [s.cpu.user ?? s.cpu.total, s.cpu.system ?? 0]);

  // Memory
  const memPct = s.mem.total ? (s.mem.used / s.mem.total) * 100 : 0;
  if (!fresh) { renderGpus(s.gpus || [], s.time, false); return; }
  $("memPct").innerHTML = `${memPct.toFixed(0)}<small>%</small>`;
  const gauge = $("memGauge");
  gauge.style.strokeDashoffset = String(314.16 * (1 - memPct / 100));
  gauge.style.stroke = memPct >= 90 ? "var(--crit)" : memPct >= 80 ? "var(--warn)" : "var(--mem)";
  $("memUsed").textContent = fmtBytes(s.mem.used);
  $("memAvail").textContent = fmtBytes(s.mem.available);
  $("memSwap").textContent = s.mem.swapTotal
    ? `${fmtBytes(s.mem.swapUsed)} of ${fmtBytes(s.mem.swapTotal)}` : "None";
  charts.mem.push(s.time, [memPct]);

  // Network
  $("rxRate").textContent = fmtRate(s.net.rxRate);
  $("txRate").textContent = fmtRate(s.net.txRate);
  $("rxTotal").textContent = `${fmtBytes(s.net.rxTotal)} received`;
  $("txTotal").textContent = `${fmtBytes(s.net.txTotal)} sent`;
  charts.net.push(s.time, [s.net.rxRate, s.net.txRate]);

  renderGpus(s.gpus || [], s.time);
  renderDisks(s.disks);

  // System
  $("procCount").textContent = String(s.procCount);

  renderProcs();
}

// ------------------------------------------------------------ GPU

const GPU_COLORS = ["--gpu", "--gpu2", "--gpu3"];
let gpuChart = null, gpuChartKey = "";

function gpuMemText(g) {
  if (g.memUsed == null) return g.memTotal ? `${fmtBytes(g.memTotal)} VRAM` : "Memory not reported";
  if (g.unified) return `${fmtBytes(g.memUsed)} of unified memory`;
  return g.memTotal ? `${fmtBytes(g.memUsed)} of ${fmtBytes(g.memTotal)} VRAM` : `${fmtBytes(g.memUsed)} in use`;
}

function renderGpus(gpus, time, fresh = true) {
  const card = $("gpuCard");
  card.hidden = gpus.length === 0;
  document.querySelector(".grid").classList.toggle("has-gpu", gpus.length > 0);
  if (!gpus.length) return;

  // Chart: one series per GPU that reports utilization (rebuilt if the set changes).
  const charted = gpus.map((g, i) => ({ g, i })).filter((x) => x.g.util != null).slice(0, GPU_COLORS.length);
  const key = charted.map((x) => x.g.name).join("|");
  if (key !== gpuChartKey) {
    gpuChartKey = key;
    const old = $("gpuChart");
    const canvas = old.cloneNode(false);   // fresh canvas drops the old chart's listeners
    old.replaceWith(canvas);
    canvas.parentElement.hidden = charted.length === 0;
    gpuChart = charted.length ? new TimeChart(canvas, {
      series: charted.map((x, k) => ({ key: `gpu${k}`, label: x.g.name, color: GPU_COLORS[k] })),
      max: 100, format: (v) => `${v.toFixed(0)}%`,
    }) : null;
  }
  if (gpuChart && fresh) gpuChart.push(time, charted.map((x) => x.g.util));

  // Headline: the GPU's load, or the busiest GPU when there are several.
  const loads = gpus.map((g) => g.util).filter((u) => u != null);
  const top = loads.length ? Math.max(...loads) : null;
  $("gpuValue").innerHTML = top == null ? "—" : `${top.toFixed(0)}<small>%</small>`;
  $("gpuLabel").textContent = top == null ? "load not reported"
    : gpus.length > 1 ? "busiest GPU" : "utilization";
  if (gpus.length === 1) {
    const g = gpus[0];
    $("gpuSummary").textContent = [g.cores ? `${g.cores} GPU cores` : "",
      g.unified ? "unified memory" : g.memTotal ? `${fmtBytes(g.memTotal, 0)} VRAM` : ""]
      .filter(Boolean).join(" · ") || g.vendor || "Graphics";
  } else {
    $("gpuSummary").textContent = `${gpus.length} GPUs`;
  }

  // One row per GPU; rows are reused so the bars animate.
  const list = $("gpuList");
  while (list.children.length > gpus.length) list.lastChild.remove();
  gpus.forEach((g, i) => {
    let li = list.children[i];
    if (!li) {
      li = document.createElement("li");
      li.innerHTML = '<div class="gpu-top"><span class="gpu-name"></span><span class="chip"></span>' +
        '<span class="pct"></span></div><div class="bar"><i></i></div>' +
        '<div class="gpu-meta"><span></span><span></span></div>';
      list.appendChild(li);
    }
    const ci = charted.findIndex((x) => x.i === i);
    li.style.setProperty("--c", `var(${GPU_COLORS[ci >= 0 ? ci : 0]})`);
    const name = li.querySelector(".gpu-name");
    name.textContent = g.name;
    name.title = g.name;
    const chip = li.querySelector(".chip");
    chip.textContent = g.vendor;
    // Skip the chip when the name already says the vendor ("NVIDIA GeForce ...").
    chip.hidden = !g.vendor || g.name.toLowerCase().startsWith(g.vendor.toLowerCase());
    li.querySelector(".pct").textContent = g.util == null ? "n/a" : fmtPct(g.util);
    li.querySelector(".pct").title = g.util == null ? "This driver doesn't report GPU load" : "";
    li.querySelector(".bar > i").style.width = `${g.util ?? 0}%`;
    const meta = li.querySelectorAll(".gpu-meta span");
    meta[0].textContent = gpuMemText(g);
    meta[1].textContent = [g.temp != null ? fmtTemp(g.temp) : "",
                           g.cores && gpus.length > 1 ? `${g.cores} cores` : ""].filter(Boolean).join(" · ");
  });
}

function renderDisks(disks) {
  const list = $("diskList");
  const total = disks.reduce((a, d) => a + d.total, 0);
  const used = disks.reduce((a, d) => a + d.used, 0);
  $("diskSummary").textContent = disks.length
    ? `${fmtBytes(used)} of ${fmtBytes(total)} used` : "No volumes found";
  // Reuse rows keyed by mount point so bar widths animate between samples.
  const rows = new Map([...list.children].map((li) => [li.dataset.mount, li]));
  const keep = new Set();
  for (const d of disks) {
    let li = rows.get(d.mount);
    if (!li) {
      li = document.createElement("li");
      li.dataset.mount = d.mount;
      li.innerHTML = '<div class="disk-top"><span class="disk-name"></span><span class="pct"></span></div>' +
                     '<div class="bar"><i></i></div><div class="disk-meta"><span></span><span></span></div>';
      list.appendChild(li);
    }
    keep.add(d.mount);
    const pct = d.total ? (d.used / d.total) * 100 : 0;
    const name = li.querySelector(".disk-name");
    name.textContent = d.mount;
    const fs = document.createElement("em");
    fs.textContent = d.fs;
    name.appendChild(fs);
    li.querySelector(".pct").textContent = fmtPct(pct);
    const bar = li.querySelector(".bar > i");
    bar.style.width = `${pct}%`;
    bar.className = level(pct);
    const meta = li.querySelectorAll(".disk-meta span");
    meta[0].textContent = `${fmtBytes(d.used)} used`;
    meta[1].textContent = `${fmtBytes(d.free)} free of ${fmtBytes(d.total)}`;
  }
  for (const [mount, li] of rows) if (!keep.has(mount)) li.remove();
}

// ------------------------------------------------------------ processes

const procKey = {
  name: (p) => p.name.toLowerCase(),
  pid: (p) => p.pid,
  cpu: (p) => p.cpu,
  mem: (p) => p.mem,
  // Unknown I/O (another user's process) sorts below zero.
  disk: (p) => (p.diskRead == null ? -1 : p.diskRead + (p.diskWrite ?? 0)),
};

function compareProcs(a, b) {
  const { key, asc } = state.sort;
  const ka = procKey[key](a), kb = procKey[key](b);
  let r = typeof ka === "string" ? ka.localeCompare(kb) : ka - kb;
  if (r === 0) r = a.pid - b.pid;
  return asc ? r : -r;
}

const matches = (p, f) => p.name.toLowerCase().includes(f) || String(p.pid).startsWith(f) ||
  (state.settings.showCommands && (commandOf(p) ?? "").toLowerCase().includes(f)) ||
  (state.settings.showPorts && portsOf(p).toLowerCase().includes(f));

// ---- command lines, asked for once per process and only while they are shown

/** @type {Map<number, {name: string, text: string | null}>}  by PID; null: on its way */
const commands = new Map();
/** The command line, "" if it can't be read, or null if it isn't known yet. */
function commandOf(p) {
  const c = commands.get(p.pid);
  return c && c.name === p.name ? c.text : null;   // PIDs get reused
}

/** Fetches the ones still missing for `procs`, then calls `done`. */
async function loadCommands(procs, done) {
  const missing = procs.filter((p) => commands.get(p.pid)?.name !== p.name);
  if (!missing.length) return;
  const asked = missing.map((p) => ({ name: p.name, text: null }));
  missing.forEach((p, i) => commands.set(p.pid, asked[i]));
  try {
    const texts = await api.processCommands(missing.map((p) => p.pid));
    asked.forEach((c, i) => { c.text = texts[i] ?? ""; });
  } catch (_) {
    asked.forEach((c) => { c.text = ""; });
  }
  done();
}

function forgetExitedCommands(procs) {
  const alive = new Set(procs.map((p) => p.pid));
  for (const pid of commands.keys()) if (!alive.has(pid)) commands.delete(pid);
}

// ---- open ports, which come and go: read every few seconds while shown

const portsEvery = 2000;   // ms
/** @type {Map<number, string>}  "TCP 8080, UDP 5353 (localhost)" by PID */
let ports = new Map();
let portsReadAt = -Infinity;
let portsLoading = false;

const portsOf = (p) => ports.get(p.pid) ?? "";

/** Reads them if it's time to, then calls `done`. */
async function loadPorts(procs, done) {
  if (portsLoading || performance.now() - portsReadAt < portsEvery) return;
  portsLoading = true;
  /** @type {Map<number, string>} */
  const next = new Map();
  try {
    const found = await api.processPorts(procs.map((p) => p.pid));
    found.sort((a, b) => a.protocol.localeCompare(b.protocol) || a.port - b.port);
    for (const { pid, protocol, port, address } of found) {
      const text = `${protocol} ${port}` + (address ? ` (${address})` : "");
      next.set(pid, next.has(pid) ? `${next.get(pid)}, ${text}` : text);
    }
  } catch (_) { /* shown as none; tried again next time */ }
  ports = next;
  portsReadAt = performance.now();
  portsLoading = false;
  done();
}

function setShowPorts(on) {
  state.settings.showPorts = on;
  $("procPorts").setAttribute("aria-pressed", String(on));
  portsReadAt = -Infinity;
  updateFilterHint();
  renderProcs();
}
$("procPorts").addEventListener("click", () => {
  setShowPorts(!state.settings.showPorts);
  saveSettings();
});

function updateFilterHint() {
  const { showPorts, showCommands } = state.settings;
  $("procFilter").placeholder = showPorts && showCommands ? "Name, port, command" :
    showPorts ? "Name, PID, port" : showCommands ? "Name, PID, command" : "Filter by name or PID";
}

function setShowCommands(on) {
  state.settings.showCommands = on;
  $("procCommands").setAttribute("aria-pressed", String(on));
  updateFilterHint();
  renderProcs();
}
$("procCommands").addEventListener("click", () => {
  setShowCommands(!state.settings.showCommands);
  saveSettings();
});

/** The rows to show, in order: `depth` and `kids` are for the tree view. */
function procRows(procs) {
  const f = state.filter;
  if (state.view === "list") {
    return (f ? procs.filter((p) => matches(p, f)) : [...procs])
      .sort(compareProcs).map((p) => ({ p, depth: 0, kids: 0, open: false }));
  }
  // Tree: children under their parent. A process whose parent we can't see
  // (another user's, or launchd/init when not root) is a root.
  const byPid = new Map(procs.map((p) => [p.pid, p]));
  const children = new Map();
  const roots = [];
  for (const p of procs) {
    if (p.ppid !== p.pid && byPid.has(p.ppid)) {
      if (!children.has(p.ppid)) children.set(p.ppid, []);
      children.get(p.ppid).push(p);
    } else roots.push(p);
  }
  // Filtering keeps each match's ancestors, so the structure stays readable.
  let keep = null;
  if (f) {
    keep = new Set();
    for (const p of procs) {
      if (!matches(p, f)) continue;
      for (let q = p, n = 0; q && !keep.has(q.pid) && n < 64; q = byPid.get(q.ppid), n++) keep.add(q.pid);
    }
  }
  const rows = [];
  const seen = new Set();
  const walk = (nodes, depth) => {
    for (const p of [...nodes].sort(compareProcs)) {
      if ((keep && !keep.has(p.pid)) || seen.has(p.pid)) continue;
      seen.add(p.pid);
      const kids = (children.get(p.pid) || []).filter((c) => !keep || keep.has(c.pid));
      const open = Boolean(keep) || !state.collapsed.has(p.pid);
      rows.push({ p, depth, kids: kids.length, open });
      if (open && kids.length) walk(kids, depth + 1);
    }
  };
  walk(roots, 0);
  return rows;
}

function renderProcs() {
  const s = state.last;
  if (!s) return;
  const { key, asc } = state.sort;
  const showCommands = state.settings.showCommands;
  if (showCommands) {
    forgetExitedCommands(s.procs);
    loadCommands(s.procs, renderProcs);
  }
  const showPorts = state.settings.showPorts;
  if (showPorts) loadPorts(s.procs, renderProcs);
  const rows = procRows(s.procs);
  state.rowPids = rows.map((r) => r.p.pid);

  for (const th of document.querySelectorAll(".proc-table th")) {
    th.classList.toggle("sorted", th.dataset.sort === key);
    th.classList.toggle("asc", th.dataset.sort === key && asc);
  }

  // The selected process may have exited.
  if (state.selected && !s.procs.some((p) => p.pid === state.selected.pid)) selectProc(null);

  const body = $("procBody");
  // Rebuild rows in place, reusing existing <tr> elements.
  while (body.children.length > rows.length) body.lastChild.remove();
  const tree = state.view === "tree";
  rows.forEach(({ p, depth, kids, open }, i) => {
    let tr = body.children[i];
    if (!tr) {
      tr = document.createElement("tr");
      tr.innerHTML = '<td class="col-name"><div class="tree-name">' +
        '<button type="button" class="twisty" tabindex="-1" aria-label="Show or hide child processes">▶</button>' +
        "<span></span></div><div class=\"ports\" hidden></div><div class=\"cmd\" hidden></div></td><td class=\"num pid\"></td>" +
        '<td class="num"><div class="cpu-cell"><span class="mini"><i></i></span><b></b></div></td>' +
        '<td class="num"></td><td class="num"></td>';
      body.appendChild(tr);
    }
    tr.dataset.pid = p.pid;
    tr.classList.toggle("selected", state.selected?.pid === p.pid);
    const td = tr.children;
    td[0].style.paddingLeft = tree ? `${12 + depth * 16}px` : "";
    const twisty = td[0].querySelector(".twisty");
    twisty.hidden = !tree;
    twisty.classList.toggle("leaf", kids === 0);
    twisty.classList.toggle("open", open);
    const name = td[0].querySelector("span");
    name.textContent = p.name;
    td[0].title = tree && kids > 0 && !open ? `${p.name} (${kids} hidden)` : p.name;
    const cmd = td[0].querySelector(".cmd");
    cmd.hidden = !showCommands;
    if (showCommands) {
      const text = commandOf(p);
      // Only on a change, which keeps the scroll position of a long one.
      const shown = text === null ? "…" : text || "Not readable for this process";
      if (cmd.textContent !== shown) cmd.textContent = shown;
      cmd.classList.toggle("indent", tree);
      if (text) td[0].title = text;
    }
    const openPorts = showPorts ? portsOf(p) : "";
    const portLine = td[0].querySelector(".ports");
    portLine.hidden = !openPorts;
    if (portLine.textContent !== openPorts) portLine.textContent = openPorts;
    portLine.classList.toggle("indent", tree);
    if (openPorts) td[0].title += `\nOpen ports: ${openPorts}`;
    td[1].textContent = p.pid;
    // Like `top`, 100% is one full core; the bar caps there.
    tr.querySelector(".mini i").style.width = `${Math.min(100, p.cpu)}%`;
    tr.querySelector("b").textContent = fmtPct(p.cpu, 1);
    td[3].textContent = fmtBytes(p.mem);
    if (p.diskRead == null) {
      td[4].textContent = "—";
      td[4].title = "Not readable for this process";
      td[4].classList.add("zero");
    } else {
      const total = p.diskRead + (p.diskWrite ?? 0);
      td[4].textContent = fmtRate(total);
      td[4].title = `Read ${fmtRate(p.diskRead)} · Write ${fmtRate(p.diskWrite ?? 0)}`;
      td[4].classList.toggle("zero", total < 1);
    }
  });
  $("procEmpty").hidden = rows.length > 0;

  const hidden = s.procCount - s.procVisible;
  $("procNote").textContent = `${s.procVisible} processes · CPU % per core` +
    (hidden > 0 ? ` · ${hidden} more owned by other users or protected` : "");
  $("adminLink").hidden = !(hidden > 0 && state.canElevate);
}

/** @param {{pid: number, name: string} | null} p */
function selectProc(p) {
  state.selected = p ? { pid: p.pid, name: p.name } : null;
  if (p && !$("details").hidden) showDetails(p);   // follows the selection
  for (const b of document.querySelectorAll(".proc-actions button")) b.disabled = !p;
  for (const tr of $("procBody").children) {
    tr.classList.toggle("selected", Boolean(p) && Number(tr.dataset.pid) === p.pid);
  }
}

// ---- the details panel

const historyLength = 120;   // samples, as in the other charts
/** @type {Map<number, {name: string, times: number[], cpu: number[], mem: number[]}>}
 *  Recent CPU and memory of every process, so the charts start out filled. */
const procHistory = new Map();

/** @param {Snapshot} s */
function recordHistory(s) {
  const alive = new Set();
  for (const p of s.procs) {
    alive.add(p.pid);
    let h = procHistory.get(p.pid);
    if (!h || h.name !== p.name) procHistory.set(p.pid, h = { name: p.name, times: [], cpu: [], mem: [] });
    h.times.push(s.time); h.cpu.push(p.cpu); h.mem.push(p.mem);
    if (h.times.length > historyLength) { h.times.shift(); h.cpu.shift(); h.mem.shift(); }
  }
  const shown = details.proc?.pid;   // an exited process keeps its charts while shown
  for (const pid of procHistory.keys()) if (!alive.has(pid) && pid !== shown) procHistory.delete(pid);
}

const detailsEvery = 2000;   // ms
const details = {
  /** @type {{pid: number, name: string} | null} */
  proc: null,
  readAt: -Infinity,
  exited: false,
  cpu: new TimeChart($("detailsCpuChart"), {
    series: [{ key: "cpu", label: "CPU", color: "--cpu" }], capacity: historyLength,
    minMax: 10, axis: false, format: (v) => fmtPct(v, 1),
  }),
  mem: new TimeChart($("detailsMemChart"), {
    series: [{ key: "mem", label: "Memory", color: "--mem" }], capacity: historyLength,
    minMax: 1024 * 1024, axis: false, format: (v) => fmtBytes(v),
  }),
};
charts.detailsCpu = details.cpu;   // redrawn when the theme changes
charts.detailsMem = details.mem;

/** @param {{pid: number, name: string}} p */
function showDetails(p) {
  const same = details.proc?.pid === p.pid && details.proc.name === p.name;
  $("details").hidden = false;
  if (same) return;
  details.proc = { pid: p.pid, name: p.name };
  details.readAt = -Infinity;
  details.exited = false;
  $("detailsName").textContent = p.name;
  $("detailsFacts").textContent = $("detailsLists").textContent = "";
  $("details").scrollTop = 0;
  if (state.last) updateDetails(state.last);
}

function closeDetails() {
  $("details").hidden = true;
  details.proc = null;
}
$("detailsClose").addEventListener("click", closeDetails);

/** @param {Snapshot} s */
function updateDetails(s) {
  const shown = details.proc;
  if (!shown) return;
  const p = s.procs.find((q) => q.pid === shown.pid && q.name === shown.name);
  const h = procHistory.get(shown.pid);
  if (h && h.name === shown.name) {
    details.cpu.show(h.times, [h.cpu]);
    details.mem.show(h.times, [h.mem]);
  }
  if (!p) details.exited = true;
  $("detailsNote").textContent = `PID ${shown.pid}` + (details.exited ? " · Exited" : "");
  $("detailsCpu").textContent = p && !details.exited ? fmtPct(p.cpu, 1) : "—";
  $("detailsMem").textContent = p && !details.exited ? fmtBytes(p.mem) : "—";
  if (!details.exited && performance.now() - details.readAt >= detailsEvery) readDetails(shown, p);
}

/** @param {{pid: number, name: string}} shown @param {ProcSnapshot} p */
async function readDetails(shown, p) {
  details.readAt = performance.now();
  let d;
  try { d = await api.processDetails(shown.pid, shown.name); } catch (_) { return; }
  if (details.proc !== shown || !d.found) return;   // another one was picked, or it's gone

  const parent = state.last?.procs.find((q) => q.pid === p.ppid);
  const windows = document.documentElement.dataset.platform === "windows";
  const started = d.started ? new Date(d.started) : null;
  setFacts([
    ["User", d.user],
    ["Started", started && `${started.toLocaleString()} (${fmtUptime(Math.max(0, (Date.now() - d.started) / 1000))} ago)`],
    ["Parent", parent ? `${parent.name} (${p.ppid})` : p.ppid ? `PID ${p.ppid}` : ""],
    ["Threads", d.threads || ""],
    [windows ? "Handles" : "Open files", d.descriptors >= 0 ? d.descriptors : ""],
    ["Program", d.path, true],
    ["Folder", d.folder, true],
    ["Command", d.command, true],
  ]);
  const at = (address, port) => `${address.includes(":") ? `[${address}]` : address || "*"}:${port}`;
  setList("ports", "Open ports", d.ports.map((o) =>
    `${o.protocol} ${o.port}${o.address ? ` (${o.address})` : ""}`), true);
  setList("connections", "Connections", d.connections.map((c) =>
    `${c.protocol} ${at(c.address, c.port)} → ${at(c.remote, c.remotePort)}${c.state ? `  ${c.state}` : ""}`), false);
  setList("files", "Files", d.files, false);
}

/** Label, value and whether it's shown in monospace; ones without a value are left out. */
function setFacts(facts) {
  const dl = $("detailsFacts");
  const known = facts.filter(([, value]) => value !== "" && value != null);
  if (dl.children.length !== known.length * 2) {
    dl.textContent = "";
    for (let i = 0; i < known.length; i++) {
      dl.append(document.createElement("dt"), document.createElement("dd"));
    }
  }
  known.forEach(([label, value, mono], i) => {
    const [dt, dd] = [dl.children[i * 2], dl.children[i * 2 + 1]];
    dt.textContent = label;
    dd.classList.toggle("mono", Boolean(mono));
    if (dd.textContent !== String(value)) dd.textContent = value;   // keeps a text selection
  });
}

const maxListed = 500;
/** A list that can be folded; it stays as the user left it between updates. */
function setList(id, label, items, open) {
  let el = $("detailsLists").querySelector(`[data-list="${id}"]`);
  if (!el) {
    el = document.createElement("details");
    el.dataset.list = id;
    el.open = open;
    el.innerHTML = "<summary></summary><ul></ul>";
    $("detailsLists").append(el);
  }
  el.hidden = items.length === 0;
  const text = items.slice(0, maxListed);
  if (items.length > maxListed) text.push(`… and ${items.length - maxListed} more`);
  if (el.dataset.items === text.join("\n")) return;
  el.dataset.items = text.join("\n");
  el.querySelector("summary").innerHTML = `${label} <span>${items.length}</span>`;
  el.querySelector("ul").replaceChildren(...text.map((t) => {
    const li = document.createElement("li");
    li.textContent = t;
    return li;
  }));
}

$("procBody").addEventListener("dblclick", (e) => {
  const tr = e.target.closest("tr");
  if (!tr || e.target.closest(".twisty")) return;
  const p = procByPid(Number(tr.dataset.pid));
  if (p) { selectProc(p); showDetails(p); }
});

// ---- relaunching as administrator

function askForAdmin() {
  $("settings").close();
  api.relaunchAsAdmin().catch((err) => toast(`Couldn't relaunch: ${err}`, true));
}
$("adminLink").addEventListener("click", askForAdmin);
$("adminBtn").addEventListener("click", askForAdmin);
window.llElevation = (outcome, message) => {
  if (outcome === "elStarted") toast("Relaunching as administrator…");
  else if (outcome === "elFailed") toast(`Couldn't relaunch as administrator: ${message}`, true);
};

// ---- maximizing the card to the whole window

let scrollBeforeMax = 0;

/** @param {boolean} on */
function setProcsMaximized(on) {
  const card = document.querySelector(".procs");
  if (card.classList.contains("maximized") === on) return;
  if (on) scrollBeforeMax = window.scrollY;
  card.classList.toggle("maximized", on);
  document.documentElement.classList.toggle("has-maximized", on);
  // Nothing behind the card should take keyboard focus.
  for (const el of document.querySelectorAll(".topbar, .grid > .card:not(.procs)")) el.inert = on;
  const label = on ? "Restore" : "Maximize";
  $("procMax").title = on ? `${label} (Esc)` : label;
  $("procMax").setAttribute("aria-label", `${label} Processes`);
  // The page is shorter without the card, which moves the scroll position.
  if (!on) window.scrollTo(0, scrollBeforeMax);
}
const procsMaximized = () => document.querySelector(".procs").classList.contains("maximized");
$("procMax").addEventListener("click", () => setProcsMaximized(!procsMaximized()));

const procByPid = (pid) => state.last?.procs.find((p) => p.pid === pid) ?? null;

$("procBody").addEventListener("click", (e) => {
  const tr = e.target.closest("tr");
  if (!tr) return;
  const pid = Number(tr.dataset.pid);
  if (e.target.closest(".twisty")) {
    if (state.collapsed.has(pid)) state.collapsed.delete(pid);
    else state.collapsed.add(pid);
    renderProcs();
    return;
  }
  selectProc(state.selected?.pid === pid ? null : procByPid(pid));
});

$("procBody").addEventListener("contextmenu", (e) => {
  const tr = e.target.closest("tr");
  if (!tr) return;
  e.preventDefault();
  selectProc(procByPid(Number(tr.dataset.pid)));
  const menu = $("procMenu");
  menu.hidden = false;
  const { innerWidth: w, innerHeight: h } = window;
  const r = menu.getBoundingClientRect();
  menu.style.left = `${Math.min(e.clientX, w - r.width - 8)}px`;
  menu.style.top = `${Math.min(e.clientY, h - r.height - 8)}px`;
  menu.querySelector("button").focus();
});

const hideProcMenu = () => { $("procMenu").hidden = true; };
document.addEventListener("click", (e) => { if (!e.target.closest("#procMenu")) hideProcMenu(); });
window.addEventListener("blur", hideProcMenu);
document.addEventListener("scroll", hideProcMenu, true);

for (const el of [$("procMenu"), document.querySelector(".proc-actions")]) {
  el.addEventListener("click", (e) => {
    const b = e.target.closest("button[data-action]");
    if (!b || b.disabled) return;
    hideProcMenu();
    procAction(b.dataset.action);
  });
}

for (const b of document.querySelectorAll('[data-view="procView"] button')) {
  b.addEventListener("click", () => {
    state.view = b.dataset.value;
    for (const o of b.parentElement.children) o.setAttribute("aria-checked", String(o === b));
    renderProcs();
  });
}

document.addEventListener("keydown", (e) => {
  if (document.querySelector("dialog[open]") || e.target instanceof HTMLInputElement) return;
  if (e.key === "Escape" && !$("procMenu").hidden) { hideProcMenu(); return; }
  if (e.key === "Escape" && !$("details").hidden) { closeDetails(); return; }
  if (e.key === "Escape" && !state.selected) { setProcsMaximized(false); return; }
  if (!state.selected) return;
  if (e.key === "Escape") selectProc(null);
  else if (e.key === "Enter" && !e.target.closest("button, summary")) showDetails(state.selected);
  else if (e.key === "Delete" || (e.key === "Backspace" && (e.metaKey || e.ctrlKey))) {
    e.preventDefault();
    procAction(e.altKey || e.shiftKey ? "forceQuit" : "quit");
  } else if (e.key === "ArrowDown" || e.key === "ArrowUp") {
    e.preventDefault();
    const i = state.rowPids.indexOf(state.selected.pid);
    const next = state.rowPids[Math.max(0, Math.min(state.rowPids.length - 1, i + (e.key === "ArrowDown" ? 1 : -1)))];
    selectProc(procByPid(next));
    document.querySelector(`#procBody tr[data-pid="${next}"]`)?.scrollIntoView({ block: "nearest" });
  }
});

/** Resolves true if the user confirms. */
function confirmQuit(name, force) {
  const d = $("confirmQuit");
  $("confirmTitle").textContent = force ? `Force quit “${name}”?` : `Quit “${name}”?`;
  $("confirmText").textContent = force
    ? "It will end immediately. Anything it hasn't saved will be lost."
    : document.documentElement.dataset.platform === "windows"
      ? "Its windows will be asked to close, as if you had clicked their close buttons."
      : "It will be asked to quit, and may ask you to save changes first.";
  $("confirmOk").textContent = force ? "Force Quit" : "Quit";
  $("confirmOk").classList.toggle("danger", force);
  d.returnValue = "";
  d.showModal();
  return new Promise((resolve) => d.addEventListener("close", () => resolve(d.returnValue === "ok"), { once: true }));
}

let toastTimer = null;
function toast(message, error = false) {
  const t = $("toast");
  t.textContent = message;
  t.classList.toggle("error", error);
  t.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { t.hidden = true; }, error ? 6000 : 3000);
}

function copyText(text) {
  // The Clipboard API isn't available to pages loaded from a string in every
  // web view, so use a selection copy.
  const ta = document.createElement("textarea");
  ta.value = text;
  ta.style.position = "fixed";
  ta.style.opacity = "0";
  document.body.appendChild(ta);
  ta.select();
  const ok = document.execCommand("copy");
  ta.remove();
  return ok;
}

async function procAction(action) {
  const sel = state.selected;
  if (!sel) return;
  const { pid, name } = sel;
  try {
    if (action === "details") {
      showDetails(sel);
    } else if (action === "copyPid") {
      if (copyText(String(pid))) toast(`Copied PID ${pid}`);
    } else if (action === "copyCommand") {
      const [text] = await api.processCommands([pid]);
      if (!text) toast(`${name}'s command line can't be read`, true);
      else if (copyText(text)) toast(`Copied ${name}'s command line`);
    } else if (action === "reveal") {
      const r = await api.revealProcess(pid, name);
      if (!r.ok) toast(`Couldn't show ${name}: ${r.message}`, true);
    } else {
      const force = action === "forceQuit";
      if (!(await confirmQuit(name, force))) return;
      const r = await api.quitProcess(pid, name, force);
      if (r.ok) toast(force ? `Force quit ${name}` : `Asked ${name} to quit`);
      else toast(`Couldn't quit ${name}: ${r.message}`, true);
    }
  } catch (err) {
    toast(`Something went wrong: ${err}`, true);
  }
}

// ------------------------------------------------------------ startup

(async function start() {
  updateStatus();
  applyTheme();
  requestAnimationFrame(() => requestAnimationFrame(() =>
    document.documentElement.classList.remove("preload")));
  if (!window.__LL_SETTINGS__) {
    try {
      Object.assign(state.settings, (await api.loadSettings()) || {});
      applyTheme();
    } catch (_) { /* defaults */ }
  }
  state.settings.tempUnit ??= localeTempUnit();
  setSegmented("interval", state.settings.interval);
  setSegmented("tempUnit", state.settings.tempUnit);
  setSegmented("tray", state.settings.tray);
  setShowCommands(Boolean(state.settings.showCommands));
  setShowPorts(Boolean(state.settings.showPorts));
  try {
    const [info, app] = await Promise.all([api.systemInfo(), api.appInfo()]);
    renderStatic(info, app);
  } catch (err) {
    console.error(err);
  }
  syncState();   // tells the sampler thread the interval; samples start arriving
})();

// ------------------------------------------------------------ mock backend

function createMockBackend() {
  // ?hybrid=0 previews a CPU whose cores are all alike.
  const params = new URLSearchParams(location.search);
  const kinds = params.get("hybrid") === "0" ? "" : "EEEEPPPPPPPPPP";
  const cores = kinds.length || 8;
  let t = 0, rx = 4e9, tx = 1.2e9;
  const names = ["WindowServer", "kernel_task", "Code Helper (Renderer)", "Safari", "Mail",
    "Spotlight", "loadline", "Finder", "Dock", "Music", "Terminal", "mds_stores",
    "photoanalysisd", "Slack Helper", "docker", "zsh", "node", "cloudd", "bird", "nsurlsessiond"];
  const procs = names.map((name, i) => ({ pid: 100 + i * 37, name, base: Math.random() * 30,
    // A small tree: the first three hang off launchd/init, the rest off earlier ones.
    ppid: i < 3 ? 1 : 100 + ((i * 7) % i) * 37 }));
  const wave = (k, a = 1) => (Math.sin(t / k) + 1) / 2 * a;
  let settings = { theme: "system", interval: 1000 };
  // ?tray previews the tray settings; ?gpus=0..3 previews the layout without a GPU or with several.
  const gpuCount = Math.min(3, Number(params.get("gpus") ?? 1));
  const mockGpus = [
    { name: "Mock Discrete GPU", vendor: "NVIDIA", unified: false, cores: 0, memTotal: 12 * 2 ** 30, temp: 54 },
    { name: "Mock Integrated GPU", vendor: "Intel", unified: true, cores: 0, memTotal: null, temp: null },
    { name: "Mock Apple GPU", vendor: "Apple", unified: true, cores: 20, memTotal: null, temp: null },
  ].slice(0, gpuCount);
  let timer = null;
  const mock = {
    systemInfo: async () => ({
      hostname: "preview.local", os: "Browser preview", kernel: "—", arch: "—",
      cpuModel: "Mock CPU", logicalCores: cores, physicalCores: cores, totalMemory: 32 * 2 ** 30,
      coreKinds: kinds,
    }),
    appInfo: async () => ({ name: "Loadline", version: "dev", nim: "—", platform: "web", tray: params.has("tray"),
      admin: params.has("admin"), canElevate: !params.has("admin") }),
    loadSettings: async () => settings,
    saveSettings: async (s) => { settings = { ...s }; },
    setNativeTheme: async () => null,
    quitProcess: async (pid, name, force) => (name === "kernel_task"
      ? { ok: false, message: "That is a core system process." }
      : { ok: true, message: "" }),
    processPorts: async (pids) => pids.filter((pid) => pid % 3 === 0).flatMap((pid) => [
      { pid, protocol: "UDP", port: 5353, address: "" },
      ...Array.from({ length: pid % 7 }, (_, i) =>
        ({ pid, protocol: "TCP", port: 3000 + pid + i, address: i % 2 ? "" : "localhost" })),
    ]),
    processDetails: async (pid, name) => ({
      found: true, path: `/Applications/${name}.app/Contents/MacOS/${name}`,
      command: (await mock.processCommands([pid]))[0], user: "me", folder: "/",
      started: Date.now() - pid * 60000, threads: pid % 40 + 1, descriptors: pid % 90 + 12,
      files: Array.from({ length: pid % 30 }, (_, i) => `/Users/me/Library/Caches/${name}/item ${i}.db`),
      connections: Array.from({ length: pid % 5 }, (_, i) => ({ pid, protocol: "TCP", state: "Connected",
        address: "192.0.2.10", port: 50000 + i, remote: i % 2 ? "2001:db8::1" : "198.51.100.7", remotePort: 443 })),
      ports: await mock.processPorts([pid]),
    }),
    relaunchAsAdmin: async () => { window.llElevation("elFailed", "Not available in the browser preview."); },
    processCommands: async (pids) => pids.map((pid) => {
      const name = procs.find((p) => p.pid === pid)?.name;
      return !name || name === "kernel_task" ? "" : `/Applications/${name}.app/Contents/MacOS/${name} ` +
        "--type=renderer --lang=en-US --user-data-dir='/Users/me/Library/Application Support/Example' ".repeat(pid % 5);
    }),
    revealProcess: async () => ({ ok: false, message: "Not available in the browser preview." }),
    // Stands in for the sampler thread: pushes a mock sample every interval.
    setUiState: async (st) => {
      clearInterval(timer);
      if (!st.paused) timer = setInterval(() => window.llOnSample(mock.sample()), st.interval);
      return null;
    },
    sample: () => {
      t++;
      const coreVals = Array.from({ length: cores }, (_, i) =>
        Math.min(100, Math.max(0, wave(5 + i, 60) + Math.random() * 25 - (i > 5 ? 20 : 0))));
      const total = coreVals.reduce((a, b) => a + b, 0) / cores;
      const freq = coreVals.map((v, i) => (v < 3 ? null
        : kinds[i] === "E" ? 1020 + v * 15 : kinds[i] === "P" ? 1260 + v * 32 : 2400 + v * 20));
      const avg = (xs) => { const a = xs.filter((x) => x != null); return a.length ? a.reduce((p, q) => p + q, 0) / a.length : null; };
      const groups = [...new Set(kinds || " ")].map((k) => {
        const idx = coreVals.map((_, i) => i).filter((i) => (kinds[i] || " ") === k);
        return { kind: k.trim(), name: k === "E" ? "Efficiency" : k === "P" ? "Performance" : "Cores", cores: idx,
                 load: avg(idx.map((i) => coreVals[i])), freq: avg(idx.map((i) => freq[i])) };
      });
      const dl = 2e5 + wave(7, 3e6) + Math.random() * 5e5, ul = 5e4 + wave(9, 6e5) + Math.random() * 1e5;
      rx += dl; tx += ul;
      const used = (14 + wave(30, 6) + Math.random()) * 2 ** 30;
      return {
        time: Date.now(), uptime: 86400 * 3 + 3600 * 5 + t, load: [2.1 + wave(10), 1.9, 1.7],
        cpu: { total, user: total * 0.68, system: total * 0.32, idle: 100 - total, cores: coreVals,
               groups, freq, freqAvg: avg(freq), temp: 44 + wave(12, 18) },
        mem: { total: 32 * 2 ** 30, used, available: 32 * 2 ** 30 - used, swapTotal: 2 ** 31, swapUsed: 2 ** 29, split: null },
        disks: [
          { mount: "/", fs: "apfs", total: 994e9, used: 612e9, free: 382e9 },
          { mount: "/Volumes/Backup", fs: "exfat", total: 2e12, used: 1.82e12, free: 0.18e12 },
        ],
        drive: null,
        net: { rxRate: dl, txRate: ul, rxTotal: rx, txTotal: tx },
        gpus: mockGpus.map((g, i) => ({ ...g,
          // The integrated mock GPU's driver "doesn't report" load or memory.
          util: g.vendor === "Intel" ? null : Math.min(100, wave(6 + i * 3, 80) + Math.random() * 10),
          memUsed: g.vendor === "Intel" ? null : (3 + wave(20, 2)) * 2 ** 30,
          temp: g.temp == null ? null : g.temp + wave(15, 12) })),
        procs: procs.map((p, i) => ({ pid: p.pid, ppid: p.ppid, name: p.name,
          cpu: Math.max(0, p.base * Math.random() * 2), mem: (p.base + 1) * 4e7, footprint: 0,
          // kernel_task's counters are "not readable", like another user's process.
          diskRead: i === 1 ? null : Math.random() < 0.7 ? 0 : Math.random() * 3e6,
          diskWrite: i === 1 ? null : Math.random() < 0.6 ? 0 : Math.random() * 1e6 })),
        procCount: 512, procVisible: 388,
      };
    },
  };
  return mock;
}
