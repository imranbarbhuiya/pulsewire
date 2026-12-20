// The privacy section's thread scene. Each kind of data is a ribbon of fine lines circulating
// inside the phone. A ribbon only grows a strand through the gate when its data is approved
// for the chosen destination. The journal ribbon has no way out.

const TAU = Math.PI * 2;
const LOOP_POINTS = 220;
const INNER_POINTS = 26;
const OUTER_POINTS = 84;
const STRAND_POINTS = INNER_POINTS + OUTER_POINTS;
const BLEED = 72;

const lerp = (a, b, t) => a + (b - a) * t;
const clamp01 = value => Math.min(1, Math.max(0, value));
const fraction = value => value - Math.floor(value);

// fx and fy are the horizontal and vertical frequencies of each ribbon's closed curve.
// The slow phase drift keeps every curve morphing without ever repeating in step.
export const strands = [
  { id: 'sleep', label: 'Sleep', rgb: '150, 132, 255', fx: 2, fy: 1, phase: .4, drift: .017, reach: 1, twist: 3 },
  { id: 'recovery', label: 'Recovery', rgb: '92, 214, 246', fx: 3, fy: 2, phase: 1.9, drift: -.013, reach: .93, twist: 4 },
  { id: 'strain', label: 'Strain', rgb: '84, 136, 255', fx: 3, fy: 1, phase: 3.1, drift: .011, reach: .86, twist: 2 },
  { id: 'stress', label: 'Stress', rgb: '201, 170, 255', fx: 5, fy: 2, phase: 4.4, drift: -.009, reach: .97, twist: 5 },
  { id: 'energy', label: 'Energy', rgb: '158, 240, 224', fx: 4, fy: 3, phase: 5.3, drift: .008, reach: .9, twist: 3 },
  { id: 'journal', label: 'Journal', rgb: '255, 187, 112', phase: 0, twist: 3 }
];

// reach is how far from its centre each mark extends toward the phone, as a share of its size.
const glyphs = {
  watch: { reach: .36, lines: [
    'M9 5h6a4 4 0 0 1 4 4v6a4 4 0 0 1-4 4H9a4 4 0 0 1-4-4V9a4 4 0 0 1 4-4Z',
    'M8.3 5.1 9.1 2h5.8l.8 3.1M8.3 18.9l.8 3.1h5.8l.8-3.1',
    'M12 8.6V12l2.3 1.5'
  ] },
  chat: { reach: .58, lines: [
    'M5.042 15.165a2.528 2.528 0 0 1-2.52 2.523A2.528 2.528 0 0 1 0 15.165a2.527 2.52 0 0 1 2.522-2.52h2.52v2.52zM6.313 15.165a2.527 2.527 0 0 1 2.521-2.52 2.527 2.527 0 0 1 2.521 2.52v6.313A2.528 2.528 0 0 1 8.834 24a2.528 2.528 0 0 1-2.521-2.522v-6.313zM8.834 5.042a2.528 2.528 0 0 1-2.521-2.52A2.528 2.528 0 0 1 8.834 0a2.528 2.528 0 0 1 2.521 2.522v2.52H8.834zM8.834 6.313a2.528 2.528 0 0 1 2.521 2.521 2.528 2.528 0 0 1-2.521 2.521H2.522A2.528 2.528 0 0 1 0 8.834a2.528 2.528 0 0 1 2.522-2.521h6.312zM18.956 8.834a2.528 2.528 0 0 1 2.522-2.521A2.528 2.528 0 0 1 24 8.834a2.528 2.528 0 0 1-2.522 2.521h-2.522V8.834zM17.688 8.834a2.528 2.528 0 0 1-2.523 2.521 2.527 2.527 0 0 1-2.52-2.521V2.522A2.527 2.527 0 0 1 15.165 0a2.528 2.528 0 0 1 2.523 2.522v6.312zM15.165 18.956a2.528 2.528 0 0 1 2.523 2.522A2.528 2.528 0 0 1 15.165 24a2.527 2.527 0 0 1-2.52-2.522v-2.522h2.52zM15.165 17.688a2.527 2.527 0 0 1-2.52-2.523 2.526 2.526 0 0 1 2.52-2.52h6.313A2.527 2.527 0 0 1 24 15.165a2.528 2.528 0 0 1-2.522 2.523h-6.313z'
  ] },
  link: { reach: .5, lines: [
    'M9.5 5a2.5 2.5 0 1 0 5 0a2.5 2.5 0 1 0-5 0M2.3 18a2.5 2.5 0 1 0 5 0a2.5 2.5 0 1 0-5 0M16.7 18a2.5 2.5 0 1 0 5 0a2.5 2.5 0 1 0-5 0',
    'M10.8 7.2 6.1 15.8M13.2 7.2l4.7 8.6M7.3 18h9.4'
  ] },
  spark: { reach: .46, lines: [
    'M11 3.5c.8 5 3.5 7.7 8.5 8.5-5 .8-7.7 3.5-8.5 8.5-.8-5-3.5-7.7-8.5-8.5 5-.8 7.7-3.5 8.5-8.5Z',
    'M19.5 2v5M17 4.5h5'
  ] }
};

