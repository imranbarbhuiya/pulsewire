import { amplitude, end, jump, sample, stops } from './day.js';
import { createPrivacyScene, strands } from './privacy-scene.js';

const $ = selector => document.querySelector(selector);
const $$ = selector => [...document.querySelectorAll(selector)];
const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)');
const scrub = $('#scrub');
const play = $('#play-day');
const art = $('.art');
const trace = $('#trace');
const output = $('#day-value');
const time = $('#time');
const screen = $('#screen');
const quietEgg = $('#quiet-egg');
const eggToast = $('#egg-toast');
const privacyLock = $('#privacy-lock');
let timer;
let bars = [];

function draw(parent, d, opacity = 1) {
  const path = document.createElementNS('http://www.w3.org/2000/svg', 'path');
  path.setAttribute('d', d);
  path.setAttribute('opacity', opacity);
  parent.append(path);
  return path;
}

function animateIn(element) {
  if (reducedMotion.matches) return;
  element.animate([{ opacity: .45, translate: '0 4px' }, { opacity: 1, translate: '0 0' }],
    { duration: 230, easing: 'cubic-bezier(.22, 1, .36, 1)' });
}

function showPortrait(phase) {
  art.dataset.phase = phase;
  let next = $('[data-portrait="' + phase + '"]');
  if (!next) {
    next = new Image(1536, 1024);
    next.dataset.portrait = phase;
    next.className = 'portrait';
    next.alt = '';
    next.sizes = $('.portrait').sizes;
    const imageBase = phase === 'run' ? 'run-v2' : phase;
    next.srcset = '/assets/' + imageBase + '-sm.webp 810w, /assets/' + imageBase + '.webp 1536w';
    next.src = '/assets/' + imageBase + '.webp';
    $('.portraits').append(next);
  }
  // A resize can replace a srcset candidate mid-decode. Follow the image's actual load.
  const reveal = () => {
    if (phase !== art.dataset.phase) return;
    for (const portrait of $$('.portrait')) portrait.classList.toggle('current', portrait === next);
  };
  if (next.complete && next.naturalWidth) reveal();
  else next.onload = reveal;
}

function placeCursor(index) {
  const position = index / end;
  const width = trace.clientWidth;
  const excess = Math.max(0, time.offsetWidth / 2 - 12 - width * Math.min(position, 1 - position));
  $('.track').style.setProperty('--progress', position * 100 + '%');
  time.style.translate = (position < .5 ? excess : -excess) + 'px 0';
  for (const [n, bar] of bars.entries()) {
    const distance = n / (bars.length - 1) - position;
    bar.classList.toggle('highlight', distance <= .001);
  }
}

function sizeTrace() {
  const width = trace.clientWidth;
  if (!width) return;
  trace.replaceChildren();
  const count = Math.max(1, Math.round(width / 5.2));
  bars = Array.from({ length: count + 1 }, (_, i) => {
    const half = amplitude(i / count);
    const bar = draw(trace, 'M' + (i * 1000 / count) + ' ' + (40 - half) + 'v' + half * 2);
    bar.style.strokeWidth = 2550 / width;
    return bar;
  });
  placeCursor(scrub.valueAsNumber);
}

function setSample(index) {
  const { phase, time: clock, label, bpm, name, icon, value, unit, filled } = sample(index);
  if (phase !== art.dataset.phase) {
    showPortrait(phase);
    animateIn($('.day-title > div'));
    animateIn($('.score-data .glass'));
  }
  scrub.value = index;
  time.textContent = clock;
  $('#phase').textContent = label;
  $('#bpm').textContent = bpm;
  $('#score-name').textContent = name;
  $('#score-icon').setAttribute('href', '#' + icon);
  $('#score').textContent = value;
  $('#unit').textContent = unit;
  $('#ring-value').setAttribute('stroke-dasharray', filled + ' 100');
  $('#sparkline').setAttribute('d', bpm > 115
    ? 'M1 20h7l3-6 4 7 5-16 4 23 4-11 4 3h5l3-8 4 8h4l4-12 4 19 3-7h4'
    : 'M1 18h9l4-4 4 4h7l4-12 4 21 4-12 4 3h5l5-5 5 5h7');
  const description = clock + '. ' + label + '. Heart rate ' + bpm + ' bpm. ' + name + ' ' + value + unit.replace('/', ' out of') + '.';
  scrub.setAttribute('aria-valuetext', description);
  // Announce manual jumps, without reading out a new value every tick during playback.
  if (!timer) output.value = description;
  placeCursor(index);
  const quiet = index === 8;
  if (quiet) art.dataset.egg = 'quiet';
  else if (art.dataset.egg === 'quiet') art.removeAttribute('data-egg');
  quietEgg.setAttribute('aria-hidden', String(!quiet));
}

