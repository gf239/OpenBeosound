// The stereo pair: pairing notice, the pair window and its 2 Hz link monitor.
'use strict';

// ---------- pairing notice: a window like every other region (title bar with minimise and close); present only while it has something to say ----------
let bannerKind = null, bannerHtml = null;
function standaloneOnline(){ return [...speakers.values()].filter(s => s.online && s.loaded && !s.via && s.assoc && s.assoc.type==='standalone'); }
// LAN cards still being checked or loaded, as after Reset or for a new card: whether they can be paired is not known yet.
function notLoadedYet(){ return [...speakers.values()].filter(s => !s.via && s.online!==false && !s.loaded); }
function suggestPairing(){
  const w = $('#banner'), body = $('#bannerbody'); const paired = [...speakers.values()].find(s => s.online && s.assoc && s.assoc.type!=='standalone' && !s.isSecondary());
  const show = (kind, title, meta, sum, html) => {
    if(kind!==bannerKind){ bannerKind = kind; w.dataset.kind = kind; $('.win-title', w).textContent = title; w.classList.toggle('suggest', kind==='suggest');
      if(w.dataset.state==='closed') setWin('banner', 'open', { user:false }); }   // a different kind of notice is new information: a hidden window comes back
    setF(w, 'banner.meta', meta); setF(w, 'banner.sum', sum);
    // A rebuild gives a button's focus to the same button of the new body or, when a notice of the other kind has none, to its title.
    if(html!==bannerHtml){ const had = focusedAt(body, ['data-b']); bannerHtml = html; body.innerHTML = html; focusBack(body, had, $('.win-title', w)); }   // no rebuild while nothing changed: a hovered or half-clicked button stays put
    if(w.dataset.present!=='1'){ w.dataset.present = '1'; dockRender(); }
  };
  // paired-state fallback: only while the Stereo pair window is absent (the seconds between association and speakerlink/status reporting a primary, or a stale status)
  if(paired && !pair.primary){ const a = paired.assoc;
    show('paired', 'Stereo pair', a.name||'', `${a.name||''} · ${paired.name} = ${a.primary?.channel||'?'} primary · serial ${a.secondary?.serialNumber||'?'} = ${a.secondary?.channel||'?'}`,
      `<span>Stereo pair <b>${esc(a.name||'')}</b>: <b>${esc(paired.name)}</b> is the ${esc(a.primary?.channel||'?')} primary, secondary serial ${esc(a.secondary?.serialNumber||'?')} plays ${esc(a.secondary?.channel||'?')}.</span><button class="sm ghost" data-b="swap">Swap L/R</button><button class="sm danger" data-b="unpair">Unpair</button>`);
    $('[data-b="unpair"]', body).onclick = () => { if(confirm('Unpair the two speakers?')) paired.unpair(); };
    $('[data-b="swap"]', body).onclick = () => swapPair(paired); return; }
  const cands = standaloneOnline();
  if(cands.length >= 2){
    show('suggest', 'Pairing suggestion', `${cands.length} standalone online`, `${cands.length} standalone speakers online: ${cands.map(s => s.name).join(', ')} — set up a stereo pair?`,
      `<span><b>${cands.length} standalone speakers</b> online: ${cands.map(s => esc(s.name)).join(', ')}. ${cands.length===2? 'Set them up' : 'Set two of them up'} as a stereo pair?</span><button class="sm" data-b="go">Pair speakers…</button><button class="sm ghost" data-b="no" data-tip="Hides this notice. It waits in the Hidden strip of the header.">Not now</button>`);
    $('[data-b="go"]', body).onclick = () => openWizard(); $('[data-b="no"]', body).onclick = () => { setWin('banner', 'closed'); $('#dock [data-dock="banner"]')?.focus(); }; return; }   // Not now, as the notice's ×: its chip in the Hidden strip takes the focus
  if(w.dataset.present!=='0'){ const had = document.activeElement?.closest?.('.win')===w; w.dataset.present = '0'; dockRender(); if(had) focusAway(); }   // withdrawn with the focus in it: Setup's title, or Setup's chip while Setup is hidden, takes the focus
  // While a LAN card is still being checked or loaded, does not answer or has no known association, the notice is withdrawn but not
  // forgotten: when it comes back as the same kind, it is not new, so one the user hid stays hidden.
  if(![...speakers.values()].some(s => !s.via && !(s.online && s.loaded && s.assoc))){ bannerKind = null; bannerHtml = null; }
}
async function swapPair(primary){
  const a = primary.assoc; if(!a || a.type==='standalone') return;
  const sec = [...speakers.values()].find(s => s.via && String(s.serial)===String(a.secondary?.serialNumber));
  if(!sec){ alert('Secondary card not found yet — wait a few seconds and try again.'); return; }
  if(!confirm(`Swap channels: ${primary.name} becomes ${a.secondary.channel}, ${sec.name} becomes ${a.primary.channel}?`)) return;
  const body = { type:'stereo', name:a.name||'Beolab 8', primary:{ channel:a.secondary.channel, name:cap(a.secondary.channel) }, secondary:{ channel:a.primary.channel, serialNumber:a.secondary.serialNumber } };
  pair.swapNote = null;
  const ok = await primary.apply({ key:'pair', label:'swap channels', method:'POST', path:'speakerlink/association', body, okText:'applied', expected:{ p:body.primary.channel, s:body.secondary.channel }, verifyMs:[2000,5000,10000,20000],
    read: async () => { const x = primary.assoc = await primary.readAssoc(); return { p:x.primary?.channel, s:x.secondary?.channel }; } });
  // The swap changes channels only. A speaker still called “… Left” that now plays right is said out loud; renaming stays the user's
  // step, in the card (see the friendlyname caution in docs/mozart-api.md).
  if(ok){ const wrong = [[primary, body.primary.channel], [sec, body.secondary.channel]].filter(([s, ch]) => { const m = /\b(left|right)\s*$/i.exec(s.name||''); return m && m[1].toLowerCase()!==ch; });
    if(wrong.length){ pair.swapNote = `names unchanged: ${wrong.map(([s, ch]) => `“${s.name}” now plays the ${ch} channel`).join(', ')} — rename ${wrong.length > 1? 'them in their cards' : 'it in its card'}`;
      log(`${primary.name}: swap — ${pair.swapNote}`, 'w'); pairEvent(pair.swapNote, 'w'); primary.st('pair', 'ok', `swapped ${hms()} · names unchanged`, pair.swapNote); primary.lastChange(`swap channels: applied ${hms()} · ${pair.swapNote}`); } }
  setTimeout(refreshAll, 3000); return ok;
}
const cap = s => s? s[0].toUpperCase()+s.slice(1) : s;

// ---------- stereo pair panel: the pair as one object, link analytics at 2 Hz ----------
const TICK_MS = 500, SLOW_EVERY = 10;   // fast tick 500 ms; network, state, association and Beolink settings every 10th tick (5 s)
const WINDOW_S = 120;   // the monitor keeps, charts and summarises the last two minutes, however often it got to sample
const FAIR_DBM = -67, FAIR_TXF = 3;   // a weaker signal, or more failed transmissions a second, costs the link its "good" (linkQuality)
// hist[k]: the samples of one measurement; at[k]: when each was taken (ms); since: when this pair's monitoring began; now: the last tick.
const pair = { primary:null, secondary:null, key:null, hist:{ rssiS:[], rttP:[], rttS:[], txfS:[], thrS:[] }, at:{ rssiS:[], rttP:[], rttS:[], txfS:[], thrS:[] }, since:null, now:0, last:{}, events:[], tick:0, lastQ:null, lastHealth:null, lastClock:null, tickMs:0, started:null, samples:0, qClsCur:null, forceSparks:false, eventsDirty:false, modesKey:null };
// Restored only if it has the expected shape and belongs to the same pair; anything else is dropped.
try { const saved = JSON.parse(sessionStorage.getItem('openbeosound.pair')||'null');
  if(saved && typeof saved==='object'){ for(const k of Object.keys(pair.hist)){ const v = saved.hist?.[k], t = saved.at?.[k]; if(Array.isArray(v) && Array.isArray(t) && v.length===t.length && v.every(Number.isFinite) && t.every(Number.isFinite)){ pair.hist[k] = v; pair.at[k] = t; } }
    pair.since = Number.isFinite(saved.since) && Object.values(pair.at).some(t => t.length)? saved.since : null;
    pair.events = Array.isArray(saved.events)? saved.events.filter(e => e && typeof e.text==='string').slice(0,120) : []; pair.samples = +saved.samples || 0; pair.savedKey = typeof saved.key==='string'? saved.key : null; } } catch {}
