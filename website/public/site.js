import { amplitude, end, jump, sample, stops } from './day.js';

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
function showEgg(kind, message) {
  document.body.dataset.egg = kind;
  eggToast.textContent = message;
  eggToast.setAttribute('aria-hidden', 'false');
  privacyLock?.setAttribute('aria-pressed', String(kind === 'vault'));
  clearTimeout(eggTimer);
  eggTimer = setTimeout(() => {
    document.body.removeAttribute('data-egg');
    eggToast.setAttribute('aria-hidden', 'true');
    privacyLock?.setAttribute('aria-pressed', 'false');
  }, 3200);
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
privacyLock?.addEventListener('click', () => {
  if (document.body.dataset.egg === 'vault') {
    document.body.removeAttribute('data-egg');
    eggToast.setAttribute('aria-hidden', 'true');
    privacyLock.setAttribute('aria-pressed', 'false');
    clearTimeout(eggTimer);
    return;
  }
  showEgg('vault', 'Local vault sealed. Nothing left this iPhone.');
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

const destinations = {
  phone: { heading: $('#explanation h4').textContent, explanation: $('#explanation p').textContent, icon: 'iphone-pro', label: 'iPhone', note: 'local only', kicker: 'Private by default', status: 'On this iPhone', scope: 'No upload', chips: ['Sleep', 'Recovery', 'Journal'] },
  watch: { heading: 'A small daily summary', explanation: 'If you enable Widget & Watch, today’s sleep, recovery, strain and refresh time go to the widget and your paired Watch. These scores can be visible on the Lock Screen.', icon: 'watch', label: 'Widget & Watch', note: 'today only', kicker: 'A small daily summary', status: 'You enable it', scope: 'Today only', chips: ['Sleep', 'Recovery', 'Strain'] },
  chat: { heading: 'Only stress and energy', explanation: 'These estimates are the only health information Pulsewire shares with Slack. Your status includes an emoji and expires automatically. Anyone who can see your status can see the scores.', icon: 'slack', label: 'Slack', note: 'two estimates', kicker: 'Two estimates only', status: 'Expires automatically', scope: 'Stress + energy', chips: ['Stress', 'Energy', 'No readings'] },
  link: { heading: 'A destination you approve', explanation: 'Review the exact HTTPS address, metrics and score summaries before uploads begin. The first sync can include up to 90 days of history. Adding a metric pauses sharing for review. Disconnecting leaves previous uploads on the server.', icon: 'webhook', label: 'Custom webhook', note: 'consent required', kicker: 'Review before upload', status: 'HTTPS address', scope: 'Selected metrics', chips: ['Selected metrics', '90-day history', 'Consent'] },
  spark: { heading: 'Choose what an assistant can see', explanation: 'Pulsewire starts with selected data off. Approve current stress or energy, trends, summaries, readings, notes or event notifications separately. One-time score reads, seven-day, 30-day and until-revoked access are available. Full access remains an explicit choice. Your iPhone journal stays private.', icon: 'assistant-orbit', label: 'AI assistant', note: 'approved scopes', kicker: 'Granular by design', status: 'You choose the scope', scope: 'Approved scopes', chips: ['Stress or energy', 'Trends', 'Events'] }
};
let destinationMotionTimer;
for (const button of $$('[data-destination]')) {
  button.addEventListener('click', () => {
    for (const other of $$('[data-destination]')) other.setAttribute('aria-pressed', other === button);
    button.scrollIntoView({ behavior: reducedMotion.matches ? 'auto' : 'smooth', block: 'nearest', inline: 'center' });
    const key = button.dataset.destination;
    const destination = destinations[key];
    const receiver = $('.receiver');
    const visual = $('.destination-visual');
    visual.dataset.kind = key;
    receiver.dataset.kind = key;
    receiver.querySelector('use').setAttribute('href', '#' + destination.icon);
    $('#receiver-label').textContent = destination.label;
    $('#receiver-note').textContent = destination.note;
    $('#visual-kicker').textContent = destination.kicker;
    $('#visual-status').textContent = destination.status;
    $('#visual-scope').textContent = destination.scope;
    const chips = $('#visual-chips');
    chips.replaceChildren(...destination.chips.map((label, index) => {
      const chip = document.createElement('span');
      chip.textContent = label;
      if (index === 0) chip.dataset.active = 'true';
      return chip;
    }));
    $('#explanation h4').textContent = destination.heading;
    $('#explanation p').textContent = destination.explanation;
    animateIn($('#explanation'));
    animateIn(receiver);
    animateIn(visual);
    visual.classList.remove('is-switching');
    void visual.offsetWidth;
    visual.classList.add('is-switching');
    clearTimeout(destinationMotionTimer);
    destinationMotionTimer = setTimeout(() => visual.classList.remove('is-switching'), 760);
    if (!reducedMotion.matches) {
      $('.packet-field').animate([{ opacity: .35, transform: 'scaleX(.72)' }, { opacity: 1, transform: 'scaleX(1)' }],
        { duration: 380, easing: 'cubic-bezier(.22, 1, .36, 1)' });
    }
  });
}

// Draw the supporting line art once, outside the critical path for the hero.
function strands() {
  const contours = $('#contours');
  const connections = $('#connections');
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
    const y = (t - .5) * 50;
    const high = 130 * Math.sin(t * 5.5);
    if (connections) draw(connections, 'M0 ' + (48 + y) + ' C112 ' + (48 - high) + ',236 ' + (48 + high) + ',400 ' + (48 - y), .38);
    const peak = 225 * Math.sin(t * 4.8);
    draw(tide, 'M-5 ' + (52 + 330 * t) + ' C175 ' + (170 - peak) + ',220 ' + (277 + peak) + ',535 211 S1140 ' +
      (280 - peak * 1.7) + ',1445 ' + (354 - 320 * t), .55);
  }
}
requestAnimationFrame(strands);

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
