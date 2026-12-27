// Tiny dependency-free time-series chart on <canvas>.
// Crisp on HiDPI screens, re-reads theme colours from CSS on every draw,
// and shows a crosshair tooltip on hover.
"use strict";

class TimeChart {
  /**
   * @param {HTMLCanvasElement} canvas
   * @param {object} opts
   *   series:   [{ key, label, color: "--css-var" }]
   *   capacity: number of points kept
   *   max:      fixed y max (e.g. 100) or null for auto
   *   minMax:   smallest auto y max, so an idle series doesn't get a 0..1 scale
   *   format:   value -> string (axis labels and tooltip)
   *   axis:     show y-axis labels
   *   timeAxis: show "now / 30s / 1m" labels under the plot
   *   stacked:  draw series on top of each other (e.g. user + system CPU)
   *   fill:     draw gradient area under lines
   */
  constructor(canvas, opts) {
    this.canvas = canvas;
    this.ctx = canvas.getContext("2d");
    this.opts = Object.assign({ capacity: 120, max: null, minMax: 1, format: (v) => v.toFixed(0),
                                axis: true, timeAxis: false, stacked: false,
                                fill: true }, opts);
    this.times = [];
    this.data = this.opts.series.map(() => []);
    this.hover = -1;
    new ResizeObserver(() => this.draw()).observe(canvas.parentElement);
    canvas.addEventListener("mousemove", (e) => this.onMove(e));
    canvas.addEventListener("mouseleave", () => { this.hover = -1; hideTooltip(); this.draw(); });
  }

  push(time, values) {
    this.times.push(time);
    values.forEach((v, i) => this.data[i].push(v));
    if (this.times.length > this.opts.capacity) {
      this.times.shift();
      this.data.forEach((d) => d.shift());
    }
    this.draw();
    if (this.hover >= 0) this.showTip();
  }

  /** Shows arrays kept elsewhere instead of pushed points. */
  show(times, data) {
    this.times = times;
    this.data = data;
    this.draw();
    if (this.hover >= 0) this.showTip();
  }

  geometry() {
    const w = this.canvas.clientWidth, h = this.canvas.clientHeight;
    const left = this.opts.axis ? (this.axisW || 38) : 0, top = 6;
    const bottom = this.opts.timeAxis ? 20 : this.opts.axis ? 6 : 2;
    return { w, h, left, top, plotW: Math.max(1, w - left), plotH: Math.max(1, h - top - bottom) };
  }

  yMax() {
    if (this.opts.max != null) return this.opts.max;
    let m = 0;
    for (const d of this.plotted()) for (const v of d) if (v > m) m = v;
    return niceCeil(Math.max(m, this.opts.minMax));
  }

  /** The y values actually drawn: cumulative sums when stacked. */
  plotted() {
    if (!this.opts.stacked) return this.data;
    const out = [];
    this.data.forEach((d, si) => out.push(d.map((v, i) => v + (si ? out[si - 1][i] : 0))));
    return out;
  }

  draw() {
    const { canvas, ctx } = this;
    const dpr = window.devicePixelRatio || 1;
    const g = this.geometry();
    if (canvas.width !== Math.round(g.w * dpr) || canvas.height !== Math.round(g.h * dpr)) {
      canvas.width = Math.round(g.w * dpr);
      canvas.height = Math.round(g.h * dpr);
    }
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, g.w, g.h);

    const css = getComputedStyle(document.documentElement);
    const max = this.yMax();
    ctx.font = `10.5px ${css.getPropertyValue("--font")}`;
    if (this.opts.axis) {
      // Size the label gutter to the widest y label (e.g. "1000 B").
      let widest = 0;
      for (let k = 1; k <= 4; k++) {
        widest = Math.max(widest, ctx.measureText(this.opts.format((max * k) / 4)).width);
      }
      this.axisW = Math.ceil(widest) + 10;
      Object.assign(g, this.geometry());
    }
    const cap = this.opts.capacity;
    const step = g.plotW / (cap - 1);
    const x = (i, n) => g.left + g.plotW - (n - 1 - i) * step;
    const y = (v) => g.top + g.plotH - Math.min(v / max, 1) * g.plotH;

    // Grid lines and y labels.
    ctx.lineWidth = 1;
    ctx.strokeStyle = css.getPropertyValue("--grid");
    ctx.fillStyle = css.getPropertyValue("--text-3");
    ctx.textBaseline = "middle";
    ctx.textAlign = "right";
    for (let k = 0; k <= 4; k++) {
      const v = (max * k) / 4;
      const yy = Math.round(y(v)) + 0.5;
      ctx.beginPath();
      ctx.moveTo(g.left, yy);
      ctx.lineTo(g.w, yy);
      ctx.stroke();
      if (this.opts.axis && k > 0) ctx.fillText(this.opts.format(v), g.left - 8, yy);
    }

    // Time labels: relative age of the samples at fixed positions.
    const n = this.times.length;
    if (this.opts.timeAxis && n > 1) {
      ctx.fillStyle = css.getPropertyValue("--text-3");
      ctx.textBaseline = "alphabetic";
      const every = Math.round((cap - 1) / 4);
      for (let k = 0; k <= 4; k++) {
        const idx = n - 1 - k * every;
        if (idx < 0) break;
        ctx.textAlign = k === 0 ? "right" : k === 4 ? "left" : "center";
        const age = (this.times[n - 1] - this.times[idx]) / 1000;
        ctx.fillText(k === 0 ? "now" : fmtAge(age), x(idx, n), g.h - 4);
      }
    }