function playbackState(playing) {
  play.title = playing ? 'Pause sample day' : 'Play sample day';
  play.setAttribute('aria-label', play.title);
  play.querySelector('use').setAttribute('href', playing ? '#pause' : '#play');
}

function pauseDay() {
  if (!timer) return;
  clearTimeout(timer);
  timer = undefined;
  playbackState(false);
  output.value = scrub.getAttribute('aria-valuetext');
}

function playStep(index) {
  if (index > end) return pauseDay();
  const delay = stops.includes(index) ? 1650 : 145;
  timer = setTimeout(() => playStep(index + 1), delay);
  setSample(index);
}

play.addEventListener('click', () => {
  if (timer) return pauseDay();
  playbackState(true);
  // A first play introduces the whole day. After pausing, resume from the current point.
  const start = play.dataset.started && scrub.valueAsNumber < end ? scrub.valueAsNumber : 0;
  play.dataset.started = 'true';
  playStep(start);
});
scrub.addEventListener('pointerdown', pauseDay);
scrub.addEventListener('input', () => { pauseDay(); setSample(scrub.valueAsNumber); });
for (const [id, direction] of [['#prev', -1], ['#next', 1]]) {
  $(id).addEventListener('click', () => {
    pauseDay();
    setSample(jump(scrub.valueAsNumber, direction));
  });
}
new ResizeObserver(sizeTrace).observe(trace);
new IntersectionObserver(([entry]) => {
  if (!entry.isIntersecting) pauseDay();
}).observe($('.hero'));
document.addEventListener('visibilitychange', () => { if (document.hidden) pauseDay(); });
setSample(scrub.valueAsNumber);

// Small local-first signatures stay optional, time-limited and announced to assistive technology.
let brandClicks = 0;
let brandClickTimer;
let eggTimer;
function clearEgg() {
  clearTimeout(eggTimer);
  document.body.removeAttribute('data-egg');
  eggToast.setAttribute('aria-hidden', 'true');
  privacyLock.setAttribute('aria-pressed', 'false');
  scene.seal(false);
}
function showEgg(kind, message) {
  document.body.dataset.egg = kind;
  eggToast.textContent = message;
  eggToast.setAttribute('aria-hidden', 'false');
  privacyLock.setAttribute('aria-pressed', String(kind === 'vault'));
  scene.seal(kind === 'vault');
  clearTimeout(eggTimer);
  eggTimer = setTimeout(clearEgg, 3200);
}
for (const brand of $$('.brand')) {
  brand.addEventListener('click', event => {
    const keyboardActivation = event.detail === 0;
    brandClicks += 1;
    clearTimeout(brandClickTimer);
    brandClickTimer = setTimeout(() => { brandClicks = 0; }, 900);
    if (keyboardActivation || brandClicks > 1) event.preventDefault();
    if (brandClicks < 4) return;
    event.preventDefault();
    brandClicks = 0;
    showEgg('signal', 'Local-first, by design.');
  });
}
privacyLock.addEventListener('click', () => {
  if (document.body.dataset.egg === 'vault') clearEgg();
  else showEgg('vault', 'Local vault sealed. Nothing left this iPhone.');
});