function resetPairHistory(){ for(const k of Object.keys(pair.hist)){ pair.hist[k] = []; pair.at[k] = []; } pair.since = null; pair.last = {}; pair.events = []; pair.samples = 0; pair.lastQ = pair.lastHealth = pair.lastClock = null; pair.eventsDirty = true; }
function savePair(){ try { sessionStorage.setItem('openbeosound.pair', JSON.stringify({ key: pair.key, hist: pair.hist, at: pair.at, since: pair.since, events: pair.events.slice(0,120), samples: pair.samples })); } catch {} }
function pairEvent(text, cls=''){ pair.events.unshift({ t: hms(), text, cls }); pair.events.length = Math.min(pair.events.length, 120); pair.eventsDirty = true; }
function findPair(){
  const prim = [...speakers.values()].find(s => !s.via && s.online && s.assoc && s.assoc.type!=='standalone' && roleOf(s)==='primary');
  const sec = prim? [...speakers.values()].find(s => s.via===prim.ip && String(s.serial)===String(prim.assoc.secondary?.serialNumber)) : null;
  return [prim || null, sec || null];
}
// Why the pair of a known primary has ended, or null while that cannot be said: the primary is offline, being checked or reloading.
function pairGone(p){
  if(!isCurrent(p)) return 'the primary’s card was forgotten';
  if(!(p.online && p.loaded && p.assoc)){ pair.lostAt = null; return null; }
  if(p.assoc.type==='standalone') return 'pair dissolved';
  pair.lostAt = pair.lostAt || Date.now(); return Date.now() - pair.lostAt > 15000? `pair ended: ${p.name} is no longer its primary` : null;   // answers, is paired, but not as primary: wait out a re-negotiation
}
// A part of the page drawn anew takes the control that has the focus with it, and the focus would fall to the page. focusedAt names
// that control by the first of attrs it carries and that attribute's value; focusBack gives the focus to the control so named in the
// new part or, when there is none, to elseTo.
const focusedAt = (root, attrs) => { const ae = document.activeElement, a = ae && root.contains(ae)? attrs.find(n => ae.hasAttribute(n)) : null; return a? [a, ae.getAttribute(a)] : null; };
const focusBack = (root, at, elseTo) => { if(at) ($$(`[${at[0]}]`, root).find(e => e.getAttribute(at[0])===at[1]) || elseTo)?.focus({ preventScroll:true }); };
// A window that goes while a control in it has the focus, as the stereo pair window after Unpair pressed with a key while no other
// pair is found, would leave the focus on nothing shown. focusAway gives it to the first of these that takes it: the title of the
// card of sp, that card's chip in the Hidden strip, Setup's title, Setup's chip.
function focusAway(sp){ const id = sp && 'spk:'+sp.base; focusFirst([id && winEl(id)?.querySelector('.win-title'), id && $(`#dock [data-dock="${CSS.escape(id)}"]`), $('#w-setup .win-title'), $('#dock [data-dock="setup"]')]); }
// The pair window while its primary is not found: the last readings stay, the link badge says why they are old.
function pairUnreachable(p, panel){
  const off = p.online===false, why = off? `primary not reachable — last answer ${p.lastOnline? hms(p.lastOnline) : 'never'}` : p.online? 'the primary answers; the pair is not confirmed yet' : 'waiting for the primary to answer';
  if(off && pair.lastQ!=='DOWN'){ pairEvent(`link quality ${pair.lastQ || '?'} → DOWN (primary not reachable)`, 'e'); pair.lastQ = 'DOWN'; }
  if(off) pair.qClsCur = 'down';
  for(const q of panel.querySelectorAll('[data-f="q"]')){ if(off){ if(q.textContent!=='DOWN') q.textContent = 'DOWN'; const cn = (q.dataset.cls || 'q') + ' down'; if(q.className!==cn) q.className = cn; } q.dataset.tip = why; q.removeAttribute('title'); }
  setF(panel, 'qwhy', why); setF(panel, 'upd', `${off? 'primary not reachable' : p.online? 'pair not confirmed' : 'checking the primary'} · ${hms()}`);
  // Each speaker's word follows its card, and the window bar gives both words, so no word from before an outage or a Reset stays.
  const sec = pair.secondary && isCurrent(pair.secondary)? pair.secondary : null, words = { p: pairWord(p), s: pairWord(sec) };
  for(const P of ['p','s']) panel.querySelectorAll(`[data-f="${P}.status"]`).forEach(h => { const [word, cls] = words[P], cn = 'health ' + cls; if(h.textContent!==word) h.textContent = word; if(h.className!==cn) h.className = cn; });
  setF(panel, 'bar.sum', barSum(p, words.p[0], words.s[0], pair.sides || 'left'));
  paintPairEvents(panel);
}
function paintPairEvents(panel){ if(!pair.eventsDirty) return; const ev = $('[data-f="events"]', panel); if(ev && visible(ev)){ ev.innerHTML = pair.events.map(e => `<div class="${esc(e.cls)}">${esc(e.t)}  ${esc(e.text)}</div>`).join('') || '<div>No events yet.</div>'; pair.eventsDirty = false; } }
// full-width monitor chart: the last WINDOW_S seconds, every sample at the moment it was taken, the last tick at the right edge,
// gridlines and axis labels. The line takes the warning colour while its newest value fails `ok`; without `ok` there is nothing to judge.
// The plot lies between T and B, on the lines for the top and the bottom of its range; the labels have the room above and below it.
function chart(vals, at, now, since, {min, max, floor, ok, unit='', fmt, good=cssVar('--olive'), bad=cssVar('--err')} = {}){
  const W = 480, H = 100, T = 20, B = 80, n = vals.length, span = WINDOW_S * 1000;
  if(n < 2) return `<svg viewBox="0 0 ${W} ${H}" preserveAspectRatio="none"></svg><span class="ax tl">waiting for samples…</span><span class="ax br">${WINDOW_S} s window</span>`;
  const lo = min ?? Math.min(...vals); let hi = max ?? Math.max(...vals); if(floor!==undefined) hi = Math.max(hi, floor); if(hi===lo) hi = lo + 1;
  const x = t => ((1 - Math.min(span, Math.max(0, now - t)) / span) * W).toFixed(1), y = v => (B - ((Math.min(hi, Math.max(lo, v)) - lo) / (hi - lo)) * (B - T)).toFixed(1);
  const pts = vals.map((v, i) => `${x(at[i])},${y(v)}`).join(' ');
  const col = !ok || ok(vals[n-1])? good : bad;
  const seen = Math.round(Math.max(0, now - (since ?? now)) / 1000);   // how long this pair has been watched
  const grid = [T, (T + B) / 2, B].map(g => `<line x1="0" x2="${W}" y1="${g}" y2="${g}" stroke="${cssVar('--line-soft')}" vector-effect="non-scaling-stroke"/>`).join('');
  const f = v => fmt? fmt(v) : `${Number.isInteger(v)? v : (+v).toFixed(1)}${unit}`;
  return `<svg viewBox="0 0 ${W} ${H}" preserveAspectRatio="none">${grid}<polygon fill="${col}" fill-opacity=".12" stroke="none" points="${x(at[0])},${B} ${pts} ${x(at[n-1])},${B}"/><polyline fill="none" stroke="${col}" stroke-width="1.6" stroke-linejoin="round" vector-effect="non-scaling-stroke" points="${pts}"/></svg><span class="ax tl">${f(hi)}</span><span class="ax bl">${f(lo)}</span><span class="ax br">${seen < WINDOW_S? `${seen} of ${WINDOW_S} s` : `last ${WINDOW_S} s`}</span>`;
}
function push(k, v, t){ if(v===undefined || v===null || Number.isNaN(v)) return; pair.hist[k].push(v); pair.at[k].push(t); }
// Drops what has left the window. The number of samples is bounded too: after the clock was set back, age alone would keep them.
function trim(now){ const most = WINDOW_S * 1000 / TICK_MS;
  for(const k of Object.keys(pair.hist)){ const v = pair.hist[k], t = pair.at[k]; let drop = Math.max(0, t.length - most); while(drop < t.length && now - t[drop] > WINDOW_S * 1000) drop++; if(drop){ v.splice(0, drop); t.splice(0, drop); } } }
const stats = a => { if(!a.length) return {}; const n = a.length, mean = a.reduce((x,y)=>x+y,0)/n; const sd = Math.sqrt(a.reduce((x,y)=>x+(y-mean)**2,0)/n); return { mean, sd, min: Math.min(...a), max: Math.max(...a), last: a[n-1] }; };
async function timed(base, path, ms=2500){ const t0 = performance.now(); try { const v = await api(base,'GET',path, undefined, ms); return [v, Math.round(performance.now()-t0)]; } catch(e) { return [null, null]; } }
// The link's word, class and reason. A secondary with no card is not asked (secMissing): the reason calls it missing, as the window does.
function linkQuality(st, secOnline, rssi, txfDelta, clock, secMissing=false){
  if(!st || !secOnline) return ['DOWN','down', secOnline? 'no link status from the primary' : secMissing? 'secondary missing' : 'secondary not reachable'];
  const sp = st.speakers?.[0] || {}; const reasons = []; const notes = []; let q = 'excellent';
  if(rssi!==null && rssi!==undefined){ if(rssi < -75) { q = 'poor'; reasons.push(`weak signal ${rssi} dBm`); } else if(rssi < FAIR_DBM) { q = 'fair'; reasons.push(`signal ${rssi} dBm`); } else if(rssi < -60) q = 'good'; }
  if(txfDelta > 20) { q = 'poor'; reasons.push(`${txfDelta.toFixed(0)} failed transmissions/s`); } else if(txfDelta > FAIR_TXF) { if(q!=='poor') q = 'fair'; reasons.push(`${txfDelta.toFixed(0)} failed transmissions/s`); }
  // the primary's health/clock fields are authoritative when they say bad/warning; "unknown" (typical right after a link re-negotiation) is only a caveat
  if(sp.health==='bad'){ q = 'poor'; reasons.push('health bad'); } else if(sp.health==='warning'){ if(q!=='poor') q = 'fair'; reasons.push('health warning'); } else if(sp.health && sp.health!=='good') notes.push(`health not reported yet (${sp.health})`);
  if(clock==='bad'){ q = 'poor'; reasons.push('clock sync bad'); } else if(clock && clock!=='good') notes.push(`clock sync ${clock}`);
  const why = reasons.join(' · ') || (sp.health==='good' && (!clock || clock==='good') ? 'link healthy, clock in sync' : 'signal and stream healthy');
  return [q.toUpperCase(), q, notes.length? `${why} · ${notes.join(' · ')}` : why];
}
// The word for one speaker of the pair, as its card shows it; MISSING while it has no card.
const pairWord = spk => !spk? ['MISSING','off'] : spk.online? statusWord(spk.state) : spk.online===null? ['CHECKING','dim'] : ['OFFLINE','off'];
// The window bar's summary: the word for the speaker of each side, then the volume and the listening mode, which the primary holds.
const barSum = (prim, wordP, wordS, primarySide) => { const mode = (prim.modes||[]).find(m => m.id===prim.active), [l, r] = primarySide==='left'? [wordP, wordS] : [wordS, wordP];
  return `L ${l} · R ${r} · vol ${prim.state?.volume?.level?.level ?? '–'} · ${mode? mode.name : '–'}`; };
// Why nothing is sent to a speaker of the pair: it has no card, its check has not returned yet, or it does not answer.
const whyNotSent = spk => !spk? 'is missing' : spk.online===null? 'is being checked' : 'is not reachable';
// Why a speaker test is not sent, or null when it can be: the first of its targets that is missing, being checked or not answering,
// named by its side, or for Say “A” on both ([primary, secondary]) by its role.
function testRefusal(side, targets){ const i = targets.findIndex(s => !s || !s.online); if(i < 0) return null;
  return `the ${side!=='both'? side : i? 'secondary' : 'primary'} speaker ${whyNotSent(targets[i])}`; }