    // Series: smoothed lines; filled with a soft gradient, or as bands when stacked.
    const plotted = this.plotted();
    const trace = (path, d, from, to) => {
      // Smooth curve through d[from..to] (either direction); path must be at d[from].
      const dir = to >= from ? 1 : -1;
      for (let i = from + dir; dir > 0 ? i <= to : i >= to; i += dir) {
        const x0 = x(i - dir, n), x1 = x(i, n), mid = (x0 + x1) / 2;
        path.bezierCurveTo(mid, y(d[i - dir]), mid, y(d[i]), x1, y(d[i]));
      }
    };
    this.opts.series.forEach((s, si) => {
      const d = plotted[si];
      if (n < 2) return;
      const color = css.getPropertyValue(s.color).trim();
      const path = new Path2D();
      path.moveTo(x(0, n), y(d[0]));
      trace(path, d, 0, n - 1);
      if (this.opts.stacked) {
        const below = si ? plotted[si - 1] : null;
        const band = new Path2D(path);
        if (below) {
          band.lineTo(x(n - 1, n), y(below[n - 1]));
          trace(band, below, n - 1, 0);
        } else {
          band.lineTo(x(n - 1, n), g.top + g.plotH);
          band.lineTo(x(0, n), g.top + g.plotH);
        }
        band.closePath();
        ctx.fillStyle = withAlpha(color, 0.3);
        ctx.fill(band);
      } else if (this.opts.fill) {
        const area = new Path2D(path);
        area.lineTo(x(n - 1, n), g.top + g.plotH);
        area.lineTo(x(0, n), g.top + g.plotH);
        area.closePath();
        const grad = ctx.createLinearGradient(0, g.top, 0, g.top + g.plotH);
        grad.addColorStop(0, withAlpha(color, 0.28));
        grad.addColorStop(1, withAlpha(color, 0.0));
        ctx.fillStyle = grad;
        ctx.fill(area);
      }
      ctx.strokeStyle = color;
      ctx.lineWidth = this.opts.stacked ? 1.5 : 2;
      ctx.lineJoin = "round";
      ctx.stroke(path);
    });

    // Hover crosshair.
    if (this.hover >= 0 && this.hover < n) {
      const hx = Math.round(x(this.hover, n)) + 0.5;
      ctx.strokeStyle = css.getPropertyValue("--text-3");
      ctx.setLineDash([3, 3]);
      ctx.beginPath();
      ctx.moveTo(hx, g.top);
      ctx.lineTo(hx, g.top + g.plotH);
      ctx.stroke();
      ctx.setLineDash([]);
      this.opts.series.forEach((s, si) => {
        const v = plotted[si][this.hover];
        ctx.beginPath();
        ctx.arc(hx, y(v), 4, 0, Math.PI * 2);
        ctx.fillStyle = css.getPropertyValue("--surface");
        ctx.fill();
        ctx.lineWidth = 2;
        ctx.strokeStyle = css.getPropertyValue(s.color);
        ctx.stroke();
      });
    }
  }

  onMove(e) {
    const n = this.times.length;
    if (n === 0) return;
    const g = this.geometry();
    const rect = this.canvas.getBoundingClientRect();
    const step = g.plotW / (this.opts.capacity - 1);
    const fromRight = (g.left + g.plotW - (e.clientX - rect.left)) / step;
    const idx = Math.round(n - 1 - fromRight);
    this.hover = idx >= 0 && idx < n ? idx : -1;
    this.lastMouse = { x: e.clientX, y: e.clientY };
    this.draw();
    if (this.hover >= 0) this.showTip(); else hideTooltip();
  }

  showTip() {
    const t = new Date(this.times[this.hover]);
    const rows = this.opts.series.map((s, si) =>
      `<div class="t-row"><i class="swatch" style="--c: var(${s.color})"></i>${s.label}` +
      `<b>${this.opts.format(this.data[si][this.hover], true)}</b></div>`).join("");
    const total = this.opts.stacked
      ? `<div class="t-row t-total">Total<b>${this.opts.format(
          this.data.reduce((a, d) => a + d[this.hover], 0), true)}</b></div>` : "";
    showTooltip(`<div class="t-time">${t.toLocaleTimeString()}</div>${rows}${total}`,
                this.lastMouse.x, this.lastMouse.y);
  }
}

function fmtAge(secs) {
  const s = Math.round(secs);
  if (s < 60) return `${s}s`;
  const m = Math.floor(s / 60), r = s % 60;
  if (m < 60) return r ? `${m}m ${r}s` : `${m}m`;
  return `${Math.floor(m / 60)}h ${m % 60}m`;
}

function niceCeil(v) {
  const exp = Math.pow(10, Math.floor(Math.log10(v)));
  const f = v / exp;
  const nice = f <= 1 ? 1 : f <= 2 ? 2 : f <= 2.5 ? 2.5 : f <= 5 ? 5 : 10;
  return nice * exp;
}

function withAlpha(color, a) {
  if (color.startsWith("#")) {
    let hex = color.slice(1);
    if (hex.length === 3) hex = [...hex].map((c) => c + c).join("");
    const n = parseInt(hex, 16);
    return `rgba(${(n >> 16) & 255}, ${(n >> 8) & 255}, ${n & 255}, ${a})`;
  }
  return color;
}

const tooltipEl = () => document.getElementById("tooltip");
function showTooltip(html, mx, my) {
  const el = tooltipEl();
  el.innerHTML = html;
  el.hidden = false;
  const r = el.getBoundingClientRect();
  let left = mx + 14, top = my - r.height - 10;
  if (left + r.width > window.innerWidth - 8) left = mx - r.width - 14;
  if (top < 8) top = my + 16;
  el.style.left = `${left}px`;
  el.style.top = `${top}px`;
}
function hideTooltip() { tooltipEl().hidden = true; }
