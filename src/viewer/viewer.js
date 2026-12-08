"use strict";

// The atlas map viewer. Map data is reached only through `source`: `getMap(i)` (a promise of map i, counted from 0),
// `series(field)` (that field over all maps, for the timeline) and `fields()`. The static page reads it from the
// page itself; a served page (config.mode "live") fetches it, while the server is still reading the atlas.

const $ = (id) => document.getElementById(id);
const readJSON = (id) => JSON.parse($(id).textContent);
const config = readJSON("config");
const geometry = readJSON("geometry");

// ---------------------------------------------------------------------------
// Data source: everything embedded in the page
// ---------------------------------------------------------------------------

async function unpack(id) {
  const binary = atob($(id).textContent.trim());
  const packed = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) packed[i] = binary.charCodeAt(i);
  const stream = new Blob([packed]).stream().pipeThrough(new DecompressionStream("gzip"));
  return new Uint8Array(await new Response(stream).arrayBuffer());
}

/** The district numbers of the i-th map held in `bytes`. */
function districtsOf(bytes, i) {
  const size = config.rows * config.bytesPerRow;
  const raw = bytes.subarray(i * size, (i + 1) * size);
  if (config.bytesPerRow === 1) return raw;
  const districts = new Uint16Array(config.rows);
  for (let r = 0; r < config.rows; r++) districts[r] = raw[2 * r] | (raw[2 * r + 1] << 8);
  return districts;
}

async function embeddedSource() {
  const [bytes, metaBytes] = await Promise.all([unpack("maps-data"), unpack("meta-data")]);
  const meta = new TextDecoder().decode(metaBytes).split("\n").filter((l) => l).map((l) => JSON.parse(l));
  return {
    getMap(i) {
      return Promise.resolve({ districts: districtsOf(bytes, i), ...meta[i] });
    },
    series(field) {
      return Promise.resolve(meta.map((m) => (field === WEIGHT ? m.weight : m.data[field])));
    },
    fields() {
      const names = new Set();
      for (const [k, v] of Object.entries(meta[0].data)) if (typeof v === "number") names.add(k);
      return [...names].sort();
    },
  };
}

// ---------------------------------------------------------------------------
// Data source: a server on this computer
// ---------------------------------------------------------------------------

const CHUNK = 64;               // maps fetched at a time
const KEEP = 64;                // chunks kept: a few thousand maps

async function ask(route, params = {}) {
  const query = new URLSearchParams({ ...params, t: new URLSearchParams(location.search).get("t") });
  const response = await fetch(`${route}?${query}`);
  if (!response.ok) throw new Error(`the server answered ${response.status} to ${route}`);
  return response;
}

async function liveSource() {
  const chunks = new Map();     // chunk number -> promise of { count, bytes, meta }, least recently used first
  let fields = [];

  async function fetchChunk(c) {
    const params = { from: c * CHUNK, count: CHUNK };
    const [maps, meta] = await Promise.all([ask("/maps", params), ask("/meta", params)]);
    const lines = await meta.json();
    const bytes = new Uint8Array(await maps.arrayBuffer());
    // The two answers may differ by the maps read in between.
    return { count: Math.min(lines.length, bytes.length / (config.rows * config.bytesPerRow)), bytes, meta: lines };
  }

  /** The chunk holding map i, fetched again if it was cut short before map i had been read. */
  async function chunkFor(i) {
    const c = Math.floor(i / CHUNK);
    let wanted = chunks.get(c);
    chunks.delete(c);
    if (wanted && i - c * CHUNK >= (await wanted).count) wanted = null;
    wanted = wanted || fetchChunk(c);
    chunks.set(c, wanted);
    while (chunks.size > KEEP) chunks.delete(chunks.keys().next().value);
    wanted.catch(() => chunks.delete(c));
    return wanted;
  }

  return {
    async getMap(i) {
      const chunk = await chunkFor(i);
      // Fetch ahead (or behind) before it is wanted.
      const at = i % CHUNK;
      if (at >= CHUNK / 2 && i - at + CHUNK < config.total) chunkFor(i - at + CHUNK).catch(() => {});
      if (at < CHUNK / 4 && i - at > 0) chunkFor(i - at - 1).catch(() => {});
      const k = i - Math.floor(i / CHUNK) * CHUNK;
      return { districts: districtsOf(chunk.bytes, k), ...chunk.meta[k] };
    },
    async series(field) {
      return (await ask("/series", field === WEIGHT ? {} : { field })).json();
    },
    fields: () => fields,
    async status() {
      const status = await (await ask("/status")).json();
      fields = status.fields;
      return status;
    },
  };
}