// The accordion and phone stay in sync even when someone switches quickly over a slow connection.
const alts = {
  today: screen.alt,
  sleep: 'Sample of 7 hours and 20 minutes of sleep with a chart of awake, REM, core and deep stages',
  fitness: 'Sample cardio strain of 10.3 out of 21, with a personal range of 12.8 to 15.6',
  insights: 'Weekly comparisons of recovery, sleep, strain, steps and exercise time'
};
const chapters = $$('.chapters button');
const phoneTabs = $$('.phone-tabs button');
const mobileLayout = matchMedia('(max-width: 760px)');
function selectChapter(button, collapsible = false) {
  const name = button.dataset.screen;
  const expand = !collapsible || button.getAttribute('aria-expanded') !== 'true';
  for (const other of chapters) {
    const current = other.dataset.screen === name && expand;
    other.setAttribute('aria-expanded', current);
    document.getElementById(other.getAttribute('aria-controls')).hidden = !current;
  }
  if (name !== $('.demo').dataset.view) {
    $('.demo').dataset.view = name;
    for (const tab of phoneTabs) tab.setAttribute('aria-pressed', tab.dataset.screen === name);
    screen.alt = alts[name];
    screen.src = '/assets/' + name + '.png';
    animateIn(screen);
  }
}
for (const button of chapters) {
  button.addEventListener('click', () => selectChapter(button, !mobileLayout.matches));
}
for (const tab of phoneTabs) {
  tab.addEventListener('click', () => selectChapter(tab));
}

// Each destination lists the threads that cross to it. Where the owner picks them, the chips toggle.
const destinations = {
  phone: { heading: 'On your iPhone by default', explanation: 'Pulsewire reads the Apple Health categories you choose. Your daily report stays on your iPhone by default, and your journal never joins a sharing route.', title: 'iPhone', note: '', status: 'Stays on this iPhone', caption: 'All six stay on your iPhone', crossing: [] },
  watch: { heading: 'A small daily summary', explanation: 'Enable Widget & Watch when you want today’s sleep, recovery, strain and refresh time on the widget or paired Watch. The route stays limited to that summary.', title: 'Widget & Watch', note: 'today’s summary', status: 'Today’s summary only', caption: 'Three cross, for today only', crossing: ['sleep', 'recovery', 'strain'] },
  chat: { heading: 'Only stress and energy', explanation: 'At your direction, Pulsewire sends only stress and energy estimates to the Slack workspace you connect. Raw readings and journal entries stay out of the route, and the status expires automatically.', title: 'Slack', note: 'stress and energy, nothing else', status: 'Two estimates only', caption: 'Two cross, then expire', crossing: ['stress', 'energy'] },
  link: { heading: 'A destination you approve', explanation: 'Pulsewire sends directly to the HTTPS address you approve. Review the exact address, metrics and score window before uploads begin. Changing a metric pauses this route for review.', title: 'Your webhook', note: 'the metrics you approve', status: 'You approve every metric', caption: 'You pick what crosses. Tap a thread.', crossing: ['sleep', 'recovery'], choose: true },
  spark: { heading: 'Choose what an assistant can see', explanation: 'The receiver exposes only the current scores, trends, summaries, readings or event notifications you approve. Full access remains an explicit choice, and your iPhone journal stays private.', title: 'AI assistant', note: 'the access you grant', status: 'Scoped access', caption: 'You pick what crosses. Tap a thread.', crossing: ['recovery', 'stress', 'energy'], choose: true }
};
const sceneRoot = $('#privacy-scene');
const chips = $$('#visual-chips button');
const caption = $('#payload-caption');
const tags = {};
for (const strand of strands) {
  const color = 'rgb(' + strand.rgb + ')';
  chips.find(chip => chip.dataset.strand === strand.id).style.setProperty('--strand', color);
  if (strand.id === 'journal') continue;
  const tag = document.createElement('span');
  tag.textContent = strand.label;
  tag.style.setProperty('--strand', color);
  tags[strand.id] = tag;
  $('#scene-tags').append(tag);
}
const scene = createPrivacyScene({
  view: $('#scene-view'), canvas: $('#scene-canvas'), phoneLabel: $('#scene-phone-label'),
  destinationLabel: $('#scene-destination-label'), tags, reducedMotion
});
const chosen = Object.fromEntries(Object.entries(destinations).map(([key, { crossing }]) => [key, new Set(crossing)]));
let captionTimer;
function showDestination(key) {
  const destination = destinations[key];
  clearTimeout(captionTimer);
  sceneRoot.dataset.kind = key;
  sceneRoot.setAttribute('aria-label', destination.heading);
  $('#visual-status').textContent = destination.status;
  $('#node-destination-title').textContent = destination.title;
  $('#node-destination-note').textContent = destination.note;
  $('#explanation-title').textContent = destination.heading;
  $('#explanation-copy').textContent = destination.explanation;
  caption.textContent = destination.caption;
  for (const chip of chips) {
    const journal = chip.dataset.strand === 'journal';
    chip.setAttribute('aria-pressed', chosen[key].has(chip.dataset.strand));
    chip.disabled = !journal && !destination.choose;
  }
  scene.show(key, chosen[key]);
}
for (const button of $$('[data-destination]')) {
  button.addEventListener('click', () => {
    for (const other of $$('[data-destination]')) other.setAttribute('aria-pressed', other === button);
    button.scrollIntoView({ behavior: reducedMotion.matches ? 'auto' : 'smooth', block: 'nearest', inline: 'nearest' });
    showDestination(button.dataset.destination);
    animateIn($('#explanation'));
  });
}
for (const chip of chips) {
  chip.addEventListener('click', () => {
    const key = sceneRoot.dataset.kind;
    const strand = chip.dataset.strand;
    if (strand === 'journal') {
      scene.refuse();
      caption.textContent = 'The journal has no switch. It stays on your iPhone.';
      clearTimeout(captionTimer);
      captionTimer = setTimeout(() => { caption.textContent = destinations[key].caption; }, 3200);
      return;
    }
    if (chosen[key].has(strand)) chosen[key].delete(strand);
    else chosen[key].add(strand);
    showDestination(key);
  });
}
showDestination('phone');

