/* League operations: registration, team rep portal, front desk check-in, rules, contact, free agents.
   Loads after app.js and plugs into its router (V), actions and data. Nothing here touches money. */
const QS = new URLSearchParams(location.search);
const DTOKEN = QS.get('d');
const JOIN = QS.get('join');
const SITE = () => location.origin + location.pathname;
const POS = [['GK','Goalkeeper'],['DEF','Defender'],['MID','Midfielder'],['FWD','Forward']];
const posName = p => (POS.find(x => x[0] === p) || [p, ''])[1] || '';
const when = d => new Date(d).toLocaleString('en-CA', {timeZone: 'America/Vancouver', month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit'});
const field = (id, label, input, hint = '') => `<label class="fld" for="${id}"><span class="k">${label}</span>${input}${hint ? `<small class="muted">${hint}</small>` : ''}</label>`;
const check = (id, html, on = false) => `<label class="chk" for="${id}"><input type="checkbox" id="${id}" ${on ? 'checked' : ''}><span>${html}</span></label>`;
const trap = `<input type="text" id="hp-website" name="website" tabindex="-1" autocomplete="off" class="hp" aria-hidden="true">`;
const rpcErr = e => (e && e.message || 'Something went wrong. Try again.').replace(/^.*?: /, '');
const WAIVER = 'https://vernonsoccer.ca/content/adult-indoor-soccer';

/* ---------- Register (?join=CODE#register) ---------- */
let REG = {code: JOIN || '', team: null, err: '', done: null, busy: false};
V.register = () => {
  const head = `<section class="sec"><p class="k">Player registration</p><h1>Join your team</h1>`;
  if (REG.done) return head + `<div class="card pad stack"><p class="big-ok">✓</p><h2>You're registered with ${esc(REG.done)}</h2>
    <p>Your team rep now approves you. We've emailed you a copy, and you'll get another email the moment you're approved.</p>
    <p class="small muted">Until then you can't check in at the front desk.</p><a class="btn ghost" href="#home">Back to the league</a></div></section>`;
  if (!REG.team) return head + `<p class="muted">Your team rep has a sign-up link or a short team code, like <b>ALB-1A2B</b>.</p>
    <form class="card pad stack" id="reg-code">${field('rc', 'Team code', `<input class="sel" id="rc" value="${esc(REG.code)}" autocapitalize="characters" autocomplete="off" required placeholder="ABC-1234">`)}
    ${REG.err ? `<p class="callout pend">${esc(REG.err)}</p>` : ''}<button class="btn" type="submit">Continue</button></form>
    <p class="small muted">No team yet? <a href="#join">List yourself as a free agent</a> and team reps can invite you.</p></section>`;
  const t = REG.team;
  return head + `<div class="card pad team-band" style="--c1:${esc(t.color_primary || '#6b7280')};--c2:${esc(t.color_secondary || '#d1d5db')}">
      <span class="k">Registering with</span><b>${esc(t.name)}</b>${t.rep_name ? `<small class="muted">Team rep: ${esc(t.rep_name)}</small>` : ''}
      <button class="btn ghost sm" data-act="reg-change">Change team</button></div>
    ${t.open ? '' : `<p class="callout pend">This team isn't taking new players right now. Contact the team rep.</p>`}
    <form class="card pad stack" id="reg-form" novalidate>
      ${trap}
      ${field('rg-name', 'Full name', `<input class="sel" id="rg-name" autocomplete="name" required maxlength="80">`, 'First and last name, as on your waiver.')}
      ${field('rg-known', 'Known as (optional)', `<input class="sel" id="rg-known" maxlength="30" placeholder="e.g. Tata">`, 'Shown on the site instead of your first name.')}
      ${field('rg-email', 'Email', `<input class="sel" id="rg-email" type="email" autocomplete="email" required maxlength="120">`, 'Private. Used only for league emails.')}
      ${field('rg-phone', 'Phone (optional)', `<input class="sel" id="rg-phone" type="tel" autocomplete="tel" maxlength="20">`, 'Private. Only your team rep sees it.')}
      ${field('rg-pos', 'Position', `<select class="sel" id="rg-pos"><option value="">Choose…</option>${POS.map(p => `<option value="${p[0]}">${p[1]}</option>`).join('')}</select>`)}
      ${t.refund_terms ? `<div class="terms"><span class="k">${esc(t.name)} fee and refund terms</span><p>${esc(t.refund_terms)}</p>${check('rg-terms', 'I accept my team\'s fee and refund terms. Refunds are between me and my team, not the league.')}</div>`
        : `<p class="callout small">${esc(t.name)} hasn't published fee and refund terms yet. Ask your rep before you pay.</p>`}
      ${check('rg-conduct', `I accept the league's <a href="#policies" target="_blank">code of conduct</a>.`)}
      ${check('rg-waiver', `I have signed (or will sign) the <a href="${WAIVER}" target="_blank" rel="noopener">facility waiver</a>.`)}
      ${check('rg-public', 'Show my name and stats on the website', true)}
      ${check('rg-photo', 'KB Media may post match photos that include me')}
      ${check('rg-fa', 'If I leave or am removed, list me as a free agent so other teams can invite me', true)}
      ${REG.err ? `<p class="callout pend">${esc(REG.err)}</p>` : ''}
      <button class="btn block" type="submit" ${REG.busy || !t.open ? 'disabled' : ''}>${REG.busy ? 'Sending…' : 'Register'}</button>
    </form></section>`;
};
async function regLoad() {
  if (REG.team || !REG.code || REG.err) return;
  const r = await sb.rpc('register_context', {p_code: REG.code});
  if (r.error) REG.err = rpcErr(r.error); else REG.team = r.data;
  render(false);
}

/* ---------- Team portal (?c=TOKEN): roster approvals, removals with notice, results, free agents ---------- */
const capForm = V.captain;
let REP = {ctx: null, err: null, tab: 'roster', arm: null};
V.captain = () => {
  if (!TOKEN) return capForm();
  if (REP.err) return `<section class="sec"><h1>Team portal</h1><div class="callout pend">${esc(REP.err)}</div></section>`;
  if (!REP.ctx) return `<section class="sec"><h1>Team portal</h1>${empty('Loading your team…')}</section>`;
  const c = REP.ctx, t = c.team, roster = c.roster.filter(p => !p.placeholder);
  const wait = roster.filter(p => p.status === 'pending'), act = roster.filter(p => p.status === 'active'), gone = roster.filter(p => ['removed','left'].includes(p.status));
  const link = (c.site_url || SITE()) + '?join=' + t.join_code + '#register';
  const STAND = {warning: ['Warning', 'The league has issued your team a warning.'], final: ['Final warning', 'One more incident and the team is removed from the league.'], expelled: ['Removed', 'The team has been removed from the league.']};
  const tabs = [['roster', `Roster${wait.length ? ` · ${wait.length} waiting` : ''}`], ['results', 'Report a result'], ['agents', 'Free agents'], ['setup', 'Team settings']];
  let body = '';
  if (REP.tab === 'results') body = capForm().replace(/^<section class="sec"><h1>Captain form<\/h1>/, '<section class="sec">');
  else if (REP.tab === 'agents') body = `<section class="sec"><p class="muted">Players without a team who asked to be listed. Invite sends them your sign-up link; you still approve them.</p>
    ${c.free_agents.length ? `<div class="card">${c.free_agents.map(a => `<div class="adm-fx"><span><b>${esc(a.name)}</b> <span class="muted small">${esc(posName(a.position))}${a.note ? ' · ' + esc(a.note) : ''} · since ${fmtDay(new Date(a.since))}</span></span><button class="btn sm" data-act="rp-invite" data-v="${a.kind}|${a.id}">Invite</button></div>`).join('')}</div>` : empty('No free agents right now.')}</section>`;
  else if (REP.tab === 'setup') body = `<section class="sec"><h2>Fee and refund terms</h2><p class="small muted">Players must accept these before they can register. Write them once: what each player pays, by when, and if or when you refund.</p>
    <div class="card pad stack"><textarea class="sel" id="rp-terms" rows="4" maxlength="800" placeholder="e.g. $225 per player, paid to the rep before your 2nd game. Full refund before week 2, none after.">${esc(t.refund_terms || '')}</textarea>
    <div class="terms"><span class="k">Team rep responsibilities</span><ul class="ticks"><li>I pay the team's league fee in full before the season.</li><li>I approve only players who will play for my team, and remove players with an honest reason.</li><li>I report results promptly and keep my team to the league's code of conduct.</li><li>I handle my players' fees and refunds under the terms above.</li></ul>${check('rp-agree', 'I accept the team rep responsibilities.', !!t.rep_agreed_at)}</div>
    <button class="btn" data-act="rp-terms">Save</button></div></section>`;
  else body = `<section class="sec"><div class="card pad share-box"><span class="k">Your sign-up link</span><code>${esc(link)}</code>
      <div class="row"><button class="btn sm" data-act="copy" data-v="${esc(link)}">Copy link</button><a class="btn ghost sm" href="https://wa.me/?text=${encodeURIComponent(`Register for ${t.name} here: ${link}`)}" target="_blank" rel="noopener">Share on WhatsApp</a><span class="small muted">Team code <b>${esc(t.join_code)}</b></span></div></div></section>
    <section class="sec"><h2>Waiting for you (${wait.length})</h2>${wait.length ? `<div class="card">${wait.map(p => repRow(p, true)).join('')}</div>` : empty('Nobody waiting. Share your sign-up link to add players.')}</section>
    <section class="sec"><h2>Roster (${act.length}/${t.roster_limit})</h2>${act.length ? `<div class="card">${act.map(p => repRow(p, false)).join('')}</div>` : empty('No registered players yet.')}
      <p class="small muted">Removing a player emails them right away with the date, your reason and your refund terms. Removed players can't check in.</p></section>
    ${gone.length ? `<section class="sec"><h2>Removed</h2><div class="card">${gone.map(p => `<div class="adm-fx"><span class="muted">${esc(p.full_name || p.name)} · ${fmtDay(new Date(p.status_at))}</span></div>`).join('')}</div></section>` : ''}
    ${c.log.length ? `<section class="sec"><h2>Roster history</h2><ul class="log card">${c.log.slice(0, 12).map(l => `<li><b>${esc(l.player || l.reason || '')}</b> ${esc(l.action)}${l.reason && l.player ? ` <span class="muted">· "${esc(l.reason)}"</span>` : ''}<small>${when(l.at)}</small></li>`).join('')}</ul></section>` : ''}`;
  return `<section class="sec"><p class="k">Team portal · private link</p><div class="row" style="gap:12px">${crest(t.id, 'md')}<h1>${esc(t.name)}</h1></div>
    ${STAND[t.standing] ? `<p class="callout ${t.standing === 'warning' ? 'sample' : 'pend'}"><b>${STAND[t.standing][0]}.</b> ${STAND[t.standing][1]}</p>` : ''}
    ${!t.refund_terms || !t.rep_agreed_at ? `<p class="callout sample"><b>One step left:</b> add your team's fee and refund terms in <a href="#" data-act="rp-tab" data-v="setup">Team settings</a> so new players know them before they pay.</p>` : ''}
    <div class="chips">${tabs.map(([k, l]) => `<button class="chip ${REP.tab === k ? 'on' : ''}" data-act="rp-tab" data-v="${k}">${l}</button>`).join('')}</div></section>${body}`;
};
function repRow(p, waiting) {
  const armed = REP.arm === p.id;
  return `<div class="rp-row"><div class="rp-main"><b>${esc(p.full_name || p.name)}</b>${p.full_name && p.name !== p.full_name.split(' ')[0] ? ` <span class="muted">"${esc(p.name)}"</span>` : ''}
      <small class="muted">${[posName(p.position), p.email, p.phone, waiting ? 'signed up ' + fmtDay(new Date(p.registered_at)) : ''].filter(Boolean).map(esc).join(' · ')}</small></div>
    ${armed ? `<div class="rp-reason"><input class="sel" id="rp-why" maxlength="200" placeholder="Reason (the player gets a copy)"><button class="btn sm danger" data-act="rp-do" data-v="${waiting ? 'reject' : 'remove'}|${p.id}">${waiting ? 'Decline' : 'Remove'}</button><button class="btn ghost sm" data-act="rp-arm" data-v="">Cancel</button></div>`
      : `<div class="row">${waiting ? `<button class="btn sm" data-act="rp-do" data-v="approve|${p.id}">Approve</button>` : ''}<button class="btn ghost sm" data-act="rp-arm" data-v="${p.id}">${waiting ? 'Decline' : 'Remove'}</button></div>`}</div>`;
}
async function repLoad() {
  if (!TOKEN || REP.ctx || REP.err) return;
  const r = await sb.rpc('rep_context', {p_token: TOKEN});
  if (r.error) REP.err = /not valid|invalid input/i.test(r.error.message) ? 'This team link is not valid. Ask the league for a new one.' : rpcErr(r.error);
  else { REP.ctx = r.data; CAP.ctx = r.data.captain; }
  render(false);
}
async function repReload() { REP.ctx = null; await repLoad(); }

/* ---------- Front desk (?d=TOKEN): tonight's rosters, tap to check in, suspensions flagged ---------- */
let DESK = {ctx: null, err: null, q: '', fx: null, ov: null, incident: false};
function deskPlayers() { return DESK.ctx ? DESK.ctx.players : []; }
function deskState(f, p, out) {
  const ck = DESK.ctx.checkins.find(c => c.fixture === f.id && c.player === p.id);
  if (p.status !== 'active') return {k: 'no', label: p.status === 'pending' ? 'Not approved yet' : `Removed by team · ${fmtDay(new Date(p.at))}`};
  const ban = out.find(b => b.p === p.id);
  if (ban && !(ck && ck.result === 'override')) return {k: 'ban', label: ban.unpaid && !ban.left ? `Unpaid fine ${money(ban.fine.amount)}` : `Suspended · ${ban.why}${ban.left !== Infinity ? `, ${ban.left} game${ban.left === 1 ? '' : 's'} left` : ''}`, ck};
  return {k: ck ? (ck.result === 'override' ? 'over' : 'in') : 'ok', label: ck ? (ck.result === 'override' ? 'Let in by staff' : 'Checked in ' + new Date(ck.at).toLocaleTimeString('en-US', {hour: 'numeric', minute: '2-digit', timeZone: 'America/Vancouver'})) : 'Cleared to play', ck};
}
V.desk = () => {
  const head = `<section class="sec"><p class="k">Front desk · private link</p><h1>Check-in</h1>`;
  if (!DTOKEN) return head + empty('Open the front-desk link the league gave you.') + '</section>';
  if (DESK.err) return head + `<div class="callout pend">${esc(DESK.err)}</div></section>`;
  if (!DESK.ctx) return head + empty('Loading tonight\'s games…') + '</section>';
  const now = new Date(), next = FX.filter(f => f.date > now && f.status !== 'postponed').sort((a,b) => a.date - b.date)[0];
  const day = DESK.preview && next ? next.date : now, today = FX.filter(f => vKey(f.date) === vKey(day) && f.status !== 'postponed').sort((a,b) => a.date - b.date);
  if (!today.length) return head + empty(`No games today.${next ? ` Next: ${fmtDay(next.date)} at ${fmtTime(next.date)}.` : ''}`) + (next ? `<div class="row"><button class="btn" data-act="dk-print" data-v="next">Print ${fmtDay(next.date)}'s roster sheet</button><button class="btn ghost" data-act="dk-prev">Preview ${fmtDay(next.date)}'s check-in</button></div>` : '') + deskIncident(null) + '</section>';
  if (!today.find(f => f.id === DESK.fx)) DESK.fx = (today.find(f => f.date.getTime() + 100 * 6e4 > now) || today.at(-1)).id;
  const f = today.find(x => x.id === DESK.fx), q = DESK.q.trim().toLowerCase(), out = outFor(f);
  const side = t => { const list = deskPlayers().filter(p => p.team === t && (p.status === 'active' || q) && (!q || (p.full_name || p.name).toLowerCase().includes(q) || p.name.toLowerCase().includes(q)));
    const done = list.filter(p => { const s = deskState(f, p, out); return s.k === 'in' || s.k === 'over'; }).length;
    return `<div class="desk-col"><div class="desk-h">${crest(t)}<b>${tname(t)}</b><span class="tag">${done}/${list.filter(p => p.status === 'active').length} in</span></div>
      ${list.map(p => { const s = deskState(f, p, out); return `<div class="desk-p ${s.k}"><span><b>${esc(p.full_name || p.name)}</b>${p.full_name && p.name !== p.full_name.split(' ')[0] ? ` <span class="muted">"${esc(p.name)}"</span>` : ''}<small>${esc(s.label)}</small></span>
        ${s.k === 'ok' ? `<button class="btn sm" data-act="dk-in" data-v="${p.id}">Check in</button>`
        : s.k === 'in' || s.k === 'over' ? `<button class="btn ghost sm" data-act="dk-undo" data-v="${p.id}">Undo</button>`
        : s.k === 'ban' ? (DESK.ov === p.id ? `<span class="row"><input class="sel" id="dk-note" placeholder="Why let in?" maxlength="120"><button class="btn sm danger" data-act="dk-over" data-v="${p.id}">Let in</button></span>` : `<button class="btn ghost sm" data-act="dk-ovarm" data-v="${p.id}">Override</button>`)
        : '<span class="desk-x">Not cleared</span>'}</div>`; }).join('') || '<p class="pad muted small">No match.</p>'}</div>`; };
  return head + `<button class="btn block" data-act="dk-print" data-v="${DESK.preview ? 'next' : 'today'}">Print roster sheet</button><p class="muted">${fmtDay(day)} · ${esc(DESK.ctx.label)}${DESK.preview ? ' · <b>preview</b> <a href="#" data-act="dk-prev">back to today</a>' : ''}</p></section>
    <section class="sec"><div class="chips">${today.map(x => `<button class="chip ${x.id === f.id ? 'on' : ''}" data-act="dk-fx" data-v="${x.id}">${fmtTime(x.date)} · ${esc(T[x.home].short)} v ${esc(T[x.away].short)}</button>`).join('')}</div>
    <input class="sel" id="dk-q" type="search" placeholder="Search a name (also finds removed players)" value="${esc(DESK.q)}" autocomplete="off">
    <div class="desk-grid">${side(f.home)}${side(f.away)}</div>
    <p class="small muted">Green = approved and not suspended. Red = suspended or unpaid fine. Grey = not on the roster (not approved, or removed by the team). The screen decides, not the person at the desk.</p></section>
    ${deskIncident(f)}`;
};
function deskIncident(f) {
  if (!DESK.incident) return `<section class="sec"><button class="btn ghost block" data-act="dk-inc">Report an incident</button></section>`;
  const teams = f ? [f.home, f.away] : TIDS;
  return `<section class="sec"><h2>Report an incident</h2><p class="small muted">Private. Goes straight to the league, not to the teams.</p>
    <div class="card pad stack">${field('in-kind', 'What happened', `<select class="sel" id="in-kind"><option value="conduct">Misconduct / abuse</option><option value="threat">Threats or violence</option><option value="discrimination">Discrimination or slurs</option><option value="safety">Safety (facility, unregistered people)</option><option value="injury">Injury</option><option value="other">Other</option></select>`)}
    ${field('in-team', 'Team (optional)', `<select class="sel" id="in-team"><option value="">—</option>${teams.map(t => `<option value="${t}">${tname(t)}</option>`).join('')}</select>`)}
    ${field('in-player', 'Player (optional)', `<select class="sel" id="in-player"><option value="">—</option>${deskPlayers().filter(p => teams.includes(p.team) && !p.placeholder).map(p => `<option value="${p.id}">${esc(p.full_name || p.name)} (${esc(T[p.team] ? T[p.team].short : '')})</option>`).join('')}</select>`)}
    ${field('in-det', 'Details', `<textarea class="sel" id="in-det" rows="4" maxlength="4000" placeholder="What happened, when, who saw it."></textarea>`)}
    <div class="row"><button class="btn danger" data-act="dk-report" data-v="${f ? f.id : ''}">Send report</button><button class="btn ghost" data-act="dk-inc">Cancel</button></div></div></section>`;
}
/* Printable roster sheet: one page per game, every player with a tick box, banned and removed players marked. */
function printSheet(which) {
  const now = new Date(), next = FX.filter(f => f.date > now && f.status !== 'postponed').sort((a,b) => a.date - b.date)[0];
  const day = which === 'next' && next ? next.date : now;
  const games = FX.filter(f => vKey(f.date) === vKey(day) && f.status !== 'postponed').sort((a,b) => a.date - b.date);
  if (!games.length) { toast('No games to print for that day'); return; }
  const team = (f, t, out) => { const all = deskPlayers().filter(p => p.team === t);
    const rows = all.filter(p => p.status === 'active').sort((a,b) => (a.full_name || a.name).localeCompare(b.full_name || b.name)).map(p => {
      const ban = out.find(b => b.p === p.id);
      const note = ban ? (ban.unpaid && !ban.left ? `NOT CLEARED – unpaid fine ${money(ban.fine.amount)}` : `SUSPENDED – ${ban.why}${ban.left !== Infinity ? `, ${ban.left} game${ban.left === 1 ? '' : 's'} left` : ''}`) : '';
      return `<tr class="${ban ? 'x' : ''}"><td class="box">${ban ? '✕' : ''}</td><td>${esc(p.full_name || p.name)}${p.full_name && p.name !== p.full_name.split(' ')[0] ? ` <i>"${esc(p.name)}"</i>` : ''}</td><td>${esc(note)}</td></tr>`; }).join('');
    const gone = all.filter(p => p.status !== 'active');
    return `<div class="ps-team"><h3>${esc(T[t].name)}</h3><table><thead><tr><th class="box">In</th><th>Player</th><th>Status</th></tr></thead><tbody>${rows || '<tr><td></td><td>No registered players</td><td></td></tr>'}
      ${Array.from({length: 3}, () => '<tr class="blank"><td class="box"></td><td></td><td></td></tr>').join('')}</tbody></table>
      ${gone.length ? `<p class="ps-gone"><b>Not cleared to play:</b> ${gone.map(p => `${esc(p.full_name || p.name)} (${p.status === 'pending' ? 'not approved yet' : 'removed by team ' + fmtDay(new Date(p.at))})`).join('; ')}</p>` : ''}</div>`; };
  const pages = games.map(f => { const out = outFor(f);
    return `<section class="ps-page"><header><b>${esc(LEAGUE.name)}</b><span>Front desk roster sheet</span></header>
      <h2>${esc(T[f.home].name)} v ${esc(T[f.away].name)}</h2><p class="ps-meta">${fmtDay(f.date)} · ${fmtTime(f.date)} kickoff${f.week ? ' · Week ' + f.week : ''} · Printed ${fmtDay(now)} ${fmtTime(now)}</p>
      <div class="ps-cols">${team(f, f.home, out)}${team(f, f.away, out)}</div>
      <p class="ps-foot">Only tick players who are listed and not marked. Anyone not on this sheet checks with their team rep. Blank lines: write in late approvals and initial them.</p></section>`; }).join('');
  let el = document.getElementById('print-sheet'); if (!el) { el = document.createElement('div'); el.id = 'print-sheet'; document.body.appendChild(el); }
  el.innerHTML = pages; setTimeout(() => window.print(), 50);
}
async function deskLoad(force) {
  if (!DTOKEN || (DESK.ctx && !force) || DESK.err) return;
  const r = await sb.rpc('desk_context', {p_token: DTOKEN});
  if (r.error) DESK.err = /not valid|invalid input/i.test(r.error.message) ? 'This staff link is not valid. Ask the league for a new one.' : rpcErr(r.error);
  else DESK.ctx = r.data;
  render(false);
}

/* ---------- Rules, contact, join ---------- */
V.policies = () => { const pol = (LEAGUE && LEAGUE.policies) || [];
  return `<section class="sec"><p class="k">${esc(LEAGUE.name)}</p><h1>Rules & policies</h1><p class="muted">How registration, rosters, fees, conduct and check-in work. Set by the league.</p></section>
  <section class="sec pol">${pol.map((p, i) => `<details class="card" ${i < 2 ? 'open' : ''}><summary><span class="pol-n">${String(i + 1).padStart(2, '0')}</span>${esc(p.title)}</summary><p>${esc(p.body)}</p></details>`).join('') || empty('The league is finalising its rules.')}</section>
  <section class="sec"><div class="row"><a class="btn" href="#register">Register for a team</a><a class="btn ghost" href="#contact">Contact the league</a></div></section>`; };
let CONTACT = {done: false, err: '', busy: false};
V.contact = () => CONTACT.done ? `<section class="sec"><h1>Message sent</h1><div class="card pad stack"><p>The league has your message and will reply by email. We've sent you a copy.</p><a class="btn ghost" href="#home">Back to the league</a></div></section>`
  : `<section class="sec"><h1>Contact the league</h1><p class="muted">For registration, roster, conduct or website questions. Team money and refunds are handled by your team rep.</p>
  <form class="card pad stack" id="contact-form">${trap}
    ${field('ct-name', 'Your name', `<input class="sel" id="ct-name" required maxlength="80" autocomplete="name">`)}
    ${field('ct-email', 'Email', `<input class="sel" id="ct-email" type="email" required maxlength="120" autocomplete="email">`)}
    ${field('ct-team', 'Your team (optional)', `<select class="sel" id="ct-team"><option value="">—</option>${TIDS.map(t => `<option value="${t}">${tname(t)}</option>`).join('')}</select>`)}
    ${field('ct-topic', 'Topic', `<select class="sel" id="ct-topic"><option value="registration">Registration</option><option value="roster">Roster change</option><option value="conduct">Conduct or safety</option><option value="refund">Fees or refunds</option><option value="website">Website</option><option value="other">Other</option></select>`)}
    ${field('ct-body', 'Message', `<textarea class="sel" id="ct-body" rows="5" maxlength="3000" required></textarea>`)}
    ${CONTACT.err ? `<p class="callout pend">${esc(CONTACT.err)}</p>` : ''}<button class="btn" type="submit" ${CONTACT.busy ? 'disabled' : ''}>${CONTACT.busy ? 'Sending…' : 'Send'}</button></form></section>`;
let JN = {kind: 'free_agent', done: '', err: '', busy: false};
V.join = () => JN.done ? `<section class="sec"><h1>You're on the list</h1><div class="card pad stack"><p>${esc(JN.done)}</p><a class="btn ghost" href="#home">Back to the league</a></div></section>`
  : `<section class="sec"><p class="k">No team? New team?</p><h1>Get in the game</h1>
  <div class="chips">${[['free_agent','I need a team'],['new_team','I have a team for next season'],['next_season','Tell me about next season']].map(([k, l]) => `<button class="chip ${JN.kind === k ? 'on' : ''}" data-act="jn-kind" data-v="${k}">${l}</button>`).join('')}</div>
  <p class="muted">${JN.kind === 'free_agent' ? 'Team reps see your first name, position and note, and can invite you. Your email stays private.' : JN.kind === 'new_team' ? 'Leave your team\'s details and the league will contact you before registration opens.' : 'We\'ll email you when registration opens.'}</p>
  <form class="card pad stack" id="join-form">${trap}
    ${field('jn-name', JN.kind === 'new_team' ? 'Contact name' : 'Your name', `<input class="sel" id="jn-name" required maxlength="80" autocomplete="name">`)}
    ${field('jn-email', 'Email', `<input class="sel" id="jn-email" type="email" required maxlength="120" autocomplete="email">`)}
    ${field('jn-phone', 'Phone (optional)', `<input class="sel" id="jn-phone" type="tel" maxlength="20" autocomplete="tel">`)}
    ${JN.kind === 'new_team' ? field('jn-team', 'Team name', `<input class="sel" id="jn-team" maxlength="60">`) + field('jn-count', 'Players so far', `<input class="sel" id="jn-count" type="number" min="1" max="30" inputmode="numeric">`)
      : field('jn-pos', 'Position', `<select class="sel" id="jn-pos"><option value="">Any</option>${POS.map(p => `<option value="${p[0]}">${p[1]}</option>`).join('')}</select>`)}
    ${field('jn-note', 'Note (optional)', `<input class="sel" id="jn-note" maxlength="200" placeholder="${JN.kind === 'free_agent' ? 'e.g. can play Wed or Sat, played in KMSL' : ''}">`)}
    ${JN.err ? `<p class="callout pend">${esc(JN.err)}</p>` : ''}<button class="btn" type="submit" ${JN.busy ? 'disabled' : ''}>${JN.busy ? 'Sending…' : 'Send'}</button></form></section>`;

/* ---------- More page: add the new entry points ---------- */
const moreBase = V.more;
V.more = () => moreBase().replace('<div class="more">', `<div class="more">
  <a class="card hi" href="#register"><b>Register</b><span>Join your team with its sign-up link</span></a>
  <a class="card" href="#join"><b>Free agents</b><span>No team? Get invited</span></a>
  <a class="card" href="#policies"><b>Rules & policies</b><span>Registration, fees, conduct</span></a>
  <a class="card" href="#contact"><b>Contact the league</b><span>Questions go straight to the league</span></a>`);

/* ---------- Admin: league operations ---------- */
let OPS = null;
async function opsLoad() {
  if (!ADM.isAdmin) return;
  const s = SEASON.id;
  const [pend, log, inc, msg, intr, out, staff, act] = await Promise.all([
    sb.from('players').select('id, full_name, display_name, email, team_id, status_at').eq('status', 'pending').order('status_at'),
    sb.from('roster_changes').select('*').order('created_at', {ascending: false}).limit(25),
    sb.from('incidents').select('*').eq('season_id', s).order('created_at', {ascending: false}).limit(50),
    sb.from('messages').select('*').eq('season_id', s).order('created_at', {ascending: false}).limit(50),
    sb.from('interest').select('*').eq('season_id', s).order('created_at', {ascending: false}).limit(100),
    sb.from('outbox').select('id, to_email, subject, status, error, created_at').order('created_at', {ascending: false}).limit(40),
    sb.from('staff_tokens').select('*').eq('season_id', s).order('created_at'),
    sb.from('admin_log').select('id, at, actor, tbl, action, summary').order('at', {ascending: false}).limit(100)
  ]);
  const tm = await sb.from('teams').select('id, standing, standing_note, refund_terms, rep_agreed_at, join_code').eq('season_id', s);
  OPS = {pend: pend.data || [], log: log.data || [], inc: inc.data || [], msg: msg.data || [], intr: intr.data || [], out: out.data || [], staff: staff.data || [], act: act.error ? null : act.data || [], teams: Object.fromEntries((tm.data || []).map(x => [x.id, x])), names: ADM.names};
  const all = await sb.from('players').select('id, display_name, full_name').in('team_id', TIDS); (all.data || []).forEach(p => OPS.names[p.id] = p.full_name || p.display_name);
  render(false);
}
function opsHTML() {
  if (!OPS) return `<section class="sec"><h2>League operations</h2>${empty('Loading…')}</section>`;
  const o = OPS, base = SITE(), cnt = k => o.out.filter(x => x.status === k).length;
  const openInc = o.inc.filter(x => x.status === 'open'), openMsg = o.msg.filter(x => x.status === 'open');
  const STANDS = [['good','Good standing'],['warning','Warning'],['final','Final warning'],['expelled','Removed']];
  return `<section class="sec ops"><h2>League operations</h2>
    <div class="kpis"><div class="card kpi"><b>${o.pend.length}</b><span>players waiting for reps</span></div><div class="card kpi ${openInc.length ? 'hot' : ''}"><b>${openInc.length}</b><span>open incident reports</span></div>
      <div class="card kpi"><b>${openMsg.length}</b><span>open messages</span></div><div class="card kpi"><b>${o.intr.filter(x => x.status === 'open').length}</b><span>free agents & new teams</span></div></div></section>
  ${openInc.length ? `<section class="sec"><h3>Incident reports (private)</h3>${openInc.map(x => `<div class="card pad stack"><p class="small muted">${when(x.created_at)} · ${esc(x.kind)} ${x.team_id ? '· ' + tname(x.team_id) : ''} ${x.player_id ? '· ' + esc(o.names[x.player_id] || '') : ''}</p><p>${esc(x.details)}</p><div class="row"><button class="btn sm" data-act="op-set" data-v="incidents|${x.id}|reviewed">Mark reviewed</button><button class="btn ghost sm" data-act="op-set" data-v="incidents|${x.id}|closed">Close</button></div></div>`).join('')}</section>` : ''}
  ${openMsg.length ? `<section class="sec"><h3>Messages</h3>${openMsg.map(x => `<div class="card pad stack"><p class="small muted">${when(x.created_at)} · ${esc(x.topic)} · ${esc(x.name)} &lt;${esc(x.email)}&gt;${x.team_id ? ' · ' + tname(x.team_id) : ''}</p><p>${esc(x.body)}</p><div class="row"><a class="btn sm" href="mailto:${esc(x.email)}">Reply by email</a><button class="btn ghost sm" data-act="op-set" data-v="messages|${x.id}|closed">Done</button></div></div>`).join('')}</section>` : ''}
  <section class="sec"><h3>Team standing</h3><p class="small muted">Reps see a warning banner in their portal. Only you see the note.</p><div class="card">${TIDS.map(t => { const x = o.teams[t] || {}; return `<div class="adm-fx stand"><span class="row" style="gap:8px;min-width:0">${crest(t)}<b>${tname(t)}</b>${x.refund_terms && x.rep_agreed_at ? '' : '<span class="tag sample">No terms yet</span>'}</span>
      <select class="sel" data-act="op-stand" data-v="${t}" aria-label="Standing">${STANDS.map(([k, l]) => `<option value="${k}" ${x.standing === k ? 'selected' : ''}>${l}</option>`).join('')}</select></div>`; }).join('')}</div></section>
  ${o.pend.length ? `<section class="sec"><h3>Waiting for rep approval</h3><div class="card">${o.pend.map(p => `<div class="adm-fx"><span><b>${esc(p.full_name || p.display_name)}</b> <span class="muted small">${tname(p.team_id)} · since ${fmtDay(new Date(p.status_at))}</span></span></div>`).join('')}</div></section>` : ''}
  <section class="sec"><h3>Roster changes</h3>${o.log.length ? `<ul class="log card">${o.log.map(l => `<li><b>${esc(o.names[l.player_id] || l.reason || '')}</b> ${esc(l.action)} · ${tname(l.team_id)} <span class="muted">by ${esc(l.by_role)}</span>${l.reason && l.player_id ? ` <span class="muted">· "${esc(l.reason)}"</span>` : ''}<small>${when(l.created_at)}</small></li>`).join('')}</ul>` : empty('No changes yet.')}</section>
  <section class="sec"><h3>Free agents & next season</h3>${o.intr.length ? `<div class="card">${o.intr.map(x => `<div class="adm-fx"><span><b>${esc(x.name)}</b> <span class="muted small">${esc(x.kind.replace('_', ' '))}${x.team_name ? ' · ' + esc(x.team_name) : ''}${x.position ? ' · ' + esc(posName(x.position)) : ''} · ${esc(x.email)}</span></span>${x.status === 'open' ? `<button class="btn ghost sm" data-act="op-set" data-v="interest|${x.id}|placed">Placed</button>` : `<span class="tag">${esc(x.status)}</span>`}</div>`).join('')}</div>` : empty('Nobody yet. Share the Free agents page.')}</section>
  <section class="sec"><h3>Staff links</h3><p class="small muted">Front desk: tonight's check-in. Referees: same screen, used to report incidents. Keep these private.</p><div class="card">${o.staff.map(s => `<div class="adm-fx"><span><b>${esc(s.label)}</b> <span class="muted small">${s.active ? '' : 'disabled'}</span></span><button class="btn ghost sm" data-act="copy" data-v="${base}?d=${s.token}#desk">Copy link</button><button class="btn ghost sm" data-act="op-staff" data-v="${s.id}">${s.active ? 'Disable' : 'Enable'}</button></div>`).join('')}</div></section>
  <section class="sec"><h3>Team sign-up links</h3><div class="card">${TIDS.map(t => { const x = o.teams[t] || {}; const l = `${base}?join=${x.join_code}#register`; return `<div class="adm-fx"><span class="row" style="gap:8px">${crest(t)}<b>${tname(t)}</b> <span class="muted small">${esc(x.join_code || '')}</span></span><button class="btn ghost sm" data-act="copy" data-v="${l}">Copy link</button></div>`; }).join('')}</div></section>
  <section class="sec"><h3>Emails</h3><p class="small muted">${cnt('sent')} sent · ${cnt('pending')} waiting · ${cnt('failed')} failed (last 40). Emails send automatically.</p>
    ${cnt('pending') ? `<button class="btn ghost sm" data-act="op-mail">Send waiting emails now</button>` : ''}
    ${o.out.length ? `<ul class="log card">${o.out.slice(0, 12).map(m => `<li><b>${esc(m.subject)}</b> <span class="muted">to ${esc(m.to_email)}</span> <span class="tag ${m.status === 'sent' ? 'final' : m.status === 'failed' ? 'loss' : 'pend'}">${m.status}</span>${m.error ? `<small class="muted">${esc(m.error.slice(0, 120))}</small>` : ''}<small>${when(m.created_at)}</small></li>`).join('')}</ul>` : ''}</section>
  ${activityHTML(o)}`;
}
let ACT_WHO = '';
function activityHTML(o) {
  if (!o.act) return '';
  const who = [...new Set(o.act.map(a => a.actor))].sort(), rows = o.act.filter(a => !ACT_WHO || a.actor === ACT_WHO);
  return `<section class="sec"><h3>Activity</h3><p class="small muted">Every change to results, cards, bans, fines, news, rosters and staff links, and who made it (latest 100).</p>
    <select class="sel" data-act="op-actor" aria-label="Filter by who"><option value="">Everyone</option>${who.map(w => `<option ${w === ACT_WHO ? 'selected' : ''}>${esc(w)}</option>`).join('')}</select>
    ${rows.length ? `<ul class="log card">${rows.map(a => `<li><b>${esc(a.actor)}</b> ${esc(a.action)} ${esc(a.tbl.replace('_', ' '))} <span class="muted">· ${esc(a.summary || '')}</span><small>${when(a.at)}</small></li>`).join('')}</ul>` : empty('Nothing yet.')}</section>`;
}
const adminBase = V.admin;
V.admin = () => { const h = adminBase(); return ADM.isAdmin ? h.replace('<section class="sec"><h2>Waiting for approval', opsHTML() + '<section class="sec"><h2>Waiting for approval') : h; };

/* ---------- wiring ---------- */
Object.assign(AFTER, {
  register: regLoad,
  desk: () => deskLoad(false),
  captain: () => { capLoad(); repLoad(); },
  admin: () => { if (!ADM.loaded) admLoad().then(opsLoad); else if (ADM.isAdmin && !OPS) opsLoad(); }
});
const actBase = act;
act = async function (a, v, el) {
  if (a === 'reg-change') { REG = {code: '', team: null, err: '', done: null, busy: false}; history.replaceState(null, '', location.pathname + '#register'); render(false); return; }
  if (a === 'rp-tab') { REP.tab = v; render(false); return; }
  if (a === 'rp-arm') { REP.arm = v || null; render(false); if (v) setTimeout(() => $('#rp-why') && $('#rp-why').focus(), 0); return; }
  if (a === 'rp-do') { const [kind, id] = v.split('|'), why = kind === 'approve' ? null : ($('#rp-why') || {}).value;
    el.disabled = true; const r = await sb.rpc('rep_update_player', {p_token: TOKEN, p_player: id, p_action: kind, p_reason: why || null});
    if (r.error) { toast(rpcErr(r.error)); el.disabled = false; return; }
    toast(kind === 'approve' ? 'Approved. The player has been emailed.' : kind === 'remove' ? 'Removed. The player has been emailed.' : 'Declined. The player has been emailed.');
    REP.arm = null; await repReload(); if (kind !== 'reject') await load(); render(false); return; }
  if (a === 'rp-terms') { const r = await sb.rpc('rep_save_terms', {p_token: TOKEN, p_terms: $('#rp-terms').value, p_agree: $('#rp-agree').checked});
    if (r.error) { toast(rpcErr(r.error)); return; } toast('Saved. New players will see your terms.'); REP.tab = 'roster'; await repReload(); return; }
  if (a === 'rp-invite') { const [kind, id] = v.split('|'); el.disabled = true; const r = await sb.rpc('rep_invite', {p_token: TOKEN, p_kind: kind, p_id: id});
    if (r.error) { toast(rpcErr(r.error)); el.disabled = false; return; } el.textContent = 'Invited'; toast('Invite sent'); return; }
  if (a === 'dk-fx') { DESK.fx = v; DESK.ov = null; render(false); return; }
  if (a === 'dk-ovarm') { DESK.ov = v; render(false); return; }
  if (a === 'dk-print') { if (!DESK.ctx) { toast('Still loading, try again'); return; } printSheet(v); return; }
  if (a === 'dk-prev') { DESK.preview = !DESK.preview; DESK.fx = null; render(false); return; }
  if (a === 'dk-inc') { DESK.incident = !DESK.incident; render(false); return; }
  if (a === 'dk-in' || a === 'dk-over' || a === 'dk-undo') { el.disabled = true;
    const note = a === 'dk-over' ? ($('#dk-note') || {}).value : null;
    if (a === 'dk-over' && !(note && note.trim().length > 2)) { toast('Write why you let them in'); el.disabled = false; return; }
    const r = a === 'dk-undo' ? await sb.rpc('desk_undo', {p_token: DTOKEN, p_fixture: DESK.fx, p_player: v})
      : await sb.rpc('desk_checkin', {p_token: DTOKEN, p_fixture: DESK.fx, p_player: v, p_result: a === 'dk-over' ? 'override' : 'in', p_note: note});
    if (r.error) { toast(rpcErr(r.error)); el.disabled = false; return; } DESK.ov = null; await deskLoad(true); return; }
  if (a === 'dk-report') { const r = await sb.rpc('report_incident', {p_token: DTOKEN, p_fixture: v || null, p_team: $('#in-team').value || null, p_player: $('#in-player').value || null, p_kind: $('#in-kind').value, p_details: $('#in-det').value});
    if (r.error) { toast(rpcErr(r.error)); return; } DESK.incident = false; toast('Report sent to the league'); render(false); return; }
  if (a === 'jn-kind') { JN.kind = v; JN.err = ''; render(false); return; }
  if (a === 'op-set') { const [tb, id, st] = v.split('|'); const r = await sb.from(tb).update({status: st}).eq('id', id); if (r.error) { toast(r.error.message); return; } toast('Updated'); await opsLoad(); return; }
  if (a === 'op-staff') { const s = OPS.staff.find(x => x.id === v); const r = await sb.from('staff_tokens').update({active: !s.active}).eq('id', v); if (r.error) { toast(r.error.message); return; } await opsLoad(); return; }
  if (a === 'op-mail') { el.disabled = true; const r = await sb.functions.invoke('send-email', {body: {}}); toast(r.error ? 'Could not reach the email service' : r.data && r.data.ok ? `Sent ${r.data.sent}` : (r.data && r.data.reason) || 'Done'); await opsLoad(); return; }
  return actBase(a, v, el);
};
document.addEventListener('change', async e => {
  const el = e.target;
  if (el.dataset.act === 'op-actor') { ACT_WHO = el.value; render(false); return; }
  if (el.dataset.act === 'op-stand') { const r = await sb.from('teams').update({standing: el.value}).eq('id', el.dataset.v); toast(r.error ? r.error.message : 'Standing updated'); if (!r.error) opsLoad(); }
});
document.addEventListener('input', e => { if (e.target.id === 'dk-q') { DESK.q = e.target.value; const pos = e.target.selectionStart; render(false); const q = $('#dk-q'); if (q) { q.focus(); q.setSelectionRange(pos, pos); } } });
document.addEventListener('submit', async e => {
  const id = e.target.id; if (!['reg-code', 'reg-form', 'contact-form', 'join-form'].includes(id)) return;
  e.preventDefault(); const hp = ($('#hp-website') || {}).value || '';
  if (id === 'reg-code') { REG.code = $('#rc').value.trim().toUpperCase(); REG.err = ''; REG.team = null; await regLoad(); return; }
  if (id === 'reg-form') { REG.busy = true; REG.err = ''; render(false);
    const g = s => ($(s) || {}).value || '', c = s => !!($(s) || {}).checked;
    const r = await sb.rpc('register_player', {p_code: REG.code, p_name: g('#rg-name'), p_known_as: g('#rg-known'), p_email: g('#rg-email'), p_phone: g('#rg-phone'), p_position: g('#rg-pos'),
      p_public_ok: c('#rg-public'), p_photo_ok: c('#rg-photo'), p_free_agent_ok: c('#rg-fa'), p_conduct: c('#rg-conduct'), p_terms: c('#rg-terms'), p_waiver: c('#rg-waiver'), p_trap: hp});
    REG.busy = false; if (r.error) REG.err = rpcErr(r.error); else REG.done = REG.team.name; render(true); return; }
  if (id === 'contact-form') { CONTACT.busy = true; CONTACT.err = ''; render(false);
    const r = await sb.rpc('contact_league', {p_name: $('#ct-name').value, p_email: $('#ct-email').value, p_team: $('#ct-team').value || null, p_topic: $('#ct-topic').value, p_body: $('#ct-body').value, p_trap: hp});
    CONTACT.busy = false; if (r.error) CONTACT.err = rpcErr(r.error); else CONTACT.done = true; render(true); return; }
  if (id === 'join-form') { JN.busy = true; JN.err = ''; const g = s => ($(s) || {}).value || '';
    const r = await sb.rpc('join_interest', {p_kind: JN.kind, p_name: g('#jn-name'), p_email: g('#jn-email'), p_phone: g('#jn-phone'), p_position: g('#jn-pos'), p_team_name: g('#jn-team'), p_count: parseInt(g('#jn-count'), 10) || null, p_note: g('#jn-note'), p_trap: hp});
    JN.busy = false; if (r.error) { JN.err = rpcErr(r.error); render(false); } else { JN.done = JN.kind === 'free_agent' ? 'You\'re listed as a free agent. Team reps can now invite you, and we\'ve emailed you a copy.' : 'Thanks! The league has your details and will be in touch.'; render(true); } }
});
// Desk refreshes check-ins every 30 seconds so two staff phones stay in sync.
setInterval(() => { if (DTOKEN && location.hash === '#desk' && !document.hidden && !(document.activeElement && /INPUT|TEXTAREA/.test(document.activeElement.tagName))) deskLoad(true); }, 3e4);