// Where a speaker test goes: Say “A” on both to the primary and the secondary, Say “Left” and Say “Right” to the speaker of that side.
// The primary's side is the one its association names or, while that is not known (a failed check clears it), the one the window shows.
const testTargets = (side, prim, sec, shown) => side==='both'? [prim, sec] : [(prim.assoc?.primary?.channel || shown)===side? prim : sec];
// The speakers report a byte count as a signed 32-bit number: the secondary's was seen negative and still climbing with the traffic.
// u32 reads a count as it was meant. grown is how far one moved between two readings, also across the sign change and across the
// start again at 4 GB. rate is that in kbit/s between two readings of rxInfo, or null where it cannot be told: no earlier reading,
// no time between them, or a packet count that went back, which is a speaker that restarted.
const U32 = 2 ** 32, u32 = v => v < 0? v + U32 : v, grown = (now, before) => ((now - before) % U32 + U32) % U32;
const rate = (now, before, s) => !(s > 0) || now?.bytes==null || before?.bytes==null || (now.packets ?? 0) < (before.packets ?? 0)? null : grown(now.bytes, before.bytes) * 8 / s / 1000;
const fmtB = b => b==null? '–' : b > 1e9? (b/1e9).toFixed(2)+' GB' : b > 1e6? (b/1e6).toFixed(1)+' MB' : b > 1e3? (b/1e3).toFixed(0)+' kB' : b+' B';
const kbps = v => v==null? '–' : v >= 1000? (v/1000).toFixed(2)+' Mbit/s' : v.toFixed(0)+' kbit/s';
// The four charts. A chart warns where the link quality rule does, and the round-trip when one takes longer than a tick, which the
// monitor cannot keep up with. The stream rate is low whenever nothing plays: that is neither good nor bad.
const CHARTS = { rssiS:{ min:-90, max:-30, unit:' dBm', ok: v => v >= FAIR_DBM }, rttS:{ min:0, floor:50, unit:' ms', ok: v => v <= TICK_MS },
  txfS:{ min:0, floor:5, unit:' /s', ok: v => v <= FAIR_TXF }, thrS:{ min:0, floor:200, fmt:kbps } };

async function pairTick(){
  const t0 = performance.now(); const [prim, sec] = findPair(); const panel = $('#w-pair');
  if(!prim){
    // The known primary is not found. That is the end of the pair only when its card was forgotten or it answers as standalone (or, for
    // 15 s, as something other than a primary). A primary that just does not answer, or is being reloaded, keeps the window, charts and events.
    const was = pair.primary; if(pair.primary){ const why = pairGone(pair.primary); if(!why){ pairUnreachable(pair.primary, panel); return; }
      pairEvent(why, 'w'); log(`stereo pair: ${why}`, 'w'); pair.primary = null; pair.secondary = null; pair.key = null; pair.savedKey = 'dissolved'; /* the next pair starts with fresh charts */ pair.lostAt = null; suggestPairing(); }
    if(panel.dataset.present!=='0'){ const had = document.activeElement?.closest?.('.win')===panel; panel.dataset.present = '0'; dockRender(); if(had) focusAway(was); } return; }   // existence flag only — the persisted open/min/Details state survives
  pair.lostAt = null;
  if(prim!==pair.primary){ pair.primary = prim; pairEvent(`pair detected: primary ${prim.name}`, 'g'); pair.started = pair.started || Date.now(); suggestPairing(); }
  if(sec && sec!==pair.secondary){ pair.secondary = sec; pairEvent(`secondary reachable via ${sec.via}: ${sec.name}`, 'g'); }
  if(!sec && pair.secondary){ pair.secondary = null; pairEvent('secondary card gone', 'e'); }
  pair.tick++; const slow = pair.tick % SLOW_EVERY === 1;
  // ---- fast set (every tick): link status both sides + secondary's Wi-Fi counters (its request also yields the RTT through the proxy)
  const gen = RESET_GEN, jobs = [timed(prim.base,'speakerlink/status')];
  const askS = !!sec && sec.online!==false;   // a secondary still being checked is asked too: its own answers, not its open check, rate the link
  if(askS) jobs.push(timed(sec.base,'network'), timed(sec.base,'speakerlink/status'));
  const nP = prim.askState(), nS = askS && sec.askState();   // the numbers of this update's readings (takeState, takeD)
  if(slow) jobs.push(timed(prim.base,'network'), timed(prim.base,'state'), timed(prim.base,'speakerlink/association'), timed(prim.base,'beolink/latency'), timed(prim.base,'beolink/settings'));
  if(slow && askS) jobs.push(timed(sec.base,'state'), timed(sec.base,'speakerlink/role'));
  const res = await Promise.all(jobs); if(gen!==RESET_GEN) return; let i = 0;   // reads that Reset cancelled say nothing about the link
  const [st, rP] = res[i++]; if(st) prim.takeD('speakerlink/status', st, nP);
  let netS = null, rS = null, slS = null, readP = null;
  if(askS){ [netS, rS] = res[i++]; [slS] = res[i++]; if(netS) sec.takeD('network', netS, nS); if(slS) sec.takeD('speakerlink/status', slS, nS); }
  if(slow){ const [netP] = res[i++]; if(netP){ prim.takeD('network', netP, nP); readP = netP.wireless?.networkInfo; } const [stP] = res[i++]; prim.takeState(stP, nP); const [asc] = res[i++]; if(asc && prim.takeD('speakerlink/association', asc, nP)) prim.assoc = asc; const [lat] = res[i++]; if(lat) prim.takeD('beolink/latency', lat, nP); const [bls] = res[i++]; if(bls) prim.takeD('beolink/settings', bls, nP);
    if(askS){ const [stS] = res[i++]; sec.takeState(stS, nS); const [roleS] = res[i++]; if(roleS) sec.takeD('speakerlink/role', roleS, nS); } }
  // ---- derived metrics
  const now = Date.now(), wS = netS?.wireless?.networkInfo, wP = prim.d.network?.wireless?.networkInfo;
  const L = pair.last; let txfDelta = 0, thrS = null;
  if(wS){ const dt = L.tS? (now - L.tS)/1000 : 0;
    if(dt > 0) txfDelta = Math.max(0, (wS.txInfo?.failed ?? 0) - (L.txfS ?? wS.txInfo?.failed ?? 0)) / dt;
    thrS = rate(wS.rxInfo, L.rxS, dt); L.tS = now; L.txfS = wS.txInfo?.failed; L.rxS = {...wS.rxInfo}; }
  // the primary's counters are read on slow ticks only: between two of them its rate stays as it was last measured
  if(readP){ L.thrP = rate(readP.rxInfo, L.rxP, L.tP? (now - L.tP)/1000 : 0); L.tP = now; L.rxP = {...readP.rxInfo}; }
  const thrP = L.thrP ?? null;
  push('rssiS', wS?.rssi?.level, now); push('rttP', rP, now); push('rttS', rS, now); push('txfS', wS? Math.round(txfDelta*10)/10 : undefined, now); push('thrS', thrS==null? undefined : Math.round(thrS), now);
  trim(now); pair.now = now; pair.since ??= now;
  pair.samples++;
  // A failed check, or a load whose association read failed, cleared the association while this update waited for its reads, or a
  // read since, this update's own included, found the pair dissolved. It rates and draws nothing, so the window keeps its sides, its
  // link badge and the control that has the focus, and the dock chip its word and colour.
  if(!prim.assoc || prim.assoc.type==='standalone') return;
  const clock = slS?.roleInfo?.clockSync || null; const health = st?.speakers?.[0]?.health || null;
  if(health && health!==pair.lastHealth){ pairEvent(`link health → ${health}`, health==='good'?'g':'w'); pair.lastHealth = health; }
  if(clock && clock!==pair.lastClock){ pairEvent(`secondary clock sync → ${clock}`, clock==='good'?'g':'w'); pair.lastClock = clock; }
  const [qWord, qCls, qWhy] = linkQuality(st, askS && !!netS, wS?.rssi?.level, txfDelta, clock, !sec);
  if(qWord!==pair.lastQ){ if(pair.lastQ) pairEvent(`link quality ${pair.lastQ} → ${qWord} (${qWhy})`, (qCls==='poor'||qCls==='down')?'e':'g'); pair.lastQ = qWord; }
  pair.tickMs = Math.round(performance.now() - t0);
  const key = `${prim.base}|${sec? sec.base : '-'}`, sides = prim.assoc?.primary?.channel || 'left', fresh = key!==pair.key, same = !!pair.key?.startsWith(prim.base+'|');   // same: the window shows this primary already (pair.key is cleared when a pair ends)
  if(fresh){ if(pair.key!==null || (pair.savedKey && pair.savedKey!==key)) resetPairHistory(); pair.savedKey = null; pair.key = key; }
  if(fresh || sides!==pair.sides){ pair.sides = sides; buildPairPanel(prim, sec, !fresh, same); }   // a channel swap redraws the panel: its sides follow the association
  updatePairPanel({ prim, sec, st, wS, wP, rP, rS, txfDelta, thrS, thrP, qWord, qCls, qWhy, clock, slS });
  if(slow) savePair();
}

