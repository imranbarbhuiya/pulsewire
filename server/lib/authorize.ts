import { metrics } from './contracts.js';
import { currentScores, grantRequest, summaryNames, trendScores, type GrantRequest } from './permissions.js';

const fields = ['client_id', 'redirect_uri', 'code_challenge', 'code_challenge_method', 'state', 'resource', 'scope',
  'confirmFull', 'token', 'mode', 'duration', 'trendDays', 'summaryDays', 'readingDays', 'noteDays',
  'writeNotes', 'wellnessEvents', 'eventOrigin', 'decision'];
const selections = ['current', 'trends', 'summaries', 'readings', 'eventMetrics'];

export function permissionForm(form: URLSearchParams): GrantRequest | null {
  for (const key of form.keys()) {
    if (!selections.includes(key) && (!fields.includes(key) || form.getAll(key).length !== 1)) return null;
  }
  for (const key of ['writeNotes', 'wellnessEvents']) {
    if (form.has(key) && form.get(key) !== 'yes') return null;
  }
  const mode = form.get('mode');
  if (mode === 'full' && form.get('confirmFull') !== 'yes') return null;
  const number = (key: string, fallback: number) => {
    const raw = form.get(key);
    return raw === null ? fallback : ['0', '7', '30'].includes(raw) ? Number(raw) : NaN;
  };
  const parsed = grantRequest.safeParse({
    duration: form.get('duration'),
    permissions: mode === 'full' ? { mode } : {
      mode, current: form.getAll('current'), trends: form.getAll('trends'), trendDays: number('trendDays', 7),
      summaries: form.getAll('summaries'), summaryDays: number('summaryDays', 7),
      readings: form.getAll('readings'), readingDays: number('readingDays', 0),
      writeNotes: form.has('writeNotes'), noteDays: number('noteDays', 0),
      eventMetrics: form.getAll('eventMetrics'), wellnessEvents: form.has('wellnessEvents'),
      eventOrigin: form.get('eventOrigin')?.trim().replace(/\/$/, '') || null
    }
  });
  return parsed.success ? parsed.data : null;
}

const escape = (s: string) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;')
  .replaceAll('>', '&gt;').replaceAll('"', '&quot;').replaceAll("'", '&#39;');

const labels: Record<string, string> = {
  energy: 'Energy', stress: 'Stress', readiness: 'Readiness', sleepRegularity: 'Sleep regularity',
  sleepingHeartRate: 'Sleeping heart rate', trainingLoadRatio: 'Training load ratio',
  sleep: 'Sleep duration', heart: 'Heart & HRV', vitals: 'Overnight vitals', activity: 'Activity & workouts'
};
function choices(name: string, values: readonly string[]) {
  return `<div class="grid">${values.map(key =>
    `<label class="option"><input type="checkbox" name="${name}" value="${escape(key)}">${escape(labels[key] ?? key)}</label>`
  ).join('')}</div>`;
}

function windowSelect(name: string, label: string, first?: string) {
  return `<label class="line">${label}<select name="${name}">
    ${first ? `<option value="0">${first}</option>` : ''}
    <option value="7">Last 7 days</option><option value="30">Last 30 days</option></select></label>`;
}