function spring(value, stiffness, damping = 2 * Math.sqrt(stiffness)) {
  return { value, target: value, velocity: 0, stiffness, damping };
}

function advance(item, dt) {
  item.velocity += (item.stiffness * (item.target - item.value) - item.damping * item.velocity) * dt;
  item.value += item.velocity * dt;
}

function settle(item) {
  item.value = item.target;
  item.velocity = 0;
}

function cubic(a, b, c, d, t) {
  const u = 1 - t;
  return u * u * u * a + 3 * u * u * t * b + 3 * u * t * t * c + t * t * t * d;
}

export function createPrivacyScene({ view, canvas, phoneLabel, destinationLabel, tags, reducedMotion }) {
  const context = canvas.getContext('2d');
  const paths = Object.fromEntries(Object.entries(glyphs).map(([key, { lines }]) => [key, lines.map(d => new Path2D(d))]));
  const loopX = new Float32Array(LOOP_POINTS + 1);
  const loopY = new Float32Array(LOOP_POINTS + 1);
  const strandX = new Float32Array(STRAND_POINTS + 1);
  const strandY = new Float32Array(STRAND_POINTS + 1);
  const normalX = new Float32Array(LOOP_POINTS + 1);
  const normalY = new Float32Array(LOOP_POINTS + 1);
  const spread = new Float32Array(LOOP_POINTS + 1);
  const threads = strands.map((strand, index) => ({
    ...strand, index, growth: spring(0, 15), fan: 0, slot: 0, startAt: 0, wanted: false, anchorX: 0, anchorY: 0, tagX: 0, tagY: 0
  }));
  const share = spring(0, 20);
  const glyph = spring(0, 13);
  const intro = spring(0, 3.2);
  const tug = spring(0, 58, 5.5);
  const hover = spring(0, 36);
  const pointer = { x: 0, y: 0, targetX: 0, targetY: 0 };
  const geometry = {};
  let width = 0;
  let height = 0;
  let time = 4.2;
  let last = 0;
  let request = 0;
  let visible = false;
  let crossing = new Set();
  let destination = 'phone';
  let glyphKey;
  let glyphAt = 0;
  let sealed = false;
  let arrival = 0;
  let sealGlow = 0;

  function layout() {
    const wide = width / height > 1.05;
    const amount = clamp01(share.value);
    const home = wide ? { x: width * .5, y: height * .45, h: Math.min(height * .82, 420) } : { x: width * .5, y: height * .53, h: Math.min(height * .66, 360) };
    const away = wide ? { x: width * .15, y: height * .45, h: Math.min(height * .68, 340) } : { x: width * .5, y: height * .3, h: height * .36 };
    const g = geometry;
    g.wide = wide;
    g.ph = lerp(home.h, away.h, amount);
    g.pw = g.ph * .5;
    g.px = lerp(home.x, away.x, amount);
    g.py = lerp(home.y, away.y, amount);
    g.dx = wide ? 1 : 0;
    g.dy = wide ? 0 : 1;
    g.nx = -g.dy;
    g.ny = g.dx;
    g.gateX = g.px + g.dx * g.pw / 2;
    g.gateY = g.py + g.dy * g.ph / 2;
    g.size = wide ? Math.min(height * .27, 116) : Math.min(width * .2, 72);
    g.destinationX = wide ? width * .85 : width * .5;
    g.destinationY = wide ? height * .45 : height * .78;
    const inset = g.size * ((wide ? glyphs[glyphKey]?.reach : .5) ?? .5) + 6;
    g.dockX = g.destinationX - g.dx * inset;
    g.dockY = g.destinationY - g.dy * inset;
    g.rx = g.pw * .36;
    g.ry = g.ph * .39;
    g.cy = g.py + g.ph * .012;
    g.spacing = wide ? 34 : 20;
  }

  // Lines part around the pointer like strings. Returns through pushedX and pushedY.
  let pushedX = 0;
  let pushedY = 0;
  function push(x, y) {
    pushedX = x;
    pushedY = y;
    if (hover.value < .01) return;
    const dx = x - pointer.x;
    const dy = y - pointer.y;
    const distance = dx * dx + dy * dy;
    if (distance > 9216) return;
    const length = Math.sqrt(distance) || 1;
    const force = (1 - length / 96) ** 2 * 30 * hover.value;
    pushedX = x + dx / length * force;
    pushedY = y + dy / length * force;
  }

  function normals(x, y, count, closed) {
    let previousX = 0;
    let previousY = 1;
    for (let i = 0; i <= count; i++) {
      const before = closed ? (i - 1 + count) % count : Math.max(0, i - 1);
      const after = closed ? (i + 1) % count : Math.min(count, i + 1);
      const tx = x[after] - x[before];
      const ty = y[after] - y[before];
      const length = Math.hypot(tx, ty);
      if (length > .001) {
        previousX = -ty / length;
        previousY = tx / length;
      }
      normalX[i] = previousX;
      normalY[i] = previousY;
    }
  }

  function ribbon(x, y, to, half, rgb, centre, edge) {
    context.strokeStyle = 'rgb(' + rgb + ')';
    for (let line = -half; line <= half; line++) {
      context.beginPath();
      for (let i = 0; i <= to; i++) {
        const offset = spread[i] * line / half;
        push(x[i] + normalX[i] * offset, y[i] + normalY[i] * offset);
        if (i) context.lineTo(pushedX, pushedY);
        else context.moveTo(pushedX, pushedY);
      }
      context.globalAlpha = line ? edge : centre;
      context.lineWidth = line ? .9 : 1.25;
      context.stroke();
    }
  }

  function glow(x, y, to, rgb, alpha) {
    context.strokeStyle = 'rgb(' + rgb + ')';
    context.beginPath();
    for (let i = 0; i <= to; i++) {
      push(x[i], y[i]);
      if (i) context.lineTo(pushedX, pushedY);
      else context.moveTo(pushedX, pushedY);
    }
    context.globalAlpha = alpha * .5;
    context.lineWidth = 11;
    context.stroke();
    context.globalAlpha = alpha;
    context.lineWidth = 4.5;
    context.stroke();
  }

  // A pulse is a short bright stretch of the centre line with a lit head.
  function pulse(x, y, head, tail, wrap, rgb, alpha) {
    context.strokeStyle = 'rgb(236, 243, 255)';
    context.lineWidth = 1.9;
    for (let step = 0; step < tail; step++) {
      let from = head - step - 1;
      let to = head - step;
      if (wrap) {
        from = (from + wrap) % wrap;
        to = (to + wrap) % wrap;
        if (from > to) continue;
      } else if (from < 0) break;
      context.globalAlpha = alpha * (1 - step / tail) ** 1.6;
      context.beginPath();
      push(x[from], y[from]);
      context.moveTo(pushedX, pushedY);
      push(x[to], y[to]);
      context.lineTo(pushedX, pushedY);
      context.stroke();
    }
    push(x[head], y[head]);
    context.fillStyle = 'rgb(' + rgb + ')';
    context.globalAlpha = alpha * .22;
    context.beginPath();
    context.arc(pushedX, pushedY, 8, 0, TAU);
    context.fill();
    context.fillStyle = 'rgb(246, 249, 255)';
    context.globalAlpha = alpha;
    context.beginPath();
    context.arc(pushedX, pushedY, 2.1, 0, TAU);
    context.fill();
  }

  function traceLoop(thread) {
    const g = geometry;
    if (thread.id === 'journal') {
      const pull = Math.max(-.2, Math.min(.92, tug.value));
      const centreX = g.px + g.dx * pull * g.pw * .5;
      const centreY = g.cy + g.ph * .05 + g.dy * pull * g.ph * .5;
      for (let i = 0; i <= LOOP_POINTS; i++) {
        const u = i / LOOP_POINTS;
        const angle = TAU * u + time * .2;
        const radius = g.pw * (.25 + .05 * Math.cos(3 * TAU * u - time * .55));
        loopX[i] = centreX + Math.cos(angle) * radius;
        loopY[i] = centreY + Math.sin(angle) * radius;
      }
    } else {
      const phase = thread.phase + time * thread.drift * TAU;
      const breath = thread.reach * (1 + .025 * Math.sin(time * .5 + thread.phase));
      for (let i = 0; i <= LOOP_POINTS; i++) {
        const u = i / LOOP_POINTS;
        loopX[i] = g.px + Math.sin(TAU * thread.fx * u + phase) * g.rx * breath;
        loopY[i] = g.cy + Math.sin(TAU * thread.fy * u + thread.phase * .5) * g.ry * breath;
      }
    }
    normals(loopX, loopY, LOOP_POINTS, true);
    const widest = thread.id === 'journal' ? g.pw * .05 : g.pw * .058;
    for (let i = 0; i <= LOOP_POINTS; i++) {
      spread[i] = widest * Math.sin(TAU * thread.twist * i / LOOP_POINTS + time * .35 + thread.phase);
    }
    thread.anchorX = loopX[0];
    thread.anchorY = loopY[0];
  }

  function traceStrand(thread) {
    const g = geometry;
    const span = Math.hypot(g.dockX - g.gateX, g.dockY - g.gateY);
    const reach = (g.wide ? g.pw : g.ph) * .2;
    const endX = g.dockX + g.nx * thread.fan * .16;
    const endY = g.dockY + g.ny * thread.fan * .16;
    for (let i = 0; i <= INNER_POINTS; i++) {
      const t = i / INNER_POINTS;
      strandX[i] = cubic(thread.anchorX, lerp(thread.anchorX, g.gateX, .4), g.gateX - g.dx * reach, g.gateX, t);
      strandY[i] = cubic(thread.anchorY, lerp(thread.anchorY, g.gateY, .4), g.gateY - g.dy * reach, g.gateY, t);
    }
    for (let i = 1; i <= OUTER_POINTS; i++) {
      const t = i / OUTER_POINTS;
      const wave = Math.sin(TAU * (1.2 * t - time * .14) + thread.phase) * Math.sin(Math.PI * t) * (g.wide ? 7 : 4);
      const bend = thread.fan + wave;
      strandX[INNER_POINTS + i] = cubic(g.gateX, g.gateX + g.dx * span * .36, endX - g.dx * span * .36, endX, t) + g.nx * bend * 3 * t * (1 - t);
      strandY[INNER_POINTS + i] = cubic(g.gateY, g.gateY + g.dy * span * .36, endY - g.dy * span * .36, endY, t) + g.ny * bend * 3 * t * (1 - t);
    }
    normals(strandX, strandY, STRAND_POINTS, false);
    for (let i = 0; i <= STRAND_POINTS; i++) {
      const pinch = Math.min(1, i / 8, Math.abs(i - INNER_POINTS) / 12, (STRAND_POINTS - i) / 12);
      spread[i] = 7.5 * pinch * Math.sin(TAU * 1.6 * i / STRAND_POINTS - time * .8 + thread.phase);
    }
    const tagAt = INNER_POINTS + Math.round(OUTER_POINTS * (.5 + (thread.slot % 2 ? .1 : -.1)));
    thread.tagX = strandX[tagAt];
    thread.tagY = strandY[tagAt];
  }

  // Glows end inside the canvas so its edge never shows.
  function fade(x, y, radius) {
    return Math.min(radius, x + BLEED, y + BLEED, width + BLEED - x, height + BLEED - y);
  }

  function roundedRect(x, y, w, h, radius) {
    context.beginPath();
    context.moveTo(x + radius, y);
    context.arcTo(x + w, y, x + w, y + h, radius);
    context.arcTo(x + w, y + h, x, y + h, radius);
    context.arcTo(x, y + h, x, y, radius);
    context.arcTo(x, y, x + w, y, radius);
    context.closePath();
  }

  function phoneBody() {
    const g = geometry;
    const left = g.px - g.pw / 2;
    const top = g.py - g.ph / 2;
    const appear = clamp01(intro.value * 1.6);
    const reach = fade(g.px, g.py, g.ph * .95);
    const halo = context.createRadialGradient(g.px, g.py, 0, g.px, g.py, reach);
    halo.addColorStop(0, 'rgba(78, 118, 240, ' + (.2 + sealGlow * .16) * appear + ')');
    halo.addColorStop(1, 'rgba(78, 118, 240, 0)');
    context.globalAlpha = 1;
    context.fillStyle = halo;
    context.fillRect(g.px - reach, g.py - reach, reach * 2, reach * 2);

    roundedRect(left, top, g.pw, g.ph, g.pw * .2);
    const glass = context.createLinearGradient(0, top, 0, top + g.ph);
    glass.addColorStop(0, 'rgba(30, 54, 118, .5)');
    glass.addColorStop(1, 'rgba(9, 20, 50, .42)');
    context.globalAlpha = appear;
    context.fillStyle = glass;
    context.fill();
    context.strokeStyle = 'rgb(160, 188, 255)';
    context.globalAlpha = (.05 + sealGlow * .1) * appear;
    context.lineWidth = 12;
    context.stroke();
    context.globalAlpha = (.1 + sealGlow * .2) * appear;
    context.lineWidth = 5;
    context.stroke();
    context.strokeStyle = 'rgb(190, 209, 255)';
    context.globalAlpha = (.72 + sealGlow * .28) * appear;
    context.lineWidth = 1.4;
    context.stroke();

    const island = g.pw * .3;
    roundedRect(g.px - island / 2, top + g.pw * .075, island, g.pw * .085, g.pw * .0425);
    context.globalAlpha = .2 * appear;
    context.fillStyle = 'rgb(190, 209, 255)';
    context.fill();

    // The outline opens only where an approved strand passes.
    const open = clamp01(share.value);
    if (open > .02) {
      context.globalCompositeOperation = 'destination-out';
      context.globalAlpha = 1;
      context.beginPath();
      context.arc(g.gateX, g.gateY, 10 * open, 0, TAU);
      context.fill();
      context.globalCompositeOperation = 'source-over';
    }
  }

  function gate() {
    const g = geometry;
    const open = clamp01(share.value);
    const refused = clamp01(Math.abs(tug.value) * 2.4);
    if (open > .02) {
      context.globalAlpha = open;
      context.strokeStyle = 'rgb(222, 232, 255)';
      context.lineWidth = 1.4;
      context.beginPath();
      context.arc(g.gateX, g.gateY, 7.5 * open, 0, TAU);
      context.stroke();
    }
    if (refused > .02) {
      context.globalAlpha = refused * .9;
      context.strokeStyle = 'rgb(255, 187, 112)';
      context.lineWidth = 1.6;
      context.beginPath();
      context.arc(g.gateX, g.gateY, 7.5 + refused * 9, 0, TAU);
      context.stroke();
    }
  }

  function destinationGlyph() {
    const g = geometry;
    const shown = clamp01(glyph.value);
    if (shown < .01 || !glyphKey) return;
    const radius = fade(g.destinationX, g.destinationY, g.size * 1.5);
    const halo = context.createRadialGradient(g.destinationX, g.destinationY, 0, g.destinationX, g.destinationY, radius);
    halo.addColorStop(0, 'rgba(96, 136, 255, ' + (.17 + arrival * .2) * shown + ')');
    halo.addColorStop(1, 'rgba(96, 136, 255, 0)');
    context.globalAlpha = 1;
    context.fillStyle = halo;
    context.fillRect(g.destinationX - radius, g.destinationY - radius, radius * 2, radius * 2);

    const scale = g.size / 24;
    context.save();
    context.translate(g.destinationX - g.size / 2, g.destinationY - g.size / 2);
    context.scale(scale, scale);
    context.lineJoin = 'round';
    context.lineCap = 'round';
    context.setLineDash([shown * 64, 400]);
    for (const path of paths[glyphKey]) {
      context.strokeStyle = 'rgb(126, 160, 255)';
      context.globalAlpha = (.16 + arrival * .22) * shown;
      context.lineWidth = 7 / scale;
      context.stroke(path);
      context.strokeStyle = 'rgb(232, 239, 255)';
      context.globalAlpha = .95;
      context.lineWidth = 1.5 / scale;
      context.stroke(path);
    }
    context.restore();
  }

  function place(element, x, y, opacity, shift) {
    element.style.transform = 'translate(' + x.toFixed(1) + 'px, ' + y.toFixed(1) + 'px) translate(-50%, ' + shift + ')';
    element.style.opacity = opacity.toFixed(3);
  }

  function draw() {
    if (!width) return;
    layout();
    const g = geometry;
    context.clearRect(-BLEED, -BLEED, width + BLEED * 2, height + BLEED * 2);
    context.globalCompositeOperation = 'source-over';
    context.lineCap = 'round';
    context.lineJoin = 'round';
    phoneBody();

    const drawn = Math.round(LOOP_POINTS * clamp01(intro.value));
    context.save();
    roundedRect(g.px - g.pw / 2 + 1, g.py - g.ph / 2 + 1, g.pw - 2, g.ph - 2, g.pw * .2);
    context.clip();
    context.globalCompositeOperation = 'lighter';
    for (const thread of threads) {
      traceLoop(thread);
      const away = clamp01(thread.growth.value);
      const journal = thread.id === 'journal';
      glow(loopX, loopY, drawn, thread.rgb, journal ? .16 : .05);
      ribbon(loopX, loopY, drawn, 3, thread.rgb, journal ? 1 : .72 - away * .1, journal ? .6 : .3);
      if (drawn === LOOP_POINTS) {
        for (let k = 0; k < 2; k++) {
          const head = Math.floor(fraction(time * (journal ? .09 : .05) + k / 2 + thread.index * .13) * LOOP_POINTS);
          pulse(loopX, loopY, head, 12, LOOP_POINTS, thread.rgb, .8);
        }
      }
    }
    context.restore();

    context.globalCompositeOperation = 'lighter';
    for (const thread of threads) {
      const away = clamp01(thread.growth.value);
      if (away < .004) continue;
      traceStrand(thread);
      const to = Math.max(1, Math.round(STRAND_POINTS * away));
      glow(strandX, strandY, to, thread.rgb, .1);
      ribbon(strandX, strandY, to, 3, thread.rgb, .95, .5);
      for (let k = 0; k < 2; k++) {
        const head = Math.floor(fraction(time * .21 + k / 2 + thread.index * .17) * STRAND_POINTS);
        if (head < to) pulse(strandX, strandY, head, 9, 0, thread.rgb, .95);
      }
      if (to < STRAND_POINTS && Math.abs(thread.growth.velocity) > .02) {
        pulse(strandX, strandY, to, 6, 0, thread.rgb, 1);
      }
    }
    context.globalCompositeOperation = 'source-over';
    gate();
    destinationGlyph();
    context.globalAlpha = 1;

    const appear = clamp01(intro.value * 1.6);
    // Stacked layouts send the strands out of the bottom edge, so the phone's label sits above it.
    if (g.wide) place(phoneLabel, g.px, g.py + g.ph / 2 + 16, appear, '0');
    else place(phoneLabel, g.px, g.py - g.ph / 2 - 14, appear, '-100%');
    place(destinationLabel, g.destinationX, g.destinationY + g.size / 2 + 18, clamp01(glyph.value), '0');
    for (const thread of threads) {
      const tag = tags[thread.id];
      if (!tag) continue;
      const shown = g.wide ? clamp01((thread.growth.value - .62) * 5) : 0;
      place(tag, thread.tagX, thread.tagY, shown, '-50%');
    }
  }

  function update(dt) {
    let reached = false;
    for (const thread of threads) {
      thread.growth.target = thread.wanted && time >= thread.startAt ? 1 : 0;
      advance(thread.growth, dt);
      thread.fan += (thread.slot * geometry.spacing - thread.fan) * (1 - Math.exp(-dt * 6));
      if (thread.growth.value > .97) {
        const before = fraction((time - dt) * .21 + thread.index * .17);
        const after = fraction(time * .21 + thread.index * .17);
        if (after < before || fraction(after + .5) < fraction(before + .5)) reached = true;
      }
    }
    glyph.target = destination !== 'phone' && !sealed && time >= glyphAt ? 1 : 0;
    for (const item of [share, glyph, intro, tug, hover]) advance(item, dt);
    const follow = 1 - Math.exp(-dt * 14);
    pointer.x += (pointer.targetX - pointer.x) * follow;
    pointer.y += (pointer.targetY - pointer.y) * follow;
    arrival = reached ? 1 : arrival * Math.exp(-dt * 3.2);
    sealGlow = sealed ? 1 : sealGlow * Math.exp(-dt * 2.4);
  }

  function frame(now) {
    request = 0;
    const dt = Math.min(.05, (now - last) / 1000 || 0);
    last = now;
    time += dt;
    update(dt);
    draw();
    schedule();
  }

  function schedule() {
    if (!request && visible && !document.hidden && !reducedMotion.matches) {
      last = performance.now();
      request = requestAnimationFrame(frame);
    }
  }

  // With reduced motion every change lands as one finished, still picture.
  function still() {
    if (!reducedMotion.matches) return schedule();
    layout();
    for (const thread of threads) {
      thread.growth.target = thread.wanted ? 1 : 0;
      settle(thread.growth);
      thread.fan = thread.slot * geometry.spacing;
    }
    glyph.target = destination !== 'phone' && !sealed ? 1 : 0;
    intro.target = 1;
    tug.target = 0;
    hover.target = 0;
    for (const item of [share, glyph, intro, tug, hover]) settle(item);
    draw();
  }

  function route() {
    const sharing = destination !== 'phone' && !sealed;
    const leaving = threads.filter(thread => thread.id !== 'journal' && sharing && crossing.has(thread.id));
    share.target = sharing ? 1 : 0;
    for (const thread of threads) {
      const order = leaving.indexOf(thread);
      if (order < 0) {
        thread.wanted = false;
        continue;
      }
      thread.slot = order - (leaving.length - 1) / 2;
      if (!thread.wanted) thread.startAt = time + .22 + order * .1;
      thread.wanted = true;
    }
    still();
  }

  function resize() {
    const box = view.getBoundingClientRect();
    width = box.width;
    height = box.height;
    const ratio = Math.min(devicePixelRatio || 1, 2);
    canvas.width = Math.round((width + BLEED * 2) * ratio);
    canvas.height = Math.round((height + BLEED * 2) * ratio);
    context.setTransform(ratio, 0, 0, ratio, BLEED * ratio, BLEED * ratio);
    layout();
    if (reducedMotion.matches) still();
    else draw();
  }

  function track(event) {
    const box = view.getBoundingClientRect();
    pointer.targetX = event.clientX - box.left;
    pointer.targetY = event.clientY - box.top;
    if (hover.value < .02) {
      pointer.x = pointer.targetX;
      pointer.y = pointer.targetY;
    }
    hover.target = 1;
  }
  view.addEventListener('pointermove', track);
  view.addEventListener('pointerdown', track);
  for (const type of ['pointerleave', 'pointercancel']) view.addEventListener(type, () => { hover.target = 0; });
  view.addEventListener('pointerup', event => { if (event.pointerType !== 'mouse') hover.target = 0; });

  new ResizeObserver(resize).observe(view);
  new IntersectionObserver(([entry]) => {
    visible = entry.isIntersecting;
    if (visible && entry.intersectionRatio > .3) intro.target = 1;
    still();
  }, { threshold: [0, .35] }).observe(view);
  document.addEventListener('visibilitychange', schedule);
  reducedMotion.addEventListener('change', still);

  return {
    show(key, ids) {
      if (key !== 'phone' && key !== glyphKey) {
        glyphKey = key;
        glyph.value = 0;
        glyph.velocity = 0;
        glyphAt = time + (destination === 'phone' ? .7 : .15);
      } else if (destination === 'phone' && key !== 'phone') {
        glyphAt = time + .7;
      }
      destination = key;
      crossing = new Set(ids);
      route();
    },
    seal(on) {
      sealed = on;
      route();
    },
    // The journal ribbon strains toward the gate and is pulled straight back.
    refuse() {
      if (reducedMotion.matches) return;
      tug.velocity += 5.2;
      schedule();
    }
  };
}