// listening modes of the pair: the primary holds them and drives the secondary through Powerlink presets, so the secondary needs the same list
const modeSig = m => JSON.stringify({ n:m.name, r:m.role, d:m.features?.directivity?.value ?? null, x:Math.round(+(m.features?.toneTouch?.x?.value ?? 0) * 100), y:Math.round(+(m.features?.toneTouch?.y?.value ?? 0) * 100), rc:m.features?.roomCompensation? m.features.roomCompensation.value : null, t:(m.triggers||[]).map(t => t.powerLinkPreset ?? JSON.stringify(t)).sort() });   // Beosonic in hundredths: the speaker stores 0.4 as 0.4000000059604645
// null while either list is not known: a primary's list that could not be read must not read as "everything on the secondary is extra".
function modesDiff(prim, sec){ if(!sec || !sec.loaded || !prim.modes?.length) return null; const A = prim.modes||[], B = sec.modes||[]; const sigB = new Set(B.map(modeSig)), sigA = new Set(A.map(modeSig)); return { missing: A.filter(m => !sigB.has(modeSig(m))), extra: B.filter(m => !sigA.has(modeSig(m))), same: A.every(m => sigB.has(modeSig(m))) && B.every(m => sigA.has(modeSig(m))) }; }
async function syncModes(prim, sec, pst){
  const gen = RESET_GEN; let A, B; pst('msync','pending','reading both mode lists…');
  // After a Reset no further step is sent (Reset cancels the one in flight); the badge and the log say that Reset cancelled the sync.
  const cancelled = () => { pst('msync','fail','cancelled by Reset'); log(`${sec.name}: mode sync cancelled by Reset`, 'w'); return false; };
  // Both lists are read now. The primary's is the reference: a mode missing from it is deleted on the secondary, so without a list of
  // the primary's own nothing is planned.
  const read = async (sp, who) => { const n = sp.askState(), list = await api(sp.base,'GET','sound/listening-modes', undefined, 10000).catch(e => { throw new Error(`${who}: ${e.message}`); });
    if(gen===RESET_GEN && !Array.isArray(list)) throw new Error(`the ${who} returned no mode list`); if(gen===RESET_GEN) sp.takeModes(list, n); return list; };
  try { A = await read(prim, 'primary'); if(gen!==RESET_GEN) return cancelled(); if(!A.length) throw new Error('the primary reports no listening modes'); B = await read(sec, 'secondary'); }
  catch(e){ if(gen!==RESET_GEN) return cancelled(); pst('msync','fail', e.message); log(`${sec.name}: mode sync failed — ${e.message}`, 'e'); return false; }
  if(gen!==RESET_GEN) return cancelled();
  const plOf = m => (m.triggers||[]).map(t => t.powerLinkPreset).find(v => v!==undefined), used = new Set(), plan = [];
  for(const m of A){ const pl = plOf(m); const t = (pl!==undefined? B.find(b => !used.has(b.id) && plOf(b)===pl) : null) || B.find(b => !used.has(b.id) && b.name===m.name) || B.find(b => !used.has(b.id) && b.id===m.id);
    const body = { name:m.name, role:m.role, features:m.features||{}, triggers:m.triggers||[] };
    if(t){ used.add(t.id); if(modeSig(t)!==modeSig(m)) plan.push({ op: t.role!==m.role? 'replace' : 'update', id:t.id, from:t.name, body }); } else plan.push({ op:'create', body }); }   // PUT keeps the stored role (verified: all → multichannel is ignored), so a role change is delete + create
  for(const b of B) if(!used.has(b.id)) plan.push({ op:'delete', id:b.id, from:b.name });
  if(!plan.length){ pst('msync','ok',`already identical ${hms()}`); return true; }
  const lines = plan.map(p => p.op==='update'? `update ${p.id} “${p.from}” → “${p.body.name}”` : p.op==='replace'? `replace ${p.id} “${p.from}” → “${p.body.name}” (role ${p.body.role}: delete + create)` : p.op==='create'? `create “${p.body.name}”` : `delete ${p.id} “${p.from}”`);
  if(!confirm(`Sync listening modes to ${sec.name} (reference = ${prim.name}: ${A.map(m => m.name).join(', ')}):\n\n${lines.join('\n')}\n\nContinue?`)){ pst('msync','',''); return false; }
  pst('msync','pending','syncing…'); log(`${sec.name}: mode sync — ${lines.join('; ')}`);
  try { for(const [i, p] of plan.entries()){ if(gen!==RESET_GEN) return cancelled();
      if(p.op==='update') await api(sec.base,'PUT',`sound/listening-modes/${encodeURIComponent(p.id)}`, p.body, 10000);
      else if(p.op==='create') await api(sec.base,'POST','sound/listening-modes', p.body, 10000);
      else if(p.op==='replace'){ await api(sec.base,'DELETE',`sound/listening-modes/${encodeURIComponent(p.id)}`, undefined, 10000); await sleep(400); if(gen!==RESET_GEN) return cancelled(); await api(sec.base,'POST','sound/listening-modes', p.body, 10000); }
      else await api(sec.base,'DELETE',`sound/listening-modes/${encodeURIComponent(p.id)}`, undefined, 10000);
      log(`${sec.name}: ${lines[i]} ✓`); await sleep(400); }
    if(gen!==RESET_GEN) return cancelled(); if(prim.active!=null) await api(prim.base,'POST',`sound/listening-modes/${encodeURIComponent(prim.active)}/activate`, undefined, 10000);   // the secondary picks its matching mode from the Powerlink preset
    await sleep(1500); if(gen!==RESET_GEN) return cancelled();
    const nL = sec.askState(); B = await api(sec.base,'GET','sound/listening-modes', undefined, 10000); sec.takeModes(B, nL); const nA = sec.askState(), act = await api(sec.base,'GET','sound/listening-modes/active', undefined, 8000); if(act?.id!=null) sec.takeActive(act, nA); sec.paint();
    const d = modesDiff(prim, sec); if(d && d.same){ pst('msync','ok',`synced ${hms()} — ${B.length} modes, read back`); pairEvent(`listening modes synced to the secondary (${B.length})`, 'g'); return true; }
    pst('msync','fail',`read back: still differs (${d? d.missing.length : '?'} missing, ${d? d.extra.length : '?'} extra)`); return false; }
  catch(e){ if(gen!==RESET_GEN) return cancelled(); pst('msync','fail', e.message); log(`${sec.name}: mode sync failed — ${e.message}`, 'e'); return false; }
}
function kvRows(rows){ return rows.map(([k, f, tip]) => k==='#'? `<span class="kv-h">${esc(f)}</span>` : `<span${tip?` title="${esc(tip)}"`:''}>${k}</span><b data-f="${f}">–</b>`).join(''); }
// The window bar (#w-pair .win-bar) is static; only #pp-body is rebuilt, when the pair key changes (secondary card appears/disappears)
// or the channels are swapped. keepBadge: the same pair is redrawn, so the outcome badge of Swap L/R stays. samePrim: the window still
// shows the same primary, also when the secondary's card came or went, so the focus and the Beosonic values typed in it stay.
function buildPairPanel(prim, sec, keepBadge, samePrim){
  const panel = $('#w-pair'); const oldBadge = keepBadge? $('[data-pst="pair"]', panel) : null, kept = oldBadge? [oldBadge.className, oldBadge.textContent, oldBadge.dataset.tip] : null; if(panel.dataset.present!=='1'){ panel.dataset.present = '1'; dockRender(); } const a = prim.assoc || {}; const leftIsPrimary = (a.primary?.channel||'left')==='left';
  const sideOfRole = role => role==='primary'? (a.primary?.channel||'left') : (a.secondary?.channel||'right');
  // glance strip: one card per speaker, the link in the middle
  const glance = (role) => { const side = sideOfRole(role), P = role==='primary'? 'p' : 's', spk = role==='primary'? prim : sec;
    return `<div class="pp-card"><h4><span class="side-mark on">${side==='left'?'L':'R'}</span><span class="nm" data-f="${P}.name">–</span><span class="role-mark ${role}" title="${role==='primary'? 'PRIMARY: holds the pair settings and streams to the secondary over its own Wi-Fi access point.' : 'SECONDARY: reachable only through the primary.'}">${role.toUpperCase()}</span><span class="health dim" data-f="${P}.status" style="margin-left:auto">–</span></h4>
      <div class="gl" data-f="${P}.g1">–</div><div class="gl" data-f="${P}.g2">–</div><div class="gl" data-f="${P}.g3">–</div>
      ${spk? `<div><button class="sm ghost xs" data-open-win="spk:${esc(spk.base)}" title="Show the full card of this speaker.">Open card ›</button></div>` : ''}</div>`; };
  const linkGlance = `<div class="pp-link"><div class="q" data-f="q" data-cls="q">–</div><div data-f="qwhy"></div><span class="sync dim" data-f="sync" data-tip="Compares the sound settings of both speakers from the last 5 s state reads.">–</span><span class="sync dim" data-f="msync" data-tip="Compares the listening-mode lists of both speakers: name, role, directivity, Beosonic, room compensation, Powerlink trigger.">–</span></div>`;
  const mon = (label, f, k, tip) => `<div class="mon" title="${esc(tip)}"><div class="mon-h"><span>${label}</span><b data-f="${f}">–</b><span class="mm" data-f="mm.${k}"></span></div><div class="mon-c" data-sp="${k}"></div></div>`;
  const monitor = `<div class="pp-mon">${mon('Signal at the secondary', 'sp.rssiS', 'rssiS', 'RSSI of the primary’s access point as seen by the secondary (dBm); sampled every 500 ms, last two minutes.')}${mon('API round-trip to the secondary', 'sp.rttS', 'rttS', 'One GET through the primary’s proxy to the secondary, ms — includes the wireless link hop.')}${mon('Failed transmissions', 'sp.txfS', 'txfS', 'Secondary’s failed Wi-Fi transmissions per second (delta of its counter).')}${mon('Throughput to the secondary', 'sp.thrS', 'thrS', 'Bitrate the secondary receives over the link (delta of its rx byte counter): low while nothing plays, more while playing.')}</div>`;
  // Details: the dense tables, grouped
  const spk = (role) => { const side = sideOfRole(role); const P = role==='primary'? 'p' : 's';
    return `<div class="pp-spk"><h4><span class="side-mark on">${side==='left'?'L':'R'}</span><span data-f="${P}.name">–</span><span class="role-mark ${role}">${role.toUpperCase()}</span></h4>
      <div class="pp-kv">${kvRows([
        ['#','Identity'], ['Reach', P+'.reach'], ['Serial · JID', P+'.serial'], ['Power · system', P+'.power'], ['Source · playback', P+'.play'],
        ['#','Sound'], ['Volume', P+'.vol'], ['Active mode', P+'.mode'],
        ['Bass / treble', P+'.bt'], ['Directivity · loudness · fade-in', P+'.dlf'], ['Beosonic (x, y)', P+'.tt'], ['Ambience · balance · fader', P+'.abf'], ['Compression · beamforming', P+'.cb'],
        ['Room compensation', P+'.rc', 'enabled · last run state · timestamp · algorithm/coefficients'], ['Microphone', P+'.mic'],
        ['#','Software'], ['Software · FEP', P+'.sw'], ['MAC (sta / ap)', P+'.mac', 'Wi-Fi station MAC and the two access-point MACs the speaker can run for a SpeakerLink secondary'],
        ['#','Radio'], [P==='p'? 'Home Wi-Fi' : 'Link Wi-Fi', P+'.ssid', P==='p'? 'SSID · BSSID of the router' : 'the secondary is a Wi-Fi client of the primary’s own access point'],
        ['Channel · freq · width', P+'.chan'], ['Signal · avg', P+'.rssi'], ['PHY bitrate rx / tx', P+'.bitrate', 'link-layer negotiated rates'], ['Throughput rx', P+'.thr', 'actual received data rate from the byte counter deltas; for the secondary this is the audio stream from the primary'],
        ['Packets rx / tx', P+'.pkts'], ['Bytes rx / tx', P+'.bytes', 'a 32-bit count: it starts again at 4.29 GB'], ['Tx failed total', P+'.txf'],
        ['#','Network'], ['IP · gateway', P+'.ip'], ['DNS · DHCP', P+'.dns'], ['Wired', P+'.wired'], ['Power save', P+'.ps']])}</div></div>`; };
  const link = `<div class="pp-spk pp-linkkv"><h4>Link</h4>
      <div class="pp-kv">${kvRows([
        ['#','Association'], ['Association', 'l.assoc', 'from the primary’s speakerlink/association'], ['Status type', 'l.type', 'speakerlink/status.type on the primary: standalone / stereo / surround'],
        ['#','Roles and sync'], ['Primary role', 'l.prole', 'role · desired · channel'], ['Secondary role', 'l.srole', 'role · desired · channel · primary serial, from the secondary’s own speakerlink/status and speakerlink/role'],
        ['Health', 'l.health', 'primary’s view of the secondary: unknown / good / warning / bad'], ['Clock sync', 'l.clock', 'PTP clock of the secondary vs the primary'],
        ['Secondary on link', 'l.sip', 'IP on the primary’s private link · network type · product · last update'],
        ['#','Link radio'], ['Secondary signal', 'l.rssi'], ['Secondary throughput', 'l.thr', 'received bitrate at the secondary over the link (delta of its rx byte counter)'], ['Failed tx rate', 'l.txf', 'secondary’s failed transmissions per second (delta of the counter)'],
        ['Access point', 'l.ap', 'the BSSID the secondary is connected to, compared with the primary’s wlanAp1/wlanAp2 MACs from product/info (the locally-administered bit 0x02 of the first octet is ignored)'],
        ['Bands', 'l.band', 'primary’s home Wi-Fi band and channel → the SpeakerLink band, channel and width the secondary uses'],
        ['#','Timing'], ['API round-trip, primary', 'l.rttp', 'round-trip of one GET to the primary: last · mean ± jitter (σ) · max over the history'], ['API round-trip, secondary', 'l.rtts', 'same, through the primary’s proxy to the secondary; includes the wireless link hop'],
        ['Beolink latency', 'l.lat', 'multiroom buffering settings on the primary (wired / wireless ms)'], ['Beolink transport · PTP', 'l.bl'],
        ['#','Monitor'], ['Monitor', 'l.mon', 'interval · duration of the last update · samples of this pair · seconds since a pair was detected']])}</div></div>`;
  const glanceBlocks = leftIsPrimary? [glance('primary'), linkGlance, glance('secondary')] : [glance('secondary'), linkGlance, glance('primary')];
  const blocks = leftIsPrimary? [spk('primary'), link, spk('secondary')] : [spk('secondary'), link, spk('primary')];
  const cur = { vol: prim.state?.volume?.level?.level ?? 40, bass: prim.state?.soundSettings?.adjustments?.bass ?? 0, treble: prim.state?.soundSettings?.adjustments?.treble ?? 0 };
  // #pp-body is drawn anew. While the window shows the same primary, the same control in the new body takes the focus of the one that
  // had it, and the Beosonic fields keep what they hold and their dirty marks, as the repaint fills neither field while one of them has
  // the focus or is marked dirty. The window's title, which names the pair, takes the focus instead when the window shows another
  // primary, or when that control is not drawn again, as the secondary's Open card › after the secondary's card went.
  const had = focusedAt($('#pp-body'), ['data-pa','data-pk','data-pdir','data-ploud','data-ptt','data-pm','data-open-win','data-f']), typed = samePrim? $$('[data-ptt]', $('#pp-body')).map(i => [i.dataset.ptt, i.value, i.dataset.dirty]) : [];
  $('#pp-body').innerHTML = `<div class="pp-sum">${glanceBlocks.join('')}</div>${monitor}
    <h3 title="Volume and mode on the primary (it drives the pair); sound settings mirrored to both, each verified.">Pair controls</h3>
    <div class="row"><label>Volume</label><input type="range" min="0" max="100" value="${esc(cur.vol)}" data-pk="volume" aria-label="Volume"><span class="val" data-pv="volume">${esc(cur.vol)}</span><button class="sm ghost" data-pa="mute">Mute</button><span class="st" data-pst="volume"></span></div>
    <div class="row"><label>Bass</label><input type="range" min="-6" max="6" value="${esc(cur.bass)}" data-pk="bass" aria-label="Bass"><span class="val" data-pv="bass">${esc(fmt('bass',cur.bass))}</span><span class="st" data-pst="bass"></span>
      <label>Treble</label><input type="range" min="-6" max="6" value="${esc(cur.treble)}" data-pk="treble" aria-label="Treble"><span class="val" data-pv="treble">${esc(fmt('treble',cur.treble))}</span><span class="st" data-pst="treble"></span></div>
    <div class="row"><span class="grp"><label>Directivity</label><span class="seg" role="group" aria-label="Directivity"><button data-pdir="narrow">narrow</button><button data-pdir="wide">wide</button></span></span>
      <span class="grp"><label>Loudness</label><span class="seg" role="group" aria-label="Loudness"><button data-ploud="true">on</button><button data-ploud="false">off</button></span><span class="st" data-pst="dirloud"></span></span>
      <span class="grp grow"><label>Mode</label><span class="chips" data-f="modes"></span><span class="st" data-pst="mode"></span><button class="sm ghost xs" data-pa="msync" title="Make the secondary’s listening-mode list identical to the primary’s (update / create / delete through the proxy), then re-activate the current mode so the secondary follows it. Shows the exact plan first.">Sync to secondary</button><span class="st" data-pst="msync"></span></span></div>
    <div class="row pp-pad" style="align-items:flex-start"><label title="${esc(TIP.beosonic)}">Beosonic</label><div class="pad" data-ppad title="${esc(TIP.beosonic)} Written to both speakers."><canvas width="340" height="340"></canvas></div>
      <div class="ttbox"><div class="kv"><span>x (warm ↔ bright)</span><b data-f="tt.x">–</b><span>y (relaxed ↔ energetic)</span><b data-f="tt.y">–</b></div>
        <div class="row"><span class="grp"><input type="number" step="0.05" min="-1" max="1" data-ptt="x" placeholder="x" style="width:64px"><input type="number" step="0.05" min="-1" max="1" data-ptt="y" placeholder="y" style="width:64px"></span><span class="grp"><button class="sm" data-pa="tt-apply">Apply on both</button><button class="sm ghost" data-pa="tt-reset">0,0</button></span><span class="st" data-pst="tt"></span></div>
        <div class="sub" style="margin:4px 0 0">The pair does not mirror Beosonic by itself (verified: a change on the primary leaves the secondary untouched), so the panel writes it to both speakers and reads both back.</div></div></div>
    <div class="row"><label title="Overlay clips play only on the speaker they are sent to (verified: an overlay on the primary is not routed to the secondary), so each test goes to the speaker of that side. The stereo track uses the normal playback path, which the pair does route.">Speaker test</label><span class="grp"><button class="sm olive" data-pa="test-left" title="Sends “Left. Left speaker.” (spoken WAV from this Mac, at the test volume set in the app’s Settings › Sound tests) to the speaker the pair calls LEFT. It must come from the speaker on your left.">◀ Say “Left”</button><button class="sm olive" data-pa="test-right" title="Sends “Right. Right speaker.” to the speaker the pair calls RIGHT. It must come from the speaker on your right.">Say “Right” ▶</button><button class="sm olive" data-pa="test-both" title="Sends “This is speaker A” to both speakers at the same time.">Say “A” on both</button><button class="sm ghost" data-pa="test-stereo" title="Plays a stereo track (“Left…” in the left channel, then “Right…” in the right) as a normal source on the primary; the pair routes each channel to its speaker. Replaces what is playing now.">Stereo track ▶</button></span><span class="st" data-pst="test"></span>
      <span class="grp" style="margin-left:auto"><button class="sm ghost" data-pa="standby">Standby pair</button><button class="sm ghost" data-pa="swap">Swap L/R</button><button class="sm danger" data-pa="unpair">Unpair</button><span class="st" data-pst="pair"></span></span></div>
    <div class="fold" id="pp-details"><div class="fold-inner"><div class="fold-pad">
      <div class="pp-details">${blocks.join('')}</div>
      <h3>Pair events</h3><div class="pp-events" data-f="events" tabindex="0" role="region" aria-label="Pair events"></div>
    </div></div></div>`;
  if(kept){ const b = $('[data-pst="pair"]', panel); b.className = kept[0]; b.textContent = kept[1]; if(kept[2]) b.dataset.tip = kept[2]; }
  // ---- wire controls once
  const pst = (k, cls, text, tip='') => { const b = $(`[data-pst="${k}"]`, panel); if(b){ b.className = 'st ' + cls; b.textContent = text; if(tip) b.dataset.tip = tip; else delete b.dataset.tip; if(cls==='pending'){ b.dataset.since = Date.now(); b.dataset.base = text; } else delete b.dataset.since; if(cls==='ok' || cls==='fail') announce(`Stereo pair: ${text}`); scheduleAlign(); } };
  // What the badge of a write that did not succeed says: after a Reset, that Reset cancelled it, as the speaker may still have taken it.
  const failText = (gen, text) => gen!==RESET_GEN? 'cancelled by Reset' : text;
  // claim(): the returned function says whether this write is still the last this window sent for the badge. A write that a newer one
  // superseded (apply() resolves undefined) has no outcome of its own: it leaves the badge to the newer write, or clears it when that
  // one was made in the speaker's card.
  const claim = key => { const o = pair.writes ||= {}, n = o[key] = (o[key]||0) + 1; return () => o[key]===n; };
  const superseded = (key, mine) => { if(mine()) pst(key, '', ''); return undefined; };
  const one = (key, write, done = () => `applied ${hms()}`) => { const gen = RESET_GEN, mine = claim(key); pst(key, 'pending', 'sending…');
    return write().then(ok => ok===undefined? superseded(key, mine) : (pst(key, ok? 'ok' : 'fail', ok? done() : failText(gen, 'failed')), ok)); };
  const both = async (key, fn) => { const gen = RESET_GEN, mine = claim(key); pst(key, 'pending', 'sending…'); const r1 = await fn(prim); if(gen!==RESET_GEN){ pst(key, 'fail', 'cancelled by Reset'); return false; }   // Reset after the primary: the secondary is not written
    if(r1===undefined) return superseded(key, mine);   // the newer value goes to the secondary, not this one
    const secOn = !!(sec && sec.online), r2 = secOn? await fn(sec) : false; if(gen!==RESET_GEN){ pst(key, 'fail', 'cancelled by Reset'); return false; } if(r2===undefined) return superseded(key, mine);
    pst(key, r1 && r2? 'ok' : 'fail', r1 && r2? `applied on both ${hms()}` : !r1? 'primary failed' : secOn? 'secondary failed' : `applied on the primary only: the secondary ${whyNotSent(sec)}`); return !!(r1 && r2); };
  $$('input[type=range]', panel).forEach(r => { r.addEventListener('input', () => $(`[data-pv="${r.dataset.pk}"]`, panel).textContent = fmt(r.dataset.pk, +r.value));
    const end = () => { delete r.dataset.drag; }; r.addEventListener('pointerdown', () => { r.dataset.drag = '1'; }); r.addEventListener('pointerup', end); r.addEventListener('pointercancel', end);   // WebKit does not focus a slider on click, so the repaint cannot go by focus
    r.addEventListener('change', () => { const k = r.dataset.pk, v = +r.value; if(k==='volume') one('volume', () => prim.set('volume', v, false)); else both(k, sp => sp.set(k, v, false)); }); });
  $$('[data-pdir]', panel).forEach(b => b.onclick = () => both('dirloud', sp => sp.set('directivity', b.dataset.pdir, false)));
  $$('[data-ploud]', panel).forEach(b => b.onclick = () => both('dirloud', sp => sp.set('loudness', b.dataset.ploud==='true', false)));
  $('[data-f="modes"]', panel).onclick = e => { const b = e.target.closest('[data-pm]'); if(!b) return; one('mode', () => prim.apply({ key:'mode', label:`mode ${b.textContent}`, method:'POST', path:`sound/listening-modes/${encodeURIComponent(b.dataset.pm)}/activate`, expected:+b.dataset.pm, read: () => prim.readActive() })); };
  const P = (name, fn) => { const b = $(`[data-pa="${name}"]`, panel); if(b) b.onclick = fn; };
  P('mute', () => { const m = !(prim.state?.volume?.muted?.muted); one('volume', () => prim.apply({ key:'volume', label:'mute', method:'PUT', path:'sound/volume/mute', body:{muted:m}, expected:m, read: () => prim.readState(x => !!x.volume?.muted?.muted) }), () => `${m? 'muted' : 'unmuted'} ${hms()}`); });
  // speaker tests: the clip goes to the speaker of that side (overlays are local to the speaker that receives them). The app's media log
  // is the evidence: one download (a GET, not a HEAD probe) per speaker asked. It shows that the clip was downloaded that often, not by whom.
  const fetched = async (t0, file, n, ms=[1500, 3000, 6000, 10000]) => { for(const m of ms){ await sleep(Math.max(50, m - (Date.now() - t0))); if(await mediaDownloads(t0, file) >= n) return true; } return false; };
  // The clip is chosen at the click, not when the panel is built: the list of clips can arrive or change later.
  const test = (side, spoken, beep, said, beeped) => async () => { const gen = RESET_GEN; if(!INFO.media_base){ pst('test','fail','test sounds are unavailable: check the port and the LAN address in the app’s Settings › Sound tests'); return; }
    const file = has(spoken)? spoken : beep, label = has(spoken)? said : beeped;
    const targets = testTargets(side, prim, sec, sideOfRole('primary')), no = testRefusal(side, targets); if(no){ pst('test','fail', no); return; }
    pst('test','pending',`sending ${label}…`); const t0 = Date.now() - 1000;
    try { await Promise.all(targets.map(s => api(s.base,'POST','overlay/play',{ uri:{ location:`${INFO.media_base}/${file}` }, volumeAbsolute: testVol() }, 30000))); if(gen!==RESET_GEN) return;
      pst('test','pending',`${label} accepted — waiting for the fetch…`); pairEvent(`speaker test: ${label} → ${targets.map(s => s.name).join(' + ')}`);
      const ok = await fetched(t0, file, targets.length); if(gen!==RESET_GEN) return;   // the media log is read outside INFLIGHT, so Reset cancelled nothing here, and this test leaves the badge as it is
      pst('test', ok? 'ok' : 'fail', ok? (targets.length > 1? `${label}: fetched ${targets.length} times ${hms()} — listen, it must come from both speakers` : `${label}: fetched by ${targets[0].name} ${hms()} — listen`) : `${label}: accepted, but ${targets.length > 1? `the clip was fetched fewer than ${targets.length} times` : 'the speaker did not fetch the clip'} within 10 s (is the test-sound listener ${INFO.media_base} reachable?)`); }
    catch(e){ if(gen===RESET_GEN || /cancelled by Reset$/.test(e.message)) pst('test','fail', failText(gen, e.message)); } };   // after a Reset, only a request it cancelled is named
  const has = f => (INFO.media_files||[]).includes(f);
  P('test-left', test('left', 'word-left-mono.wav', 'beep-a.wav', '“Left” to the left speaker', 'one beep to the left speaker')); P('test-right', test('right', 'word-right-mono.wav', 'beep-b.wav', '“Right” to the right speaker', 'two beeps to the right speaker')); P('test-both', test('both', 'speaker-a.wav', 'beep-a.wav', '“A” on both', 'one beep on both'));
  P('test-stereo', async () => { if(!INFO.media_base){ pst('test','fail','test sounds are unavailable: check the port and the LAN address in the app’s Settings › Sound tests'); return; } if(!has('stereo-test.wav')){ pst('test','fail','stereo-test.wav is missing — regenerate the test sounds in the app’s Settings › Sound tests'); return; } if(!confirm('Play the stereo test track on the pair? It replaces what is playing now.')) return;
    // "started" is also what music that was already on reports, so the track counts only once the primary has downloaded it as well
    const gen = RESET_GEN; pst('test','pending','starting the stereo track…'); const t0 = Date.now() - 1000; const ok = await prim.apply({ key:'uri', label:'stereo test track', method:'POST', path:'playback/uri', body:{ location:`${INFO.media_base}/stereo-test.wav` }, expected:'started', verifyMs:[1500,3000,6000,10000],
      read: async () => { const v = await prim.readState(st => st.playback?.state?.value); return v==='started' && !(await mediaDownloads(t0, 'stereo-test.wav'))? 'started, but the primary has not fetched stereo-test.wav' : v; } });
    pst('test', ok? 'ok' : 'fail', ok? `stereo track playing ${hms()} — “Left” must come from the left, “Right” from the right` : failText(gen, 'the primary did not fetch and start the track')); pairEvent('speaker test: stereo track on the primary'); });
  P('msync', () => { if(!sec || !sec.online){ pst('msync','fail', `the secondary ${whyNotSent(sec)}`); return; } syncModes(prim, sec, pst); });
  // Beosonic pad for the pair: same drawing as the cards, written to both speakers
  const ppad = $('[data-ppad]', panel); if(ppad){ const cv = $('canvas', ppad); pair.padCv = cv; const pos = e => { const r = cv.getBoundingClientRect(); return [((e.clientX - r.left)/r.width)*2-1, -(((e.clientY - r.top)/r.height)*2-1)]; }; pair.padDrag = false;   // a drag on the canvas this one replaces has ended
    const setTT = (x, y) => { x = Math.max(-1, Math.min(1, +(+x).toFixed(2))); y = Math.max(-1, Math.min(1, +(+y).toFixed(2))); drawPadOn(cv, x, y); setF(panel, 'tt.x', x.toFixed(2)); setF(panel, 'tt.y', y.toFixed(2)); both('tt', sp => sp.setTone(x, y, false)).then(ok => { if(ok!==undefined) pair.padX = null; /* the next update draws what the primary reports, also after a failure */ if(ok) $$('[data-ptt]', panel).forEach(i => i.removeAttribute('data-dirty')); }); };
    // typed x/y stay until they are applied: the 2 Hz repaint skips a field marked dirty, as in the cards
    $$('[data-ptt]', panel).forEach(i => i.addEventListener('input', () => { i.dataset.dirty = '1'; }));
    ppad.onpointerdown = e => { if(e.button!==0 || e.ctrlKey) return; pair.padDrag = true; ppad.setPointerCapture(e.pointerId); const [x,y] = pos(e); drawPadOn(cv, x, y); };
    ppad.onpointermove = e => { if(!pair.padDrag) return; const [x,y] = pos(e); drawPadOn(cv, x, y); };
    ppad.onpointerup = e => { if(!pair.padDrag) return; pair.padDrag = false; const [x,y] = pos(e); setTT(x, y); };
    ppad.onpointercancel = () => { pair.padDrag = false; pair.padX = null; };
    P('tt-apply', () => { const x = numIn($('[data-ptt="x"]', panel)), y = numIn($('[data-ptt="y"]', panel)); if(x===null || y===null){ pst('tt', 'fail', 'enter both x and y'); return; } setTT(x, y); }); P('tt-reset', () => setTT(0, 0)); drawPadOn(cv, 0, 0); pair.padX = null; }   // a new canvas: the update that follows draws the primary's values on it
  P('standby', () => { const gen = RESET_GEN; claim('pair'); pst('pair','pending','sending…'); prim.apply({ key:'standby', label:'standby', method:'PUT', path:'state/standby', expected:true, read: () => prim.readState(x => /standby/i.test(x.powerState?.value||'')) }).then(ok => pst('pair', ok?'ok':'fail', ok? `standby ${hms()}` : failText(gen, 'failed'))); });
  // swapPair asks first and resolves undefined when nothing was sent, or when an unpair superseded it
  P('swap', () => { const gen = RESET_GEN, mine = claim('pair'), run = swapPair(prim); pst('pair','pending','swapping channels…'); run.then(ok => ok===undefined? superseded('pair', mine) : pst('pair', ok? 'ok' : 'fail', ok? `swapped ${hms()}${pair.swapNote? ' · names unchanged' : ''}` : failText(gen, 'swap failed'), ok && pair.swapNote || '')); });
  P('unpair', () => { if(!confirm('Unpair the two speakers?')) return; const gen = RESET_GEN; claim('pair'); pst('pair','pending','unpairing…'); prim.unpair().then(ok => pst('pair', ok?'ok':'fail', ok? `unpaired ${hms()}` : failText(gen, prim.unpairNote || 'unpair failed'))); });
  pair.eventsDirty = true; pair.modesKey = null; paintPairModes(prim, panel); scheduleAlign();   // the chips now, so that a chip can take the focus back
  for(const [k, v, dirty] of typed){ const i = $(`[data-ptt="${k}"]`, panel); i.value = v; if(dirty) i.dataset.dirty = dirty; }
  const title = $('.win-title', panel); if(samePrim) focusBack($('#pp-body'), had, title); else if(had) title?.focus({ preventScroll:true });
}
// every data-f key may appear several times (bar, glance strip, Details column) — update all of them, only when the text changed
function setF(panel, f, v){ panel.querySelectorAll(`[data-f="${f}"]`).forEach(el => { if(el.textContent !== String(v)) el.textContent = v; }); }
// glance lines: one nowrap item per value, the separator comes from CSS (.gl .si::after) so a wrap never leaves a dot dangling
function setItems(panel, f, parts){ const html = parts.map(p => `<span class="si">${esc(p)}</span>`).join(''); let changed = false; panel.querySelectorAll(`[data-f="${f}"]`).forEach(el => { if(el._items !== html){ el._items = html; el.innerHTML = html; changed = true; } }); if(changed){ markLineEnds(); scheduleAlign(); } }   // new items: re-measure the line ends
const bandOf = f => f==null? '?' : f > 5900? '6\u00a0GHz' : f > 4000? '5\u00a0GHz' : '2.4\u00a0GHz';   // non-breaking: the band never splits across lines
const macNorm = m => { const p = String(m||'').toUpperCase().split(':'); if(p.length!==6) return null; p[0] = ((parseInt(p[0],16) || 0) & ~0x02).toString(16).toUpperCase().padStart(2,'0'); return p.join(':'); };
const visible = el => typeof el.checkVisibility==='function'? el.checkVisibility({ visibilityProperty:true }) : true;
// settings-sync chip: primary vs secondary sound settings from the last 5 s state reads; no extra requests
function syncCheck(prim, sec){
  if(!sec || !sec.online || !sec.state) return [`secondary ${!sec? 'missing' : sec.online===null? 'being checked' : !sec.online? 'offline' : 'sent no state'} — cannot compare`, 'dim', 'Nothing is compared until the secondary answers with its state.'];
  const A = prim.state?.soundSettings || {}, B = sec.state?.soundSettings || {}, aA = A.adjustments || {}, aB = B.adjustments || {};
  const num = v => (v===undefined || v===null)? undefined : +v; const modeName = spk => (spk.modes||[]).find(m => m.id===spk.active)?.name;
  const rows = [['bass', aA.bass, aB.bass], ['treble', aA.treble, aB.treble], ['directivity', aA.directivity, aB.directivity], ['loudness', aA.loudness, aB.loudness], ['fade-in', aA.fadein, aB.fadein],
    ['ambience', aA.ambience, aB.ambience], ['balance', aA.balance, aB.balance], ['fader', aA.fader, aB.fader], ['compression', aA.compression, aB.compression], ['beamforming', aA.advancedBeamforming, aB.advancedBeamforming],
    ['Beosonic x', num(A.toneTouch?.x), num(B.toneTouch?.x), 0.011], ['Beosonic y', num(A.toneTouch?.y), num(B.toneTouch?.y), 0.011], ['room compensation', A.roomCompensation?.enabled?.value, B.roomCompensation?.enabled?.value],
    ['mode', modeName(prim), modeName(sec)]];
  const miss = v => v===undefined || v===null || (typeof v==='number' && Number.isNaN(v));
  const eq = (x, y, tol=0) => (miss(x) && miss(y)) || (!miss(x) && !miss(y) && (typeof x==='number' && typeof y==='number'? Math.abs(x-y) <= tol : String(x)===String(y)));
  const fv = (k, v) => miss(v)? '–' : typeof v==='boolean'? (v? 'on':'off') : typeof v==='number'? (((k==='bass'||k==='treble') && v>0? '+':'') + (k.startsWith('Beosonic')? v.toFixed(2) : Number.isInteger(v)? v : v.toFixed(2))) : String(v);
  const diffs = rows.filter(([k,x,y,t]) => !eq(x,y,t));
  const tip = 'primary · secondary\n' + rows.map(([k,x,y,t]) => `${eq(x,y,t)? '=' : '≠'} ${k}: ${fv(k,x)} · ${fv(k,y)}`).join('\n') + '\ncompared from the last 5 s state reads';
  if(!diffs.length) return [`settings in sync · ${rows.length} checked`, 'ok', tip];
  return [`differs: ${diffs.slice(0,3).map(([k,x,y]) => `${k}\u00a0${fv(k,x)}\u00a0≠\u00a0${fv(k,y)}`).join(', ')}${diffs.length>3? `, +${diffs.length-3} more` : ''}`, 'warn', tip];
}
// The pair's listening modes, as chips. They are drawn anew only when what a chip shows changes, and the active one is marked in
// place, as in the cards, so a chip chosen with a key keeps the focus. Drawn anew, as for a renamed mode, the chip of the same mode,
// when there still is one, takes the focus back.
function paintPairModes(prim, panel){ const box = $('[data-f="modes"]', panel), mk = JSON.stringify((prim.modes||[]).map(m => [m.id, m.name, m.role, m.features?.directivity?.value]));
  if(mk!==pair.modesKey){ const had = focusedAt(box, ['data-pm']); pair.modesKey = mk; box.innerHTML = (prim.modes||[]).map(m => `<button class="sm ghost" data-pm="${esc(m.id)}" title="role ${esc(m.role)} · directivity ${esc(m.features?.directivity?.value ?? '?')}">${esc(m.name)}</button>`).join(''); focusBack(box, had); scheduleAlign(); }
  $$('[data-pm]', box).forEach(b => setPressed(b, b.dataset.pm===String(prim.active))); }
