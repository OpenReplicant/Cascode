// Draws a map: boxes in groups, and the links between them (CascodeWeb.Map says what it is given). It needs G6 5.1.1, a global.
//
//   const map = cascodeMap(element, { groups, parts, links, layout }, { pick: (id) => ... });
//   map.show(data); map.select(id); map.pulse(["part", ...]); map.close();
//
// The colours are those of the page around it: the CSS variables that app.css names.
window.cascodeMap = (() => {
  const W = 208, H = 54, GAP = 10, PAD = 10, HEAD = 28, BETWEEN = [40, 96];
  const font = "system-ui, -apple-system, 'Segoe UI', Roboto, 'Helvetica Neue', Arial, sans-serif";
  // links may carry `label`, and `title` for more: with up to FEW labels all are shown, else those of the chosen or pointed-at part
  const FEW = 40;
  let ready = false;

  const line = (text, x, y, width, size, fill, weight = 400, lines = 1) => ({
    text, x, y, fill, fontSize: size, fontWeight: weight, fontFamily: font, textBaseline: "middle",
    wordWrap: true, wordWrapWidth: width, maxLines: lines, textOverflow: "...",
  });

  function register() {
    if (ready) return;
    ready = true;
    const { Rect, BaseEdge, register, ExtensionCategory } = window.G6;
    class Part extends Rect {
      render(a = this.parsedAttributes, box = this) {
        super.render(a, box);
        const [w, h] = a.size, left = -w / 2 + 14, count = a.count ? String(a.count) : "";
        const room = w - 26 - (count ? 10 + count.length * 7 : 0);
        const top = a.holds ? 20 - h / 2 : a.about ? -9 : 0;
        this.upsert("name", "text", line(a.title, left, top, room, 13, a.ink, 600, a.about || a.holds ? 1 : 2), box);
        this.upsert("about", "text", a.about && !a.holds ? line(a.about, left, 11, w - 26, 11.5, a.dim) : false, box);
        this.upsert("count", "text", count ? { ...line(count, w / 2 - 12, a.about || a.holds ? top : 0, 60, 11.5, a.dim), textAlign: "right" } : false, box);
        this.upsert("bar", "rect", { x: -w / 2, y: -h / 2 + 10, width: 3, height: h - 20, radius: 1.5, fill: a.tone }, box);
      }
    }
    class Group extends Rect {
      render(a = this.parsedAttributes, box = this) {
        super.render(a, box);
        const [w, h] = a.size;
        this.upsert("name", "text", line(a.title, -w / 2 + PAD + 2, -h / 2 + HEAD / 2 + 2, w - 2 * PAD, 12, a.dim, 600), box);
      }
    }
    register(ExtensionCategory.NODE, "cascode-part", Part);
    register(ExtensionCategory.NODE, "cascode-group", Group);
    // a link that was given its way
    register(ExtensionCategory.EDGE, "cascode-way", class extends BaseEdge {
      getKeyPath(a) { return way(a.way); }
      render(a = this.parsedAttributes, box = this) {
        super.render(a, box);
        this.upsert("said", "text", a.said ? { ...line(a.said, ...a.saidAt, 90, 11, a.dim), textAlign: "center" } : false, box);
      }
    });
  }

  // "M1 2 C3 4 5 6 7 8 H9" as a list of steps
  function way(text) {
    let y = 0;
    return [...text.matchAll(/([MCHL])([^MCHL]*)/g)].map(([, step, rest]) => {
      const n = rest.trim().split(/[\s,]+/).map(Number);
      if (step === "H") return ["L", n[0], y];
      y = n.at(-1);
      return [step, ...n];
    });
  }

  // what a variable is here and now, in light or in dark
  function colours(el) {
    const probe = document.createElement("span");
    el.append(probe);
    const read = (name) => { probe.style.color = `var(--color-${name})`; return getComputedStyle(probe).color; };
    const all = {
      ink: read("text-primary"), dim: read("text-secondary"), box: read("background-primary"), group: read("background-secondary"),
      line: read("border-primary"), info: read("background-info"), warn: read("background-warning"), on: read("active"),
    };
    probe.remove();
    return all;
  }

  // Whether another part stands on the straight way of a link.
  function inTheWay(at, link) {
    const [p, q] = [at[link.from], at[link.to]];
    return !!p && !!q && Object.entries(at).some(([id, o]) => {
      const k = (o.x - p.x) / (q.x - p.x);
      return id !== link.from && id !== link.to && k > 0 && k < 1 && Math.abs(p.y + k * (q.y - p.y) - o.y) < H / 2;
    });
  }

  // Groups side by side by their column, one under another in the same one; in a narrow place all of them one under another.
  function place(data, width) {
    const narrow = width < 620, at = {}, boxes = {};
    const across = narrow ? 2 : 1;
    const columns = narrow ? [data.groups] : Object.values(Object.groupBy(data.groups, (g) => g.column));
    // a label needs room between two columns
    const apart = data.links.some((l) => l.label) ? 92 : BETWEEN[0];
    // it takes the width there is, so that nothing is scaled and the words keep their size
    const n = columns.length, gw = narrow ? width : Math.min(W + 2 * PAD, (width - apart * (n - 1)) / n);
    const w = (gw - 2 * PAD - (across - 1) * GAP) / across;
    const between = Math.min(BETWEEN[1], (width - n * gw) / Math.max(n - 1, 1));
    const start = (width - n * gw - (n - 1) * between) / 2;
    let high = 0;
    columns.forEach((groups, c) => {
      let y = 0;
      const x = start + c * (gw + between);
      for (const g of groups) {
        const own = data.parts.filter((p) => p.group === g.id);
        const h = HEAD + Math.ceil(own.length / across) * (H + GAP) + PAD - (own.length ? GAP : 0) + 4;
        boxes[g.id] = { x: x + gw / 2, y: y + h / 2, size: [gw, h] };
        own.forEach((p, i) => {
          at[p.id] = { x: x + PAD + w / 2 + (i % across) * (w + GAP), y: y + HEAD + H / 2 + Math.floor(i / across) * (H + GAP), size: [w, H] };
        });
        y += h + (narrow ? 26 : 20);
      }
      high = Math.max(high, y - (narrow ? 26 : 20));
    });
    // a link that goes round below a part needs room there
    if (!narrow && data.links.some((l) => inTheWay(at, l))) high += 28;
    return { at, boxes, narrow, height: high };
  }

  const SMALL = { web: [162, 46], rings: [162, 46] };
  const LAYOUTS = {
    layers: { type: "antv-dagre", rankdir: "LR", nodesep: 14, ranksep: 80, nodeSize: [W, H] },
    web: { type: "d3-force", link: { distance: 120 }, manyBody: { strength: -560 }, collide: { radius: 82 }, x: { strength: 0.07 }, y: { strength: 0.2 } },
    rings: { type: "concentric", preventOverlap: true, nodeSize: 170, minNodeSpacing: 4 },
  };

  return function (el, first, { pick = () => {} } = {}) {
    register();
    let data = first, selected = null, over = null, note = null, graph = null, lit = new Set(), timer = null, wide = 0, drawing = Promise.resolve(), closed = false;
    // the width inside its padding
    const room = () => { const s = getComputedStyle(el); return el.clientWidth - parseFloat(s.paddingLeft) - parseFloat(s.paddingRight); };
    const placed = () => data.layout === "placed";
    const lanes = () => !placed() && !LAYOUTS[data.layout];

    const labelled = () => data.links.some((l) => l.label);
    const few = () => data.links.filter((l) => l.label).length <= FEW;

    // the longer words of a link, by the pointer
    function tell(e) {
      const id = e.target.id, link = data.links.find((l) => `${l.from}|${l.to}` === id);
      untell();
      if (!link?.title) return;
      const c = colours(el);
      note = document.body.appendChild(document.createElement("div"));
      note.textContent = link.title;
      Object.assign(note.style, {
        position: "fixed", zIndex: 1000, maxWidth: "300px", padding: "6px 10px", borderRadius: "8px", border: `1px solid ${c.line}`,
        background: c.box, color: c.ink, font: `13px/1.4 ${font}`, whiteSpace: "pre-wrap", overflowWrap: "anywhere", pointerEvents: "none",
      });
      note.style.left = `${Math.max(8, Math.min(e.client.x + 12, innerWidth - note.offsetWidth - 8))}px`;
      note.style.top = `${Math.max(8, Math.min(e.client.y + 12, innerHeight - note.offsetHeight - 8))}px`;
    }
    const untell = () => { note?.remove(); note = null; };
    const point = (id) => { if (!few()) { over = id; mark(); } };

    function elements(c, spot) {
      const column = Object.fromEntries((data.groups ?? []).map((g) => [g.id, g.column]));
      const group = Object.fromEntries(data.parts.map((p) => [p.id, p.group]));
      const known = (id) => id in group || (lanes() && id in column);
      const nodes = data.parts.map((p) => ({
        id: p.id, type: "cascode-part",
        style: {
          size: SMALL[data.layout] ?? [W, H], ...(placed() ? given(p) : spot ? spot.at[p.id] : {}), zIndex: p.holds ? 1 : 3, radius: 8, cursor: "pointer", stroke: c.line, lineWidth: 1,
          tone: p.strong ? c.on : c.line, ink: c.ink, dim: c.dim, ...changing(p, c),
        },
      }));
      if (placed()) (data.notes ?? []).forEach((n, i) => nodes.push({
        id: `note:${i}`, type: "cascode-group", style: { x: n.x + 150, y: n.y, size: [300, HEAD], fillOpacity: 0, lineWidth: 0, title: n.text, dim: c.dim } }));
      if (spot) for (const g of data.groups ?? [])
        nodes.unshift({ id: g.id, type: "cascode-group", style: { ...spot.boxes[g.id], zIndex: 0, radius: 10, fill: c.group, lineWidth: 0, title: g.title, dim: c.dim } });

      const shown = few() ? 1 : 0;
      const edges = (spot?.narrow ? between(group) : data.links).filter((l) => known(l.from) && known(l.to)).map((l) => {
        const from = { zIndex: 2, stroke: c.dim, strokeOpacity: 0.55, lineWidth: 1.3, endArrow: true, endArrowSize: 6, lineDash: l.loose ? [5, 4] : 0 };
        if (l.label) Object.assign(from, {
          labelText: l.label, labelFontSize: 11, labelFontFamily: font, labelFill: c.ink, labelAutoRotate: true, labelOpacity: shown,
          labelBackground: true, labelBackgroundFill: c.box, labelBackgroundRadius: 4, labelBackgroundOpacity: shown, labelPadding: [1, 4],
        });
        const id = `${l.from}|${l.to}`;
        if (placed()) return { id, source: l.from, target: l.to, type: "cascode-way", style: { ...from, way: l.path, said: l.text, saidAt: l.text_at, dim: c.dim } };
        const [a, b] = [l.from, l.to].map((id) => column[group[id] ?? id]);
        const same = a === b, near = same && spot && Math.abs(spot.at[l.from]?.y - spot.at[l.to]?.y) < H + GAP + 1;
        const down = spot && (spot.narrow || near);
        const style = down
          ? { sourcePort: "s", targetPort: "n" }
          : same ? { sourcePort: "e", targetPort: "e", curveOffset: 36 } : a > b ? { sourcePort: "w", targetPort: "e" } : { sourcePort: "e", targetPort: "w" };
        // a link each way between two parts: both bend, so that neither line nor label covers the other
        const back = data.links.some((o) => o.from === l.to && o.to === l.from);
        // between two columns they leave and arrive one above the other instead
        if (spot && !down && !same && back) for (const port of ["sourcePort", "targetPort"]) style[port] += a > b ? "2" : "1";
        // a part that stands in the way: the link goes round below it, or it would seem to come from there
        const round = spot && !down && !same && inTheWay(spot.at, l);
        if (round) Object.assign(style, { sourcePort: "s", targetPort: "s", curveOffset: a > b ? 56 : -56 });
        const both = !spot && l.label && data.layout !== "layers" && back;
        const type = !spot ? (data.layout === "layers" ? "cubic-horizontal" : both ? "quadratic" : "line") : near ? "line" : spot.narrow ? "cubic-vertical" : same || round ? "quadratic" : "cubic-horizontal";
        return {
          id, source: l.from, target: l.to, type, style: { ...(spot ? style : {}), ...(both ? { curveOffset: 30 } : {}), ...from },
        };
      });
      return { nodes, edges };
    }

    // where a part was put, by its middle
    function given(p) {
      const [x, y, w, h] = p.at;
      return { x: x + w / 2, y: y + h / 2, size: [w, h] };
    }

    // what of a part may be another a moment later
    const changing = (p, c) => ({
      title: p.title, about: p.about, count: p.count, holds: p.holds, opacity: p.off ? 0.5 : 1, lineDash: p.off || p.loose ? [4, 3] : 0,
      fill: p.mark === "on" ? c.info : p.mark === "warn" ? c.warn : p.holds ? c.group : c.box,
    });

    // one under another, a link to a part would run behind others: what is left is which group leads to the next one
    function between(group) {
      const order = data.groups.map((g) => g.id);
      const pairs = data.links.map((l) => [group[l.from] ?? l.from, group[l.to] ?? l.to]);
      return order.slice(1).map((to, i) => ({ from: order[i], to })).filter((l) => pairs.some(([a, b]) => a === l.from && b === l.to));
    }

    function states() {
      const all = {};
      // a link lights when something at both of its ends does
      const has = (id) => lit.has(id) || data.parts.some((p) => p.group === id && lit.has(p.id));
      for (const p of data.parts) all[p.id] = [...(p.id === selected ? ["selected"] : []), ...(lit.has(p.id) ? ["live"] : [])];
      const near = Object.fromEntries(data.links.map((l) => [`${l.from}|${l.to}`, l.of ?? [l.from, l.to]]));
      const on = new Set(data.links.filter((l) => l.lit).map((l) => `${l.from}|${l.to}`));
      for (const e of graph.getEdgeData()) all[e.id] = on.has(e.id) || (has(e.source) && has(e.target)) || (selected && near[e.id]?.includes(selected)) ? ["live"] : [];
      const aim = over ?? selected;
      if (!few()) for (const e of graph.getEdgeData()) if (e.id === aim || near[e.id]?.includes(aim)) all[e.id].push("named");
      return all;
    }

    // a drawing wider than its place says so above itself, and can be scrolled from the keyboard too
    function wider(yes, c) {
      if (yes) el.tabIndex = 0; else el.removeAttribute("tabindex");
      if (!yes) return 0;
      const more = document.createElement("p");
      more.className = "more";
      more.textContent = "There is more to the right: scroll sideways.";
      Object.assign(more.style, { position: "sticky", top: "0", left: "0", zIndex: "1", width: `${wide}px`, height: "24px", margin: "0", font: `600 13px/24px ${font}`, textAlign: "right", color: c.ink, background: c.warn });
      el.append(more);
      return 24;
    }

    // one drawing at a time, and only the last that was asked for
    const later = (work) => (drawing = drawing.then(() => (closed ? null : work())).catch((e) => console.error("map:", e)));

    async function draw() {
      const c = colours(el);
      wide = room();
      if (!wide) return;
      const spot = lanes() ? place(data, wide) : null;
      // one that was placed keeps its size: where there is less room, it is scrolled
      const width = placed() ? Math.max(wide, data.width) : wide;
      const height = placed() ? data.height : spot ? Math.ceil(spot.height) + 2 : Math.max(420, Math.min(720, wide * 0.6));
      const still = spot || placed();
      graph?.destroy();
      untell();
      over = null;
      // with labels on the links the parts stand further apart, and a few make one ring, not a column of rings of one
      const spread = !labelled() ? {} : data.layout === "web" ? { link: { distance: 210 }, manyBody: { strength: -900 }, collide: { radius: 100 } }
        : data.layout === "rings" ? { minNodeSpacing: 24, ...(data.parts.length <= 16 ? { maxLevelDiff: Infinity } : {}) } : {};
      // the drawing has a place of its own, under the note
      el.replaceChildren();
      const above = wider(width > wide, c);
      const stage = el.appendChild(document.createElement("div"));
      Object.assign(stage.style, { position: "relative", width: `${width}px`, height: `${height}px` });
      el.style.height = `${height + (width > wide ? 16 + above : 0)}px`;
      el.style.overflowX = width > wide ? "auto" : "hidden";
      const ports = [["n", [0.5, 0]], ["s", [0.5, 1]], ["e", [1, 0.5]], ["w", [0, 0.5]],
        ["e1", [1, 0.25]], ["w1", [0, 0.25]], ["e2", [1, 0.75]], ["w2", [0, 0.75]]].map(([key, placement]) => ({ key, placement, r: 0 }));
      graph = new G6.Graph({
        container: stage, width, height, animation: false, data: elements(c, spot), ...(still ? {} : { layout: { ...LAYOUTS[data.layout], ...spread } }),
        node: { style: { ports }, state: { selected: { stroke: c.on, lineWidth: 2 }, live: { stroke: c.on, lineWidth: 2, fill: c.info } } },
        edge: { state: { live: { stroke: c.on, strokeOpacity: 1, lineWidth: 2.4 }, named: { labelOpacity: 1, labelBackgroundOpacity: 1 } } },
        // the wheel goes on scrolling the page, except with Ctrl
        behaviors: still ? [] : ["drag-canvas", { type: "zoom-canvas", trigger: ["Control"] }],
      });
      graph.on("node:click", (e) => { untell(); if (data.parts.some((p) => p.id === e.target.id)) pick(e.target.id); });
      graph.on("canvas:click", () => { untell(); pick(null); });
      graph.on("node:pointerenter", (e) => point(e.target.id));
      graph.on("node:pointerleave", () => point(null));
      for (const event of ["edge:pointerenter", "edge:click"]) graph.on(event, (e) => { point(e.target.id); tell(e); });
      graph.on("edge:pointerleave", () => { untell(); point(null); });
      await graph.render();
      // the canvases have nothing to work with a keyboard: Tab passes them by
      for (const canvas of el.querySelectorAll("canvas")) canvas.tabIndex = -1;
      if (!still) { await graph.fitView(); if (graph.getZoom() > 1) { await graph.zoomTo(1); await graph.fitCenter(); } }
      await graph.setElementState(states());
    }

    const mark = () => later(() => graph?.setElementState(states()));
    const resized = new ResizeObserver(() => { if (Math.abs(room() - wide) > 1) later(draw); });
    const scheme = matchMedia("(prefers-color-scheme: dark)");
    const redraw = () => later(draw);
    scheme.addEventListener("change", redraw);
    later(draw).then(() => closed || resized.observe(el));

    return {
      show(next) {
        const shape = (d) => JSON.stringify([d.layout, d.groups, d.links.map((l) => ({ ...l, lit: 0 })), d.notes, d.parts.map((p) => [p.id, p.group, p.at])]);
        const same = shape(next) === shape(data);
        data = next;
        if (!same || !graph) return later(draw);
        later(async () => {
          const c = colours(el);
          graph.updateNodeData(data.parts.map((p) => ({ id: p.id, style: changing(p, c) })));
          await graph.draw();
          await graph.setElementState(states());
        });
      },
      select(id) { selected = id; mark(); },
      // what is at work, for a moment
      pulse(ids) {
        ids.forEach((id) => lit.add(id));
        mark();
        clearTimeout(timer);
        timer = setTimeout(() => { lit = new Set(); mark(); }, 1600);
      },
      close() { closed = true; untell(); clearTimeout(timer); resized.disconnect(); scheme.removeEventListener("change", redraw); graph?.destroy(); },
    };
  };
})();
