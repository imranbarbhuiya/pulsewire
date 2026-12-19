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
  * {box-sizing:border-box}
  body {margin:0;color:#10192d;background:#f3f6fc;font:16px/1.45 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif}
  main {max-width:580px;margin:auto;padding:32px 18px 64px}
  header {display:flex;align-items:center;gap:9px;font-size:21px;font-weight:680;letter-spacing:-.8px}
  h1 {font-size:clamp(29px,6vw,36px);line-height:1.1;letter-spacing:-1.1px;margin:26px 0 12px}
  h2,summary {font-size:16px;letter-spacing:-.3px;font-weight:620;margin:0}
  p,small {font-size:14px;color:#505f76;margin:7px 0 12px}
  strong,bdi {overflow-wrap:anywhere}
  fieldset {margin:0;padding:0;min-width:0;border:none}
  section,.recipient {padding:19px;background:white;border:1px solid #dbe3f1;border-radius:20px;margin:15px 0}
  .recipient p {margin:3px 0;font-size:14px}
  .recipient strong {font-size:18px}
  label,button,summary,select {cursor:pointer}
  input,button,select {font:inherit;accent-color:#234cff}
  :focus-visible {outline:3px solid #4874ff;outline-offset:3px}
  select,input[type=password],input[type=text] {font-size:16px;background:#f8faff;border:1px solid #cdd7e9;border-radius:10px;padding:10px 9px;max-width:100%;color:inherit}
  input[type=password],input[type=text] {width:100%;margin-top:6px}
  input[type=radio],input[type=checkbox] {width:19px;height:19px;flex:none;margin:0}
  .modes,.grid,.buttons {display:grid;grid-template-columns:1fr 1fr;gap:9px}
  .option,.line {display:flex;align-items:center;gap:10px;min-height:43px;font-size:15px}
  .modes label {padding:12px;border-radius:13px;border:1px solid #ccd6e7;font-weight:580;background:white}
  .modes label:has(:checked) {border-color:#234cff;color:#153ccc;background:#eef3ff}
  .line {justify-content:space-between;margin-top:11px;flex-wrap:wrap}
  .line select {flex:0 1 auto}
  .grid {gap:0 14px}
  .grid label {line-height:1.2;padding-block:6px}
  details {border-top:1px solid #e1e7f1;margin-top:9px;padding-top:7px}
  summary {padding:9px 0;min-height:42px}
  details[open] summary {color:#2349d3}
  details:has(:checked:not(option)) summary:after {content:" •";color:#234cff}
  .warning {color:#733609;background:#fff6e8;border:1px solid #efce93}
  .warning p {color:inherit}
  button .custom,button .full {display:none}
  @supports selector(:has(*)) {
    .full,form:has(#full:checked) .custom,button .fallback {display:none}
    form:has(#full:checked) .full,form:has(input[value=custom]:checked) button .custom {display:block}
  }
  .error {background:#ffebe7;color:#842715;padding:14px;border-radius:12px}
  .buttons {grid-template-columns:minmax(82px,1fr) 2fr;margin:20px 0 12px}
  button {border:0;border-radius:100px;min-height:49px;padding:10px;background:#e2e9f8;color:#13213b;font-weight:600}
  button[type=submit] {background:#234cff;color:white}
  button[value=deny] {grid-column:1;grid-row:1}
  button:disabled {opacity:.45;cursor:default}
  @media(max-width:410px){section,.recipient{padding:15px}.modes .option{padding:10px 8px;gap:7px;font-size:14px}.metrics .grid{grid-template-columns:1fr}}
</style>
</head>
<body>
<main>
  <header><svg width="36" height="30" viewBox="0 0 48 40" fill="none" aria-hidden="true"><path d="M2.8 20h6.6l4-9.6 6.4 24.2L28 4.8 34 28l4.2-8H45" stroke="#234cff" stroke-width="5" stroke-linecap="round" stroke-linejoin="round"/></svg>Pulsewire</header>
  <h1>Choose what to share</h1>
  <div class="recipient">
    <strong><bdi>${escape(params.clientName)}</bdi></strong>
    <p>Return to <bdi>${escape(new URL(params.redirectUri).host)}</bdi></p>
    <p>Receiver <bdi>${escape(new URL(params.resource).host)}</bdi></p>
  </div>
  <p>The assistant supplied its name. Check both addresses. This creates a separate connection. Earlier approvals stay active until they expire or you revoke them.</p>
  ${params.error ? `<p role="alert" class="error">${escape(params.error)}</p>` : ''}
  <form method="POST" action="/oauth/authorize">
    ${hidden}
    <fieldset ${params.ready ? '' : 'disabled'}>
      <div class="modes" role="group" aria-label="Access level">
        <label class="option"><input type="radio" name="mode" value="custom" checked>Selected data</label>
        <label class="option"><input type="radio" name="mode" id="full" value="full">Full access</label>
      </div>
      <section class="custom">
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
        <h2>All uploaded data, including future uploads</h2>
        <p>Share all retained readings, timestamps, sources, score history and context, sync status, and permission to read and add receiver notes. ${params.events ? 'Includes notifications to any callback origin the receiver allows.' : 'Includes notifications if the owner enables events later.'}</p>
        This excludes your iPhone journal, upload token and receiver management.
        <label class="option"><input type="checkbox" name="confirmFull" value="yes">I approve full access for the selected duration.</label>
      </section>
      <section>
        <label class="line">Access lasts<select name="duration">
          <option value="once">Once</option><option value="week" selected>7 days</option>
          <option value="month">30 days</option><option value="ongoing">Until revoked</option>
        </select></label>
        <p class="custom">Once allows one successful current-score read in the next ten minutes. Choose a longer duration for other data.</p>
        <p class="full">Choose 7 days, 30 days or until revoked. Once is reserved for current scores.</p>
        <label>Approval code or token<input type="password" name="token" autocomplete="off" required></label>
        <p>Use a five-minute code from Manage Receiver or the owner’s MCP_APPROVAL_TOKEN. Never paste either into chat.</p>
      </section>
    </fieldset>
    <p>The assistant may store copies under its own privacy policy. End future access in Manage Receiver. This does not delete copies it already received.</p>
    <div class="buttons">
      <button type="submit" name="decision" value="allow" ${params.ready ? '' : 'disabled'}><span class="custom">Allow selected data</span><span class="full">Allow full access</span><span class="fallback">Approve connection</span></button>
      <button name="decision" value="deny" formnovalidate>Cancel</button>
    </div>
  </form>
</main>
</body>
</html>`;
}