function updatePairPanel({ prim, sec, st, wS, wP, rP, rS, txfDelta, thrS, thrP, qWord, qCls, qWhy, clock, slS }){
  const panel = $('#w-pair'); const a = prim.assoc || {}; const sp = st?.speakers?.[0] || {}; pair.qClsCur = qCls;
  setF(panel, 'name', a.name || ''); setF(panel, 'hdr', `${(a.primary?.channel||'left')==='left'? 'primary = left' : 'primary = right'} · ${st?.type || '?'}`);
  setF(panel, 'upd', `update ${pair.tick} · ${pair.tickMs} ms · ${hms()}`);
  for(const q of panel.querySelectorAll('[data-f="q"]')){ if(q.textContent!==qWord) q.textContent = qWord; const cn = (q.dataset.cls || 'q') + ' ' + qCls; if(q.className!==cn) q.className = cn; q.dataset.tip = qWhy; q.removeAttribute('title'); }
  setF(panel, 'qwhy', qWhy);
  const fill = (P, spk, w, thr) => {
    const stt = spk?.state, adj = stt?.soundSettings?.adjustments || {}, tt = stt?.soundSettings?.toneTouch, rc = stt?.soundSettings?.roomCompensation, run = rc?.lastRun || {}, pi = spk?.d?.['product/info'] || {}, pr = pi.production || {};
    const [word, cls] = pairWord(spk);
    panel.querySelectorAll(`[data-f="${P}.status"]`).forEach(h => { if(h.textContent!==word) h.textContent = word; if(h.className!=='health '+cls) h.className = 'health ' + cls; });
    const n = spk?.d?.network, wl = n?.wireless, ip = wl?.ipInfo || {}, mode = (spk?.modes||[]).find(m => m.id===spk?.active);
    // glance strip lines
    setItems(panel, P+'.g1', spk? [`vol ${stt?.volume?.level?.level ?? '–'} / ${stt?.volume?.maximum?.level ?? '–'}`, mode? mode.name : '–', stt?.source?.name||'–', stt?.playback?.state?.value||'–', ...(stt?.volume?.muted?.muted? ['MUTED'] : [])] : ['–']);
    setItems(panel, P+'.g2', spk? [`bass ${fmt('bass',adj.bass)} / treble ${fmt('treble',adj.treble)}`, adj.directivity||'?', `loudness ${adj.loudness? 'on':'off'}`, `fade-in ${adj.fadein? 'on':'off'}`, `Beosonic ${tt? `${(+tt.x).toFixed(2)}, ${(+tt.y).toFixed(2)}` : '–'}`] : ['–']);
    setItems(panel, P+'.g3', w? [`${P==='p'? 'home Wi-Fi' : 'link'} ${w.ssid||'?'}`, `${w.rssi?.level ?? '?'} dBm (rated ${w.quality||'?'})`, `${bandOf(w.frequency)} ch ${w.channel ?? '?'}`, ...(P==='s' && thr!=null? [kbps(thr)] : [])] : [spk? 'no radio data yet' : '–']);   // the stream rate joins the line once it is known
    setF(panel, P+'.name', spk? spk.name : 'serial ' + (a.secondary?.serialNumber||'?'));
    panel.querySelectorAll(`.pp-card .nm[data-f="${P}.name"]`).forEach(n => { const cut = n.scrollWidth > n.clientWidth; if(cut && n.dataset.tip!==n.textContent) n.dataset.tip = n.textContent; else if(!cut && n.dataset.tip) delete n.dataset.tip; });   // an ellipsised name is readable on hover
    setF(panel, P+'.reach', spk? (spk.via? `via primary ${spk.via}` : `direct ${spk.ip}`) : '–');
    setF(panel, P+'.serial', `${spk?.serial || '?'} · ${spk?.jid || '?'}`);
    setF(panel, P+'.power', `${stt?.powerState?.value||'?'} · ${stt?.systemState||'?'}`);
    setF(panel, P+'.play', `${stt?.source?.name||'–'} · ${stt?.playback?.state?.value||'–'}${told(stt?.playback?.metadata?.title)? ' · '+told(stt.playback.metadata.title) : ''}`);
    setF(panel, P+'.vol', `${stt?.volume?.level?.level ?? '–'} / max ${stt?.volume?.maximum?.level ?? '–'}${stt?.volume?.muted?.muted? ' · MUTED':''}`);
    setF(panel, P+'.mode', mode? `${mode.name} (id ${mode.id}, ${mode.role})` : (spk?.active ?? '–'));
    setF(panel, P+'.bt', `${fmt('bass',adj.bass)} / ${fmt('treble',adj.treble)}`);
    setF(panel, P+'.dlf', `${adj.directivity||'?'} · ${adj.loudness? 'on':'off'} · ${adj.fadein? 'on':'off'}`);
    setF(panel, P+'.tt', tt? `${(+tt.x).toFixed(2)}, ${(+tt.y).toFixed(2)}` : '–');
    setF(panel, P+'.abf', `${adj.ambience ?? '–'} · ${adj.balance ?? '–'} · ${adj.fader ?? '–'}`);
    setF(panel, P+'.cb', `${adj.compression===false? 'off' : adj.compression ?? '–'} · ${adj.advancedBeamforming ?? '–'}`);
    setF(panel, P+'.rc', rc? `${rc.enabled?.value?'on':'off'} · ${run.state||'?'}${run.error && run.error!=='noError'? ' · '+run.error:''} · ${String(run.timeStamp||'').startsWith('1970')||!run.timeStamp? 'never' : String(run.timeStamp).replace('T',' ').slice(0,19)+' UTC'} · alg ${rc.version?.algorithm ?? '?'}/${rc.version?.coefficients ?? '?'}` : '–');
    setF(panel, P+'.mic', stt?.microphones? `${stt.microphones.microphoneState?.value ?? '?'} · switch ${stt.microphones.microphoneSwitchState?.value ?? '?'}` : '–');
    setF(panel, P+'.sw', `${spk?.d?.softwareupdate?.softwareVersion || '?'} · FEP ${pi.fep?.version || '?'} · touch ${pi.touch?.version || '?'}`);
    const macs = Object.fromEntries((pr.macAddresses?.macAddresses||[]).map(m => [m.name, m.mac]));
    setF(panel, P+'.mac', macs.wlanSta? `${macs.wlanSta} / ${macs.wlanAp1||'?'} ${macs.wlanAp2||''}` : '–');
    setF(panel, P+'.ssid', w? `${w.ssid||'?'} · ${w.bssid||'?'}` : '–');
    setF(panel, P+'.chan', w? `${w.channel ?? '?'} · ${w.frequency ?? '?'} MHz · ${w.bandwidth ?? '?'} MHz` : '–');
    setF(panel, P+'.rssi', w? `${w.rssi?.level ?? '?'} dBm · avg ${w.rssiAverage?.level ?? '?'} · rated ${w.quality||'?'}` : '–');
    setF(panel, P+'.bitrate', w? `${phyRate(w.rxInfo?.bitrate)} / ${phyRate(w.txInfo?.bitrate)}` : '–');
    setF(panel, P+'.thr', thr==null? '–' : kbps(thr));
    setF(panel, P+'.pkts', w? `${w.rxInfo?.packets ?? '?'} / ${w.txInfo?.packets ?? '?'}` : '–');
    setF(panel, P+'.bytes', w? `${fmtB(u32(w.rxInfo?.bytes))} / ${fmtB(u32(w.txInfo?.bytes))}` : '–');
    setF(panel, P+'.txf', w? `${w.txInfo?.failed ?? '?'}` : '–');
    setF(panel, P+'.ip', n? `${ip.ipAddress||'?'} / ${ip.subnetMask||'?'} · gw ${ip.defaultGateway||'?'}` : '–');
    setF(panel, P+'.dns', n? `${ip.preferredDns||'–'} ${ip.alternativeDns||''}${ip.isDhcp===undefined? '' : ` · DHCP ${ip.isDhcp? 'on' : 'off'}`}` : '–');
    setF(panel, P+'.wired', n? `${n.wired?.status?.value||'?'}` : '–'); setF(panel, P+'.ps', wl? (wl.autoPowerSave===undefined? '?' : wl.autoPowerSave? 'on' : 'off') : '–');
    return word;
  };
  const wordP = fill('p', prim, wP, thrP), wordS = fill('s', sec, wS, thrS);
  const pr = st?.roleInfo || {}, sr = slS?.roleInfo || sec?.d?.['speakerlink/status']?.roleInfo || {}, srole = sec?.d?.['speakerlink/role'] || {};
  setF(panel, 'l.assoc', `${a.type||'?'} “${a.name||''}” · primary ${a.primary?.channel||'?'} (${a.primary?.name||''}) · secondary ${a.secondary?.channel||'?'} serial ${a.secondary?.serialNumber||'?'}`);
  setF(panel, 'l.type', st?.type || '?'); setF(panel, 'l.prole', `${pr.role||'?'} · desired ${pr.desired||'?'} · ${pr.channel||'?'}`);
  setF(panel, 'l.srole', slS? `${sr.role||'?'} · desired ${sr.desired||'?'} · ${sr.channel||'?'} · primary ${srole.primary||'?'}` : '–');
  setF(panel, 'l.health', sp.health || '?'); setF(panel, 'l.clock', clock || sr.clockSync || '?');
  setF(panel, 'l.sip', sp.serialNumber? `${sp.ipAddress||'?'} · ${sp.networkType||'?'} · ${sp.productType||'?'} · ${sp.updatedAt? String(sp.updatedAt).replace('T',' ').slice(0,19)+' UTC' : '?'}` : '–');
  setF(panel, 'l.rssi', wS? `${wS.rssi?.level ?? '?'} dBm · avg ${wS.rssiAverage?.level ?? '?'} · rated ${wS.quality||'?'}` : '–');
  setF(panel, 'l.thr', thrS==null? '–' : `${kbps(thrS)} · peak ${kbps(stats(pair.hist.thrS).max)}`);
  setF(panel, 'l.txf', wS? `${txfDelta.toFixed(1)} /s · total ${wS.txInfo?.failed ?? '?'}` : '–');
  const sP = stats(pair.hist.rttP), sS = stats(pair.hist.rttS);
  setF(panel, 'l.rttp', rP==null? '–' : `${rP} ms · ${sP.mean?.toFixed(0)} ± ${sP.sd?.toFixed(0)} ms · max ${sP.max}`);
  setF(panel, 'l.rtts', rS==null? '–' : `${rS} ms · ${sS.mean?.toFixed(0)} ± ${sS.sd?.toFixed(0)} ms · max ${sS.max}`);
  const lat = prim.d['beolink/latency'], bls = prim.d['beolink/settings'];
  setF(panel, 'l.lat', lat? `wired ${lat.wiredMs ?? '?'} ms · wireless ${lat.wirelessMs ?? '?'} ms` : '–'); setF(panel, 'l.bl', bls? `${bls.audioTransport ?? '?'} · ${bls.ptpMode ?? '?'} · retransmissions ${bls.enableRetransmissions? 'on':'off'}` : '–');
  setF(panel, 'l.mon', `${TICK_MS} ms · ${pair.tickMs} ms · ${pair.samples} samples${pair.started? ' · '+Math.round((Date.now()-pair.started)/1000)+' s' : ''}`);
  // derived: which primary AP MAC the secondary's BSSID is, and the home → link band picture
  const macsP = Object.fromEntries((prim.d['product/info']?.production?.macAddresses?.macAddresses||[]).map(m => [m.name, m.mac]));
  let ap = '–'; if(wS?.bssid){ const b = macNorm(wS.bssid), tail = m => (macNorm(m)||'').slice(9); const la = !!((parseInt(String(wS.bssid).split(':')[0],16) || 0) & 0x02);
    const full = ['wlanAp1','wlanAp2'].find(k => macsP[k] && macNorm(macsP[k])===b), part = full || ['wlanAp1','wlanAp2'].find(k => macsP[k] && tail(macsP[k])===tail(wS.bssid));   // the AP rewrites its OUI, the device part stays
    if(part) ap = `BSSID = primary ${part}${la? ' (locally-administered bit set' + (full? ')' : ', OUI rewritten)') : ''}`; else if(macsP.wlanAp1 || macsP.wlanAp2) ap = 'BSSID matches no primary AP MAC'; }
  setF(panel, 'l.ap', ap);
  setF(panel, 'l.band', `${wP? `home ${bandOf(wP.frequency)} ch\u00a0${wP.channel ?? '?'} (${wP.rssi?.level ?? '?'}\u00a0dBm, rx ${phyRate(wP.rxInfo?.bitrate)})` : 'home –'} → ${wS? `link ${bandOf(wS.frequency)} ch\u00a0${wS.channel ?? '?'} · ${wS.bandwidth ?? '?'}\u00a0MHz` : 'link –'}`);
  const [syncTxt, syncCls, syncTip] = syncCheck(prim, sec); const sy = panel.querySelector('[data-f="sync"]'); if(sy){ if(sy.textContent!==syncTxt) sy.textContent = syncTxt; const cn = 'sync ' + syncCls; if(sy.className!==cn) sy.className = cn; sy.dataset.tip = syncTip; }
  setF(panel, 'sp.rssiS', wS? `${wS.rssi?.level ?? '?'} dBm` : '–'); setF(panel, 'sp.rttS', rS==null? '–' : `${rS} ms${CHARTS.rttS.ok(rS)? '' : ' · slow'}`); setF(panel, 'sp.txfS', wS? `${txfDelta.toFixed(1)} /s` : '–'); setF(panel, 'sp.thrS', thrS==null? '–' : kbps(thrS));
  setF(panel, 'bar.sum', barSum(prim, wordP, wordS, a.primary?.channel || 'left'));   // the quality word is already the badge next to the title
  // the charts and the events list are rebuilt only while they can be seen (or once after a reveal); the histories are sampled every tick regardless
  for(const el of panel.querySelectorAll('[data-sp]')){ if(!pair.forceSparks && !visible(el)) continue; const k = el.dataset.sp;
    const spec = CHARTS[k], vals = pair.hist[k]; if(!spec || !vals) continue;
    const html = chart(vals, pair.at[k], pair.now, pair.since, spec); if(el._html!==html){ el._html = html; el.innerHTML = html; }
    const s = stats(vals); if(s.min!==undefined){ const mb = s.max >= 1000, f = v => spec.fmt? (mb? (v/1000).toFixed(2) : v.toFixed(0)) : (k==='txfS'? v.toFixed(1) : v.toFixed(0)), u = spec.fmt? (mb? ' Mbit/s' : ' kbit/s') : spec.unit;
      setF(panel, 'mm.'+k, `min ${f(s.min)} · max ${f(s.max)} · mean ${f(s.mean)}${u}`); } else setF(panel, 'mm.'+k, ''); }
  pair.forceSparks = false;
  paintPairModes(prim, panel);
  paintPairEvents(panel);
  setPressed($('[data-pa="mute"]', panel), !!prim.state?.volume?.muted?.muted);
  $$('[data-pdir]', panel).forEach(b => setPressed(b, b.dataset.pdir===prim.state?.soundSettings?.adjustments?.directivity));
  $$('[data-ploud]', panel).forEach(b => setPressed(b, (b.dataset.ploud==='true')===!!prim.state?.soundSettings?.adjustments?.loudness));
  for(const k of ['volume','bass','treble']){ const r = $(`[data-pk="${k}"]`, panel), v = k==='volume'? prim.state?.volume?.level?.level : prim.state?.soundSettings?.adjustments?.[k];
    if(!r || v===undefined || r.dataset.drag || $(`[data-pst="${k}"]`, panel)?.classList.contains('pending')) continue;
    if(+r.value!==+v) r.value = v; const out = $(`[data-pv="${k}"]`, panel), t = fmt(k, v); if(out && out.textContent!==t) out.textContent = t; }
  const ttP = prim.state?.soundSettings?.toneTouch; if(ttP && pair.padCv && !pair.padDrag){ const tx = +ttP.x||0, ty = +ttP.y||0; const dark = darkScheme(); if(pair.padX!==tx || pair.padY!==ty || pair.padDark!==dark){ pair.padX = tx; pair.padY = ty; pair.padDark = dark; drawPadOn(pair.padCv, tx, ty); } setF(panel, 'tt.x', tx.toFixed(2)); setF(panel, 'tt.y', ty.toFixed(2));
    const ix = $('[data-ptt="x"]', panel), iy = $('[data-ptt="y"]', panel); if(ix && iy && !ix.dataset.dirty && !iy.dataset.dirty && document.activeElement!==ix && document.activeElement!==iy){ ix.value = tx.toFixed(2); iy.value = ty.toFixed(2); } }
  const md = modesDiff(prim, sec), ms = panel.querySelector('[data-f="msync"]'); if(ms){ const who = prim.modes?.length? 'secondary' : 'primary', [txt, cls, tip] = !md? [`modes: ${who} not loaded`, 'dim', `The ${who}’s mode list is not available yet.`] : md.same? [`modes identical · ${(prim.modes||[]).length}`, 'ok', 'Both speakers hold the same listening-mode list.'] : [`modes differ: ${md.missing.length} missing on the secondary, ${md.extra.length} extra`, 'warn', `Primary: ${(prim.modes||[]).map(m => m.name).join(', ')}\nSecondary: ${(sec.modes||[]).map(m => m.name).join(', ')}\nUse “Sync to secondary” in Pair controls.`]; if(ms.textContent!==txt) ms.textContent = txt; const cn = 'sync ' + cls; if(ms.className!==cn) ms.className = cn; ms.dataset.tip = tip; }
}
// 2 Hz while someone can see the pair window; every 5 s while the page is in the background or the window
// is hidden, so the speakers are not polled flat out for nobody.
(async function pairLoop(){ while(true){ const t0 = Date.now(); try { await pairTick(); } catch(e){ log('stereo pair window: '+e.message, 'e'); }
  const idle = document.hidden || $('#w-pair')?.dataset.state==='closed';
  await sleep(Math.max(100, (idle? 5000 : TICK_MS) - (Date.now()-t0))); } })();