// Draw the supporting line art once, outside the critical path for the hero.
function lineArt() {
  const contours = $('#contours');
  const tide = $('#tide');
  for (let i = 0; i < 45; i++) {
    const t = i / 44;
    const r = 178 + t * 205;
    const ellipse = document.createElementNS(contours.namespaceURI, 'ellipse');
    ellipse.setAttribute('rx', r);
    ellipse.setAttribute('ry', r * .76);
    ellipse.setAttribute('transform', 'rotate(' + (16 + t * 74) + ')');
    ellipse.setAttribute('opacity', .94 - .83 * t);
    contours.append(ellipse);
    const peak = 225 * Math.sin(t * 4.8);
    draw(tide, 'M-5 ' + (52 + 330 * t) + ' C175 ' + (170 - peak) + ',220 ' + (277 + peak) + ',535 211 S1140 ' +
      (280 - peak * 1.7) + ',1445 ' + (354 - 320 * t), .55);
  }
}
requestAnimationFrame(lineArt);

const menu = $('#menu-toggle');
function menuState(open) {
  menu.setAttribute('aria-expanded', open);
  menu.setAttribute('aria-label', open ? 'Close navigation' : 'Open navigation');
  menu.querySelector('use').setAttribute('href', open ? '#close' : '#menu');
  $('#links').classList.toggle('open', open);
}
menu.addEventListener('click', event => {
  const open = !$('#links').classList.contains('open');
  menuState(open);
  if (open && event.detail === 0) $('#links a').focus();
});
document.addEventListener('focusin', event => {
  if (!event.target.closest('.mast') && $('#links').classList.contains('open')) menuState(false);
});
mobileLayout.addEventListener('change', () => {
  menuState(false);
  if (mobileLayout.matches) selectChapter($('.phone-tabs [aria-pressed=true]'));
});
document.addEventListener('click', event => {
  if (!menu.contains(event.target)) menuState(false);
});
document.addEventListener('keydown', event => {
  if (event.key === 'Escape' && $('#links').classList.contains('open')) { menuState(false); menu.focus(); }
});
const video = $('#video-tour video');
for (const link of $$('[data-open]')) {
  link.addEventListener('click', event => {
    if (event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
    event.preventDefault();
    pauseDay();
    const modal = document.getElementById(link.dataset.open);
    modal.showModal();
    if (modal.contains(video)) {
      video.currentTime = 0;
      video.play().catch(() => { /* The native controls remain available if autoplay is blocked. */ });
    }
  });
}
for (const modal of $$('dialog')) {
  modal.querySelector('.close').addEventListener('click', () => modal.close());
  modal.addEventListener('click', event => {
    if (event.target !== modal) return;
    const r = modal.getBoundingClientRect();
    if (event.clientX < r.left || event.clientX > r.right || event.clientY < r.top || event.clientY > r.bottom) modal.close();
  });
}
$('#video-tour').addEventListener('close', () => video.pause());
$('.tour-link').addEventListener('click', () => $('#video-tour').close());