// ---------------------------------------------------------------------------
// Shapes and colours
// ---------------------------------------------------------------------------

const WEIGHT = "\u0000weight";
const WEIGHT_LABEL = config.weights === "log" ? "log weight" : "weight";
const PALETTE = ["#4e79a7", "#f28e2b", "#59a14f", "#e15759", "#b07aa1", "#76b7b2", "#edc948", "#ff9da7", "#9c755f",
  "#1f9e9e", "#a0cbe8", "#ffbe7d", "#8cd17d", "#6050c0", "#f080f0", "#d03080", "#507050", "#30e0c0", "#908030",
  "#6090f0"];
const UNKNOWN = "#e4e4e4";

function colour(district) {
  if (district === 0) return UNKNOWN;
  if (config.districts <= PALETTE.length) return PALETTE[district - 1];
  const hue = ((district - 1) * 137.508) % 360;
  return `hsl(${hue.toFixed(1)}, 62%, ${district % 2 ? 48 : 68}%)`;
}

function addRing(path, ring) {
  path.moveTo(ring[0], ring[1]);
  for (let k = 2; k < ring.length; k += 2) path.lineTo(ring[k], ring[k + 1]);
}

const shapes = geometry.rings.map((rings) => {
  const path = new Path2D();
  let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
  for (const ring of rings) {
    addRing(path, ring);
    path.closePath();
    for (let k = 0; k < ring.length; k += 2) {
      x0 = Math.min(x0, ring[k]); x1 = Math.max(x1, ring[k]);
      y0 = Math.min(y0, ring[k + 1]); y1 = Math.max(y1, ring[k + 1]);
    }
  }
  return { path, x0, y0, x1, y1 };
});
const borders = new Path2D();
for (const s of shapes) borders.addPath(s.path);
const countyLines = new Path2D();
for (const line of geometry.lines) addRing(countyLines, line);

// ---------------------------------------------------------------------------
// State and drawing
// ---------------------------------------------------------------------------

const canvas = $("map");
const ctx = canvas.getContext("2d");
const state = {
  index: 0, map: null, borders: true, counties: true, info: false, digits: "",
  zoom: 1, panX: 0, panY: 0, speed: 2, timer: null, field: "", series: null,
  loading: false, note: "", wanted: null,         // wanted: an atlas map number not read yet
};
const SPEEDS = [0.5, 1, 2, 4, 8, 16, 30];
let source = null;
let request = 0;

/** The map-to-canvas transform: scale and offset, in device pixels. */
function view() {
  const margin = 10 * devicePixelRatio;
  const fit = Math.min((canvas.width - 2 * margin) / geometry.width, (canvas.height - 2 * margin) / geometry.height);
  const scale = fit * state.zoom;
  return {
    scale,
    x: (canvas.width - geometry.width * scale) / 2 + state.panX,
    y: (canvas.height - geometry.height * scale) / 2 + state.panY,
  };
}