export function authorizePage(params: {
  clientName: string; clientId: string; redirectUri: string; codeChallenge: string;
  state: string; resource: string; events: boolean; ready: boolean; error?: string;
}) {
  const hidden = Object.entries({
    client_id: params.clientId, redirect_uri: params.redirectUri, code_challenge: params.codeChallenge,
    code_challenge_method: 'S256', state: params.state, scope: 'mcp', resource: params.resource
  }).map(([key, value]) => `<input type="hidden" name="${key}" value="${escape(value)}">`).join('');
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Connect to Pulsewire</title>
<style>
  :root {color-scheme:light;--ink:#111a33;--muted:#596781;--line:#d9e1f0;--surface:#fff;--wash:#f5f7fc;--accent:#3157e8;--accent-wash:#edf1ff;--warning:#8b4b12;--warning-wash:#fff8ed}
  * {box-sizing:border-box}
  body {margin:0;color:var(--ink);background:var(--wash);font:16px/1.5 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif}
  main {max-width:680px;margin:auto;padding:26px 20px 72px}
  header {display:flex;align-items:center;justify-content:space-between;gap:12px;font-size:20px;font-weight:730;letter-spacing:-.7px}
  .brand {display:flex;align-items:center;gap:9px}
  .brand-note {font-size:12px;font-weight:650;letter-spacing:.1px;color:var(--muted);background:#e9edf7;border-radius:999px;padding:6px 10px}
  .hero {padding:48px 0 25px}
  .eyebrow {font-size:12px;font-weight:750;letter-spacing:.11em;text-transform:uppercase;color:var(--accent);margin:0 0 10px}
  h1 {font-size:clamp(35px,8vw,52px);line-height:1.02;letter-spacing:-2.1px;margin:0 0 15px}
  .lede {font-size:18px;line-height:1.45;max-width:44ch;color:var(--muted);margin:0}
  h2,summary {font-size:17px;letter-spacing:-.35px;font-weight:680;margin:0}
  p,small {font-size:14px;color:var(--muted);margin:8px 0 13px}
  strong,bdi {overflow-wrap:anywhere}
  fieldset {margin:0;padding:0;min-width:0;border:none}
  section,.recipient,.notice {padding:22px;background:var(--surface);border:1px solid var(--line);border-radius:22px;margin:15px 0}
  .recipient {display:grid;grid-template-columns:minmax(0,1fr) 34px minmax(0,1fr);align-items:center;gap:14px;padding:18px 20px}
  .party {min-width:0;display:grid;gap:3px}
  .party span {font-size:11px;font-weight:750;letter-spacing:.08em;text-transform:uppercase;color:var(--muted)}
  .party strong {font-size:17px;line-height:1.2}
  .party small {margin:0;font-size:12px;line-height:1.3}
  .route {display:grid;place-items:center;color:var(--accent);font-size:21px}
  .notice {display:flex;gap:12px;align-items:flex-start;background:#eef3ff;border-color:#cbd6ff;margin-top:12px}
  .notice-icon {display:grid;place-items:center;width:28px;height:28px;flex:none;border-radius:50%;background:var(--accent);color:white;font-weight:750}
  .notice p {margin:1px 0;color:#2b407f}
  label,button,summary,select {cursor:pointer}
  input,button,select {font:inherit;accent-color:var(--accent)}
  :focus-visible {outline:3px solid #6b8aff;outline-offset:3px}
  select,input[type=password],input[type=text] {font-size:16px;background:#fbfcff;border:1px solid #c9d4e8;border-radius:12px;padding:11px 12px;max-width:100%;color:inherit}
  input[type=password],input[type=text] {width:100%;margin-top:8px}
  input[type=radio],input[type=checkbox] {width:19px;height:19px;flex:none;margin:0}
  .modes,.grid,.buttons {display:grid;grid-template-columns:1fr 1fr;gap:10px}
  .option,.line {display:flex;align-items:center;gap:10px;min-height:43px;font-size:15px}
  .modes label {display:grid;grid-template-columns:auto 1fr;align-items:start;gap:10px;padding:16px;border-radius:16px;border:1px solid #cbd6e8;font-weight:650;background:#fbfcff;transition:border-color .18s,background .18s,box-shadow .18s}
  .modes label:has(:checked) {border-color:var(--accent);color:#1f42bd;background:var(--accent-wash);box-shadow:0 0 0 3px rgba(49,87,232,.09)}
  .mode-copy {display:grid;gap:3px}
  .mode-copy small {margin:0;font-size:12px;line-height:1.3}
  .line {justify-content:space-between;margin-top:11px;flex-wrap:wrap;gap:14px}
  .line select {flex:0 1 auto}
  .section-head {margin-bottom:13px}
  .section-head p {margin-bottom:0}
  .grid {gap:0 14px}
  .grid label {line-height:1.25;padding-block:7px}
  details {border-top:1px solid #e2e7f0;margin-top:10px;padding-top:8px}
  summary {display:flex;align-items:center;justify-content:space-between;gap:12px;padding:9px 0;min-height:44px;list-style:none}
  summary::-webkit-details-marker {display:none}
  summary:after {content:"+";font-size:23px;font-weight:400;color:var(--muted)}
  details[open] summary:after {content:"−"}
  details[open] summary {color:#2349d3}
  details:has(:checked:not(option)) summary:before {content:"Selected";order:2;font-size:11px;font-weight:700;letter-spacing:.03em;color:var(--accent);background:var(--accent-wash);border-radius:999px;padding:4px 8px}
  details:has(:checked:not(option)) summary:after {order:3}
  .approval {background:#f9fbff;border-color:#c9d5eb}
  .approval-head {display:flex;align-items:flex-start;gap:12px}
  .approval-icon {display:grid;place-items:center;width:31px;height:31px;flex:none;border-radius:10px;background:#e8eeff;color:var(--accent);font-weight:800}
  .approval-head p {margin:4px 0 0}
  .token-label {display:block;margin-top:19px;font-weight:650}
  .help-details {margin-top:14px;padding-top:12px}
  .help-details p {margin-bottom:3px}
  .warning {color:var(--warning);background:var(--warning-wash);border-color:#f0cf9c}
  .warning p {color:inherit}
  .warning h2 {display:flex;align-items:center;gap:8px}
  .warning h2:before {content:"!";display:grid;place-items:center;width:24px;height:24px;border-radius:50%;background:#f0cf9c;color:#6d3909;font-size:14px}
  button .custom,button .full {display:none}
  @supports selector(:has(*)) {
    .full,form:has(#full:checked) .custom,button .fallback {display:none}
    form:has(#full:checked) .full,form:has(input[value=custom]:checked) button .custom {display:block}
  }
  .error {background:#ffebe7;color:#842715;padding:14px 16px;border-radius:14px;border:1px solid #f4b4a9}
  .privacy-note {font-size:13px;line-height:1.45;margin:18px 2px 0}
  .buttons {grid-template-columns:minmax(120px,.75fr) 1.75fr;margin:22px 0 12px}
  button {border:0;border-radius:14px;min-height:53px;padding:11px 16px;background:#e5ebf7;color:#13213b;font-weight:700;transition:transform .18s,background .18s}
  button:hover:not(:disabled) {transform:translateY(-1px)}
  button[type=submit] {background:var(--accent);color:white;box-shadow:0 7px 18px rgba(49,87,232,.2)}
  button[value=deny] {grid-column:1;grid-row:1}
  button:disabled {opacity:.45;cursor:default;box-shadow:none}
  @media(max-width:520px){main{padding-inline:16px}.hero{padding-top:37px}.recipient{grid-template-columns:1fr 24px 1fr;gap:8px;padding-inline:15px}.recipient strong{font-size:15px}.modes{grid-template-columns:1fr}.buttons{grid-template-columns:1fr 1.5fr}section{padding:18px}.grid{grid-template-columns:1fr 1fr}}
  @media(max-width:370px){.brand-note{display:none}.recipient{grid-template-columns:1fr}.route{display:none}.grid{grid-template-columns:1fr}.buttons{grid-template-columns:1fr}.buttons button{grid-column:1;grid-row:auto}.buttons button[type=submit]{grid-row:1}}
  @media(prefers-reduced-motion:reduce){button,.modes label{transition:none}}
</style>
</head>
<body>
<main>
  <header><span class="brand"><svg width="36" height="30" viewBox="0 0 48 40" fill="none" aria-hidden="true"><path d="M2.8 20h6.6l4-9.6 6.4 24.2L28 4.8 34 28l4.2-8H45" stroke="#3157e8" stroke-width="5" stroke-linecap="round" stroke-linejoin="round"/></svg>Pulsewire</span><span class="brand-note">Private by default</span></header>
  <div class="hero">
    <p class="eyebrow">Secure connection</p>
    <h1>Connect <bdi>${escape(params.clientName)}</bdi></h1>
    <p class="lede">You decide which Pulsewire data this assistant can access, and how long the connection lasts.</p>
  </div>
  <div class="recipient" aria-label="Connection details">
    <div class="party"><span>Assistant</span><strong><bdi>${escape(params.clientName)}</bdi></strong><small>Returns to <bdi>${escape(new URL(params.redirectUri).host)}</bdi></small></div>
    <div class="route" aria-hidden="true">→</div>
    <div class="party"><span>Receiver</span><strong><bdi>${escape(new URL(params.resource).host)}</bdi></strong><small>Stores your approved data</small></div>
  </div>
  <div class="notice"><span class="notice-icon" aria-hidden="true">✓</span><p>Nothing is shared until you approve it. This creates a separate connection, so earlier approvals stay active until they expire or you revoke them.</p></div>
  ${params.error ? `<p role="alert" class="error">${escape(params.error)}</p>` : ''}
  <form method="POST" action="/oauth/authorize">
    ${hidden}
    <fieldset ${params.ready ? '' : 'disabled'}>
      <div class="modes" role="radiogroup" aria-label="Access level">
        <label><input type="radio" name="mode" value="custom" checked><span class="mode-copy"><span>Selected data</span><small>Choose categories and time windows</small></span></label>
        <label><input type="radio" name="mode" id="full" value="full"><span class="mode-copy"><span>Full access</span><small>All uploaded data and future uploads</small></span></label>
      </div>
      <section class="custom">
        <div class="section-head"><h2>Build your access</h2><p>Start with the latest scores, then open a section to share more detail.</p></div>
        <h2>Current scores</h2>
        <p>Share the latest value and whether it’s fresh. Underlying readings and exact times stay private.</p>
        ${choices('current', currentScores)}
        <details><summary>Score trends</summary>
          <p>Daily UTC values and averages for the scores you select.</p>
          ${choices('trends', trendScores)}${windowSelect('trendDays', 'Score history')}
        </details>
        <details><summary>Daily summaries</summary>
          <p>UTC totals and daily statistics. A daily value can come from a single measurement. Source names, exact times and notes stay private.</p>
          ${choices('summaries', summaryNames)}${windowSelect('summaryDays', 'Summary history')}
        </details>
        <details class="metrics"><summary>Individual readings</summary>
          <p>Includes exact times, values, units and IDs for these metrics. History includes matching deletions. Latest only can include older data.</p>
          ${choices('readings', metrics)}${windowSelect('readingDays', 'Reading history', 'Latest only')}
        </details>
        <details><summary>Receiver notes</summary>
          <p>These can include private health details. Your iPhone journal stays on your phone.</p>
          ${windowSelect('noteDays', 'Read notes', 'No access')}
          <label class="option"><input type="checkbox" name="writeNotes" value="yes">Add notes</label>
        </details>
        ${params.events ? `<details class="metrics"><summary>Event notifications</summary>
          <p>Notify one approved HTTPS origin of new changes after you connect. Messages include timing, IDs and counts without readings or scores.</p>
          <label class="option"><input name="wellnessEvents" type="checkbox" value="yes">Score updates</label>
          <h2>Changes to selected readings</h2>${choices('eventMetrics', metrics)}
          <label>Callback origin<input type="text" name="eventOrigin" placeholder="https://assistant.example" autocomplete="off"></label>
        </details>` : ''}
      </section>
      <section class="full warning">
        <h2>Everything this receiver has, and future uploads</h2>
        <p>Share all retained readings, timestamps, sources, score history and context, sync status, and permission to read and add receiver notes. ${params.events ? 'Includes notifications to any callback origin the receiver allows.' : 'Includes notifications if the owner enables events later.'}</p>
        <p>This still excludes your iPhone journal, upload token and receiver management.</p>
        <label class="option"><input type="checkbox" name="confirmFull" value="yes">I approve full access for the selected duration.</label>
      </section>
      <section class="approval">
        <div class="approval-head"><span class="approval-icon" aria-hidden="true">⌁</span><div><h2>Confirm with an owner code</h2><p>This proves the receiver owner approved this connection.</p></div></div>
        <label class="line">Access lasts<select name="duration">
          <option value="once">Once</option><option value="week" selected>7 days</option>
          <option value="month">30 days</option><option value="ongoing">Until revoked</option>
        </select></label>
        <p class="custom">Once allows one successful current-score read in the next ten minutes. Choose a longer duration for other data.</p>
        <p class="full">Choose 7 days, 30 days or until revoked. Once is reserved for current scores.</p>
        <label class="token-label">Approval code or token<input type="password" name="token" autocomplete="off" required aria-describedby="token-help"></label>
        <p id="token-help">Use a five-minute code from Manage Receiver or the receiver owner’s <bdi>MCP_APPROVAL_TOKEN</bdi>. Never paste either into an assistant chat.</p>
        <details class="help-details"><summary>Where do I get this code?</summary><p>If you own the receiver, open Pulsewire → Settings → Assistants → Manage Receiver → Create approval code. It works for one connection and expires after five minutes. Otherwise, ask the receiver owner to provide the code. The standing token is configured on the receiver server, not in Pulsewire.</p></details>
      </section>
    </fieldset>
    <p class="privacy-note">The assistant may store copies under its own privacy policy. End future access in Manage Receiver. This does not delete copies it already received.</p>
    <div class="buttons">
      <button type="submit" name="decision" value="allow" ${params.ready ? '' : 'disabled'}><span class="custom">Allow selected data</span><span class="full">Allow full access</span><span class="fallback">Approve connection</span></button>
      <button name="decision" value="deny" formnovalidate>Cancel</button>
    </div>
  </form>
</main>
</body>
</html>`;
}