function draw() {
  ctx.setTransform(1, 0, 0, 1, 0, 0);
  ctx.fillStyle = "#fff";
  ctx.fillRect(0, 0, canvas.width, canvas.height);
  if (!state.map) return;
  const v = view();
  ctx.setTransform(v.scale, 0, 0, v.scale, v.x, v.y);
  // One path per district, so no seams show between the precincts of a district.
  const byDistrict = new Map();
  state.map.districts.forEach((d, r) => {
    if (!byDistrict.has(d)) byDistrict.set(d, new Path2D());
    byDistrict.get(d).addPath(shapes[r].path);
  });
  for (const [d, path] of byDistrict) {
    ctx.fillStyle = colour(d);
    ctx.fill(path, "evenodd");
  }
  const px = devicePixelRatio / v.scale;
  ctx.lineJoin = "round";
  if (state.borders) {
    ctx.strokeStyle = "rgba(0, 0, 0, 0.22)";
    ctx.lineWidth = 0.6 * px;
    ctx.stroke(borders);
  }
  if (state.counties) {
    ctx.strokeStyle = "rgba(0, 0, 0, 0.8)";
    ctx.lineWidth = 1.3 * px;
    ctx.stroke(countyLines);
  }
}

const atlasNumber = (i) => config.first + i * config.stride;
const format = (v) => (typeof v === "number" && !Number.isInteger(v) ? +v.toPrecision(6) : v);

function cell(row, tag, text) {
  const e = document.createElement(tag);
  e.textContent = text;
  row.appendChild(e);
  return e;
}

function swatch(row, district) {
  const th = cell(row, "th", "");
  const box = document.createElement("span");
  box.className = "swatch";
  box.style.background = colour(district);
  th.append(box, String(district));
}

function drawInfo() {
  if (!state.info || !state.map) return;
  const data = state.map.data;
  const names = Object.keys(data).sort();
  const scalars = $("scalars");
  scalars.replaceChildren();
  for (const k of names.filter((k) => !Array.isArray(data[k]))) {
    const row = scalars.insertRow();
    cell(row, "th", k);
    cell(row, "td", format(data[k]));
  }
  const vectors = names.filter((k) => Array.isArray(data[k]));
  const counts = new Array(config.districts + 1).fill(0);
  for (const d of state.map.districts) counts[d]++;
  const table = $("districts");
  table.replaceChildren();
  const head = table.createTHead().insertRow();
  for (const k of ["district", "units", ...vectors]) cell(head, "th", k);
  const body = table.createTBody();
  for (let d = 1; d <= config.districts; d++) {
    const row = body.insertRow();
    swatch(row, d);
    cell(row, "td", counts[d]);
    for (const k of vectors) cell(row, "td", format(data[k][d - 1]));
  }
}

function drawHeader() {
  const n = atlasNumber(state.index);
  const whole = config.atlasMaps;                 // null while a served atlas is being read
  let position = whole === null ? `map ${n}` : `map ${n} of ${whole}`;
  if (config.total !== whole && !(whole === null && config.stride === 1 && config.first === 1)) {
    position += ` (shown ${state.index + 1} of ${config.total})`;
  }
  $("position").textContent = position;
  $("name").textContent = state.map ? state.map.name : "";
  $("weight").textContent = state.map ? `${WEIGHT_LABEL} ${format(state.map.weight)}` : "";
  $("entry").textContent = state.digits ? `go to ${state.digits}_` : "";
  const waiting = state.wanted === null ? "" : `waiting for map ${state.wanted}`;
  const playing = state.timer ? `playing, ${SPEEDS[state.speed]} maps/s` : "";
  $("status").textContent = [state.note, waiting, playing].filter((s) => s).join("; ");
}

function drawSpark() {
  const spark = $("spark");
  spark.hidden = !state.series;
  if (!state.series) return;
  spark.width = spark.clientWidth * devicePixelRatio;
  spark.height = spark.clientHeight * devicePixelRatio;
  const g = spark.getContext("2d");
  const values = state.series.map((v) => (v === null ? NaN : Number(v)));
  let lo = Infinity, hi = -Infinity;
  for (const v of values) if (Number.isFinite(v)) { lo = Math.min(lo, v); hi = Math.max(hi, v); }
  if (!(hi >= lo)) return;
  const x = (i) => (values.length < 2 ? 0 : (i / (values.length - 1)) * (spark.width - 1));
  const top = 16 * devicePixelRatio;                  // room for the label
  const y = (v) => spark.height - 3 - ((v - lo) / (hi - lo || 1)) * (spark.height - top - 3);
  g.strokeStyle = "#4e79a7";
  g.beginPath();
  let down = false;
  values.forEach((v, i) => {
    if (!Number.isFinite(v)) { down = false; return; }
    if (down) g.lineTo(x(i), y(v)); else g.moveTo(x(i), y(v));
    down = true;
  });
  g.stroke();
  g.fillStyle = "#b00";
  g.fillRect(x(state.index), 0, devicePixelRatio, spark.height);
  g.fillStyle = "#555";
  g.font = `${11 * devicePixelRatio}px system-ui, sans-serif`;
  const label = state.field === WEIGHT ? WEIGHT_LABEL : state.field;
  g.fillText(`${label}: ${format(lo)} to ${format(hi)}`, 4, 12 * devicePixelRatio);
}

/** Show map i (clamped). A newer request wins over an older one that answers late. */
async function show(i) {
  const index = Math.max(0, Math.min(config.total - 1, i));
  const mine = ++request;
  state.wanted = null;                            // going anywhere else drops a map being waited for
  state.index = index;
  state.loading = true;
  let map;
  try {
    map = await source.getMap(index);
  } catch (error) {
    if (mine !== request) return;
    state.loading = false;
    stop();
    state.note = `could not fetch map ${atlasNumber(index)}: is the server still running?`;
    drawHeader();
    return;
  }
  if (mine !== request) return;
  state.loading = false;
  if (state.note.startsWith("could not fetch")) state.note = "";
  state.map = map;
  $("scrub").value = index;
  history.replaceState(null, "", `#map=${atlasNumber(index)}`);
  drawHeader();
  drawInfo();
  if (canvas.width !== Math.round(canvas.clientWidth * devicePixelRatio)) resize();
  else { draw(); drawSpark(); }
}

/** The first shown map at or after atlas map number n. */
const indexOfNumber = (n) => Math.ceil((n - config.first) / config.stride);

/** Go to atlas map number n; one not read yet is shown once it has been. */
function goToNumber(n) {
  const index = indexOfNumber(n);
  const waiting = config.atlasMaps === null && index >= config.total;
  const shown = show(index);
  if (waiting) state.wanted = n;
  return shown;
}

// ---------------------------------------------------------------------------
// Following a server that is still reading
// ---------------------------------------------------------------------------

let seriesLength = 0;

async function loadSeries() {
  state.series = state.field ? await source.series(state.field) : null;
  seriesLength = state.series ? state.series.length : 0;
}

/** Take in what the server has read; true once it has finished. */
async function update() {
  const status = await source.status();
  const grew = status.read !== config.total;
  config.total = status.read;
  config.atlasMaps = status.done && status.atlasMaps !== null ? status.atlasMaps : null;
  state.note = status.error ? `reading stopped: ${status.error}`
    : status.done ? "" : `reading: ${status.read} maps so far`;
  $("scrub").max = Math.max(0, config.total - 1);
  $("scrub").value = state.index;
  // A long series is fetched again only when it has grown by a tenth, and at the end.
  if (state.field && (status.read > 1.1 * seriesLength || (status.done && status.read !== seriesLength))) {
    await loadSeries();
  }
  if (state.wanted !== null && (indexOfNumber(state.wanted) < config.total || status.done)) {
    const n = state.wanted;
    state.wanted = null;
    await show(indexOfNumber(n));
  }
  if (grew || status.done) { drawHeader(); drawSpark(); }
  return status.done;
}

function follow() {
  setTimeout(async () => {
    try {
      if (await update()) return;
    } catch (error) {
      state.note = "the server is not answering";
      drawHeader();
    }
    follow();
  }, 1000);
}

// ---------------------------------------------------------------------------
// Actions and keys
// ---------------------------------------------------------------------------

function stop() {
  clearInterval(state.timer);
  state.timer = null;
}

function play() {
  stop();
  state.timer = setInterval(() => {
    if (state.loading) return;                      // a slow connection: do not outrun it
    if (state.index >= config.total - 1) {
      if (config.atlasMaps !== null) { stop(); drawHeader(); }   // else wait for more to be read
      return;
    }
    show(state.index + 1);
  }, 1000 / SPEEDS[state.speed]);
}

function setSpeed(step) {
  state.speed = Math.max(0, Math.min(SPEEDS.length - 1, state.speed + step));
  if (state.timer) play();
  drawHeader();
}

function resetView() {
  state.zoom = 1;
  state.panX = state.panY = 0;
  draw();
}

function savePNG() {
  canvas.toBlob((blob) => {
    const a = document.createElement("a");
    a.href = URL.createObjectURL(blob);
    a.download = `map-${atlasNumber(state.index)}.png`;
    a.click();
    URL.revokeObjectURL(a.href);
  });
}

const percent = () => Math.max(1, Math.round(config.total / 100));
const KEYS = {
  ArrowRight: () => show(state.index + 1), l: () => show(state.index + 1), " ": () => show(state.index + 1),
  ArrowLeft: () => show(state.index - 1), h: () => show(state.index - 1),
  Home: () => show(0), g: () => show(0),
  End: () => show(config.total - 1), G: () => show(config.total - 1),
  PageDown: (e) => show(state.index + (e.shiftKey ? percent() : 10)),
  PageUp: (e) => show(state.index - (e.shiftKey ? percent() : 10)),
  p: () => { if (state.timer) stop(); else play(); drawHeader(); },
  "+": () => setSpeed(1), "=": () => setSpeed(1), "-": () => setSpeed(-1),
  b: () => { state.borders = !state.borders; draw(); },
  c: () => { state.counties = !state.counties; draw(); },
  i: () => { state.info = !state.info; $("info").hidden = !state.info; drawInfo(); resize(); },
  s: savePNG,
  "?": () => { $("help").hidden = !$("help").hidden; },
  Escape: () => { $("help").hidden = true; state.digits = ""; drawHeader(); },
};

function onKey(e) {
  if (e.ctrlKey || e.metaKey || e.altKey || e.target.tagName === "SELECT") return;
  // Digits collect a map number; a 0 with nothing collected resets the view.
  if (/^[0-9]$/.test(e.key) && !(e.key === "0" && !state.digits)) {
    state.digits += e.key;
    drawHeader();
  } else if (state.digits && (e.key === "Enter" || e.key === "Backspace")) {
    const n = Number(state.digits);
    state.digits = e.key === "Enter" ? "" : state.digits.slice(0, -1);
    if (e.key === "Enter") goToNumber(n); else drawHeader();
  } else if (e.key === "0") {
    resetView();
  } else if (KEYS[e.key]) {
    KEYS[e.key](e);
  } else {
    return;
  }
  e.preventDefault();
}

// ---------------------------------------------------------------------------
// Mouse
// ---------------------------------------------------------------------------

const eventPoint = (e) => {
  const box = canvas.getBoundingClientRect();
  return [(e.clientX - box.left) * devicePixelRatio, (e.clientY - box.top) * devicePixelRatio];
};

function onWheel(e) {
  e.preventDefault();
  $("tip").hidden = true;
  const [x, y] = eventPoint(e);
  const before = view();
  const wx = (x - before.x) / before.scale, wy = (y - before.y) / before.scale;
  state.zoom = Math.max(0.5, Math.min(60, state.zoom * Math.exp(-e.deltaY * 0.0015)));
  const after = view();
  state.panX += x - (after.x + wx * after.scale);
  state.panY += y - (after.y + wy * after.scale);
  draw();
}

let drag = null;

function rowAt(x, y) {
  const v = view();
  const wx = (x - v.x) / v.scale, wy = (y - v.y) / v.scale;
  ctx.setTransform(1, 0, 0, 1, 0, 0);
  return shapes.findIndex((s) =>
    wx >= s.x0 && wx <= s.x1 && wy >= s.y0 && wy <= s.y1 && ctx.isPointInPath(s.path, wx, wy, "evenodd"));
}

function hover(e) {
  const tip = $("tip");
  const [x, y] = eventPoint(e);
  const row = state.map && !drag ? rowAt(x, y) : -1;
  tip.hidden = row < 0;
  if (row < 0) return;
  const d = state.map.districts[row];
  tip.textContent = `${geometry.labels[row]}: ${d === 0 ? "not in this map" : "district " + d}`;
  tip.style.left = `${x / devicePixelRatio + 12}px`;
  tip.style.top = `${y / devicePixelRatio + 12}px`;
}

function resize() {
  canvas.width = Math.round(canvas.clientWidth * devicePixelRatio);
  canvas.height = Math.round(canvas.clientHeight * devicePixelRatio);
  draw();
  drawSpark();
}

// ---------------------------------------------------------------------------
// Start
// ---------------------------------------------------------------------------

const hashNumber = () => Number((location.hash.match(/map=(\d+)/) || [])[1] || config.first);

async function start() {
  resize();
  const live = config.mode === "live";
  let done = true;
  if (live) {
    source = await liveSource();
    const status = await source.status();
    config.total = status.read;
    config.atlasMaps = status.done ? status.atlasMaps : null;
    done = status.done;
  } else {
    if (typeof DecompressionStream === "undefined") throw new Error("this browser is too old for the viewer");
    source = await embeddedSource();
  }

  const select = $("field");
  for (const [value, label] of [["", "none"], [WEIGHT, WEIGHT_LABEL], ...source.fields().map((f) => [f, f])]) {
    select.add(new Option(label, value));
  }
  select.addEventListener("change", async () => {
    state.field = select.value;
    await loadSeries();
    select.blur();
    resize();
  });

  const scrub = $("scrub");
  scrub.max = config.total - 1;
  scrub.addEventListener("input", () => show(Number(scrub.value)));
  scrub.addEventListener("change", () => scrub.blur());
  $("spark").addEventListener("click", (e) => {
    show(Math.round((e.offsetX / e.target.clientWidth) * (config.total - 1)));
  });

  addEventListener("keydown", onKey);
  addEventListener("resize", resize);
  addEventListener("hashchange", () => goToNumber(hashNumber()));
  canvas.addEventListener("wheel", onWheel, { passive: false });
  canvas.addEventListener("pointerdown", (e) => {
    drag = eventPoint(e);
    canvas.setPointerCapture(e.pointerId);
    canvas.classList.add("dragging");
    $("tip").hidden = true;
  });
  canvas.addEventListener("pointermove", (e) => {
    if (!drag) { hover(e); return; }
    const p = eventPoint(e);
    state.panX += p[0] - drag[0];
    state.panY += p[1] - drag[1];
    drag = p;
    draw();
  });
  canvas.addEventListener("pointerup", () => { drag = null; canvas.classList.remove("dragging"); });
  canvas.addEventListener("pointerleave", () => { $("tip").hidden = true; });
  $("help").addEventListener("click", () => { $("help").hidden = true; });

  const wanted = hashNumber();                    // before show() rewrites the address
  await goToNumber(wanted);
  if (live) {
    if (!done || state.wanted !== null) follow();
    else await update();
  }
}

start().catch((error) => { $("position").textContent = `could not open the maps: ${error.message}`; });
