// Card helpers: the room compensation chart, what is playing, the voice and test-sound menus, speech rendering, the clip download count, the Beosonic pad, side and role, ordering, adding and removing speakers, the network scan.
'use strict';

// Room-compensation curves: measured room response, the reference the speaker aims for, and the correction it applies (frequency → gain, dB)
// Measured is solid, reference dashed and correction dotted, in the legend too, so they are told apart without their colours.
function rcChart(res){
  const series = [['measuredResponse',cssVar('--terra'),'measured',[]],['referenceResponse',cssVar('--muted'),'reference',[5,3]],['compensation',cssVar('--olive'),'correction',[1.5,2.5]]].filter(([k]) => Array.isArray(res[k]) && res[k].length);
  const all = series.flatMap(([k]) => res[k]), fs = all.map(p => +p.frequency).filter(f => f > 0), gs = all.map(p => +p.gain).filter(Number.isFinite);
  if(!fs.length || !gs.length) return '';
  const W = 600, H = 150, padL = 34, padR = 16, padT = 8, padB = 18, fmin = Math.min(...fs), fmax = Math.max(...fs), lf = Math.log10(fmin), hf = Math.log10(fmax);
  let gmin = Math.min(...gs), gmax = Math.max(...gs); if(gmax - gmin < 6){ const m = (gmax + gmin) / 2; gmin = m - 3; gmax = m + 3; } gmin = Math.floor(gmin); gmax = Math.ceil(gmax);
  const X = f => padL + (Math.log10(f) - lf) / ((hf - lf) || 1) * (W - padL - padR), Y = g => padT + (gmax - g) / (gmax - gmin) * (H - padT - padB);
  const ticks = [20,50,100,200,500,1000,2000,5000,10000,20000].filter(f => f >= fmin && f <= fmax), step = Math.max(1, Math.round((gmax - gmin) / 4)), gy = []; for(let g = gmin; g <= gmax && gy.length < 10; g += step) gy.push(g);   // capped: beyond 2^53, where doubles skip integers, g += step can leave g unchanged
  const grid = ticks.map(f => `<line x1="${X(f).toFixed(1)}" x2="${X(f).toFixed(1)}" y1="${padT}" y2="${H-padB}" stroke="${cssVar('--line-soft')}"/><text x="${X(f).toFixed(1)}" y="${H-5}" font-size="9" text-anchor="middle" fill="${cssVar('--muted')}">${f >= 1000? f/1000+'k' : f}</text>`).join('')
    + gy.map(g => `<line x1="${padL}" x2="${W-padR}" y1="${Y(g).toFixed(1)}" y2="${Y(g).toFixed(1)}" stroke="${g===0? cssVar('--line') : cssVar('--line-soft')}"/><text x="${padL-3}" y="${(Y(g)+3).toFixed(1)}" font-size="9" text-anchor="end" fill="${cssVar('--muted')}">${g > 0? '+' : ''}${g}</text>`).join('');
  const lines = series.map(([k, col, , dash]) => `<polyline fill="none" stroke="${col}" stroke-width="1.6" stroke-linejoin="round"${dash.length? ` stroke-dasharray="${dash.join(' ')}"` : ''} points="${res[k].filter(p => +p.frequency > 0).map(p => `${X(+p.frequency).toFixed(1)},${Y(+p.gain).toFixed(1)}`).join(' ')}"/>`).join('');
  // role=img: screen readers get one name for the drawing instead of its loose axis numbers
  return `<svg viewBox="0 0 ${W} ${H}" role="img" aria-label="Room compensation curves: ${series.map(([,, n]) => n).join(', ')}; ${gmin > 0? '+' : ''}${gmin} to ${gmax > 0? '+' : ''}${gmax} dB, ${Math.round(fmin)} to ${Math.round(fmax)} Hz">${grid}${lines}</svg><div class="rcleg">${series.map(([k, col, n, dash]) => `<span><i style="background:${dash.length? `repeating-linear-gradient(90deg,${col} 0 ${dash[0]}px,transparent 0 ${dash[0] + dash[1]}px)` : col}"></i>${n} (${res[k].length} points)</span>`).join('')}<span>x: Hz, log · y: dB</span></div>`;
}
// what is playing, and whether it is a given preset (same source + the station/track name in the metadata)
const nowText = st => { const src = st?.source?.name || st?.source?.id || '–', md = st?.playback?.metadata || {}, ps = st?.playback?.state?.value || '–', title = told(md.title), artist = told(md.artistName); return `${src} · ${ps}${title? ' · '+(artist && artist!==title? artist+' — ' : '')+title : artist? ' · '+artist : ''}`; };
function presetPlaying(st, p){ const c = p?.content; if(!c?.contentUri || !st) return false; const src = st.source?.id, md = st.playback?.metadata || {}; if(c.source?.value && src && c.source.value!==src) return false; if(st.playback?.state?.value==='stopped') return false;
  const title = String(p.title || c.label || '').trim().toLowerCase(); const uriId = String(c.contentUri).split('://')[1] || ''; const cand = [md.title, md.albumName, md.artistName, md.id, md.sourceInternalId].filter(Boolean).map(x => String(x).trim().toLowerCase());
  return cand.some(x => (title && (x===title || x.includes(title))) || (uriId && x.includes(uriId))); }
// media selects (voice for Speak, test sounds for the overlay) follow /info: called for every card each time /info is read, and rebuilt only
// when the list differs from what the select holds. The user's choice stays while it is still in the list; a voice the user never changed
// follows the default voice of the app's Settings.
function fillMediaSelects(el){
  const fill = (sel, values, first, def) => { if(!sel) return; const key = values.join('\n') + '|' + def; if(sel.dataset.filled===key) return;
    const cur = sel.value, own = sel.dataset.filled!==undefined && cur!==(sel.dataset.def ?? ''); sel.dataset.filled = key; sel.dataset.def = def;
    sel.innerHTML = first + values.map(v => `<option>${esc(v)}</option>`).join(''); sel.value = own && values.includes(cur)? cur : def; };
  const voices = INFO.voices?.length? INFO.voices : INFO.voice? [INFO.voice] : [];
  if(voices.length) fill($('[data-tts="voice"]', el), voices, '', voices.includes(INFO.voice)? INFO.voice : voices[0]);
  if(Array.isArray(INFO.media_files)) fill($('[data-ovsel]', el), INFO.media_files, '<option value="">test sound…</option>', ''); }
// Reset aborts the rendering like any other request in flight.
async function sayRender(text, voice){ const ctl = new AbortController(); INFLIGHT.add(ctl);
  try { const r = await fetch('/say', { method:'POST', headers:{ 'content-type':'application/json' }, body: JSON.stringify({ text, voice }), signal: ctl.signal }); const d = await r.json().catch(() => ({})); if(!r.ok) throw new Error(d.error || `HTTP ${r.status}`); return d; }
  finally { INFLIGHT.delete(ctl); } }
// A clip served by this Mac: its file name, or null for any other URL.
const ourClip = url => INFO.media_base && String(url).startsWith(INFO.media_base + '/')? String(url).slice(INFO.media_base.length + 1) : null;
// How often the speakers downloaded a clip since t0, from the app's media log. Only a GET that was answered counts: a speaker's HEAD probe
// fetches nothing. The log cannot tell two speakers of a pair apart for certain, so callers count downloads, one per speaker asked.
async function mediaDownloads(t0, file){ const d = await (await fetch(`/media/recent?since=${t0}`)).json(); return (d.items||[]).filter(x => String(x.path).endsWith('/'+file) && x.status < 400 && x.method!=='HEAD').length; }
// Beosonic pad drawing, shared by the cards and the pair panel
const cssVar = n => getComputedStyle(document.documentElement).getPropertyValue(n).trim();
function drawPadOn(cv, x, y){
  const c = cv.getContext('2d'), W = cv.width; c.clearRect(0,0,W,W);
  c.fillStyle = cssVar('--k-fffaf0'); c.fillRect(0,0,W,W); c.strokeStyle = cssVar('--line'); c.lineWidth = 2; c.beginPath(); c.moveTo(W/2,0); c.lineTo(W/2,W); c.moveTo(0,W/2); c.lineTo(W,W/2); c.stroke();
  c.fillStyle = cssVar('--muted'); c.font = '22px Figtree, sans-serif'; c.textAlign = 'center';
  c.fillText('energetic', W/2, 26); c.fillText('relaxed', W/2, W-12); c.save(); c.translate(16, W/2); c.rotate(-Math.PI/2); c.fillText('warm', 0, 6); c.restore(); c.save(); c.translate(W-20, W/2); c.rotate(Math.PI/2); c.fillText('bright', 0, 6); c.restore();
  const px = (x+1)/2*W, py = (1-y)/2*W; c.fillStyle = cssVar('--terra'); c.beginPath(); c.arc(px, py, 12, 0, Math.PI*2); c.fill();
}
// ---- physical side of a speaker: pair channels first, then speakerlink channel, then the name
function sideOf(sp){
  const a = sp.assoc;
  if(a && a.type==='stereo'){   // the primary's association carries both channels; a secondary's own association only says type "secondary"
    if(sp.serial && a.secondary?.serialNumber && String(a.secondary.serialNumber)===String(sp.serial)) { if(a.secondary.channel) return a.secondary.channel; }
    else if(a.primary?.channel) return a.primary.channel;
  }
  const ch = sp.d?.['speakerlink/status']?.roleInfo?.channel; if(ch==='left' || ch==='right') return ch;
  const m = /\b(left|right)\b/i.exec(sp.name || ''); if(m) return m[1].toLowerCase();
  return null;
}
function roleOf(sp){
  const r = sp.d?.['speakerlink/status']?.roleInfo?.role; if(r==='primary' || r==='secondary') return r;   // the speaker's own status is authoritative
  const a = sp.assoc;
  if(a && a.type!=='standalone') return (sp.serial && a.secondary?.serialNumber && String(a.secondary.serialNumber)===String(sp.serial))? 'secondary' : 'primary';
  return null;
}
function orderCards(){
  const grid = $('#grid'); const rank = { left:0, right:1, null:2 };   // the pair's two cards stay adjacent; a card of unknown side goes after them
  const list = [...speakers.values()].map((sp, i) => ({ sp, i, side: sideOf(sp) }));
  for(const {sp, side} of list){ const m = $('.side-mark', sp.el); if(m){ m.textContent = side==='left'? 'L' : side==='right'? 'R' : ''; m.classList.toggle('on', !!side); }
    const r = roleOf(sp), rm = $('.role-mark', sp.el); if(rm){ rm.className = 'role-mark ' + (r||''); $('.rm-f', rm).textContent = r? r.toUpperCase() : ''; $('.rm-s', rm).textContent = r==='primary'? 'PRI' : r==='secondary'? 'SEC' : ''; } }
  // a LAN card whose speaker is now a secondary (reachable through a primary) is redundant while the proxy card is online. Hidden with
  // the focus in it or on its chip, it gives the focus to the proxy card's title, or else as focusAway does.
  for(const {sp} of list){ if(sp.via || !sp.serial) continue; const twin = [...speakers.values()].find(o => o.via && o.online && String(o.serial)===String(sp.serial));
    const hide = !!twin && !sp.online; const was = sp.el.classList.contains('twin'); if(hide && !was) log(`${sp.base}: paired as secondary, now shown as “${twin.name}” via ${twin.via} — hiding the direct card`, 'w');
    const ae = document.activeElement, had = hide && !was && !!ae && (sp.el.contains(ae) || ae.dataset?.dock==='spk:'+sp.base);
    sp.el.classList.toggle('twin', hide); if(was!==hide) dockRender(); if(had) focusAway(twin); }
  list.sort((x, y) => (rank[x.side] - rank[y.side]) || (x.i - y.i));
  const want = list.map(x => x.sp.el);
  if(want.every((el, i) => grid.children[i]===el)) return;   // already in order: no DOM move, so nothing being edited loses focus
  const ae = document.activeElement, editing = !!ae && ae.matches('input,select,textarea') && grid.contains(ae);
  if(editing && !grid.moveBefore) return;   // a plain re-append would blur the field being edited and the next paint would overwrite it — retry on a later paint
  for(const el of want){ try { if(grid.moveBefore){ grid.moveBefore(el, null); continue; } } catch {} grid.appendChild(el); }   // moveBefore keeps focus and state; order = left, right, unknown
  // Appending a card again drops the focus from the control in it. That control takes it back, without scrolling, as with moveBefore.
  if(ae!==document.activeElement && grid.contains(ae)) ae.focus({ preventScroll:true });
}
function refreshAll(){ speakers.forEach(s => s.refetch()); }
function persist(){ store.set([...speakers.keys()].filter(b => !b.includes('/proxy/'))); updateSetupSum(); $('#setuphint').hidden = speakers.size > 0; }
// A base is an IPv4 address on a private or link-local network, or one with the proxy path of a paired secondary. The app
// talks to nothing else (SpeakerAPI.isSpeakerAddress), so anything else is refused here, where the reason can be shown.
const PRIVATE_RE = /^(10\.|192\.168\.|169\.254\.|172\.(1[6-9]|2\d|3[01])\.)/;
const BASE_RE = /^((25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.){3}(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(\/proxy\/[A-Za-z0-9_-]{1,64})?$/;
// opts.reveal: only the Add button and a scan chip scroll the new card into view; startup and discoverSecondaries() add silently
function addSpeaker(base, opts={}){ base = String(base).trim().replace(/^https?:\/\//i,'').replace(/\/+$/,''); if(!base) return undefined;
  if(speakers.has(base)){ if(opts.reveal) setWin('spk:'+base, 'open', { reveal:true }); return speakers.get(base); }   // Add for a speaker whose card is hidden or minimised shows it
  if(!BASE_RE.test(base) || !PRIVATE_RE.test(base)){ log(`not a speaker address: ${base}`, 'e'); return undefined; } const s = new Speaker(base); speakers.set(base, s); persist(); dockRender(); s.check(); if(opts.reveal) setWin('spk:'+base, 'open', { user:false, reveal:true }); return s; }
// Set once a card has left the list (fromApp).
let cardRemoved = false;
function removeSpeaker(base){
  // A paired secondary is reached through its primary, so forgetting the primary forgets it too.
  const doomed = [base, ...[...speakers.values()].filter(s => s.via && s.via===speakers.get(base)?.ip && s.base!==base).map(s => s.base)];
  const cards = [...$('#grid').children], gone = doomed.map(b => speakers.get(b)?.el), i = cards.findIndex(c => gone.includes(c) && c.contains(document.activeElement));
  for(const b of doomed){ speakers.get(b)?.close(); speakers.delete(b); UI.del('spk:'+b); }
  cardRemoved = true; persist(); orderCards(); dockRender(); suggestPairing();   // orderCards: a direct card hidden behind a forgotten secondary's shows again
  // A card removed with the focus in it, as after Forget pressed with a key, takes the focus with it. The first of these that can take
  // it then does: the titles of the cards after it, nearest first, then of those before it, nearest first, then Setup's title and
  // Setup's chip in the Hidden strip.
  if(i >= 0) focusFirst([...cards.slice(i + 1), ...cards.slice(0, i).reverse()].filter(c => !gone.includes(c)).map(c => $('.win-title', c)).concat($('#w-setup .win-title'), $('#dock [data-dock="setup"]')));
}
// What the page takes on, at each /info read, from the speakers saved in the app: all of them while it has no speakers of its
// own and no card has left its list since it loaded. The app's first sweep can save them after the page opened, and a list
// emptied with Forget stays empty. Secondaries are found through their primary.
const fromApp = (saved, own, removed) => own || removed || !Array.isArray(saved)? [] : saved.filter(b => typeof b==='string' && !b.includes('/proxy/'));
// A card that was forgotten while one of its requests was in flight must not write anything back.
const isCurrent = sp => speakers.get(sp.base)===sp;
setInterval(() => speakers.forEach(s => s.check()), 5000);
setInterval(() => { const p = $$('.st.pending'); p.forEach(b => { const secs = Math.round((Date.now() - (+b.dataset.since||Date.now()))/1000); if(secs>=1) b.textContent = `${b.dataset.base||'working…'} ${secs} s`; }); if(p.length) scheduleAlign(); }, 1000);
$('#reset').onclick = resetAll;
$('#add').onclick = () => { const v = $('#ip').value.trim(); if(!v) return; if(!addSpeaker(v, { reveal:true })){ alert('Not a speaker address. Enter an address on your own network, such as 192.168.1.20 (10.x, 172.16–31.x, 192.168.x or 169.254.x).'); return; } $('#ip').value=''; };
$('#ip').addEventListener('keydown', e => { if(e.key==='Enter') $('#add').click(); });
$('#refresh').onclick = () => speakers.forEach(s => s.load());
// The addresses a sweep of cidr probes, in order, as numbers: those Scanner.sweepHosts lists. That is every address of a /31 or a /32,
// and all but the network and broadcast addresses of a larger subnet. An address with a prefix length stands for its subnet. Nothing
// for anything that is no subnet in CIDR form or is larger than a /20, which a sweep never takes.
function sweepHosts(cidr){
  const m = /^(\d+)\.(\d+)\.(\d+)\.(\d+)\/(\d+)$/.exec(cidr) || [], o = m.slice(1, 5).map(Number), bits = +m[5], size = 2 ** (32 - bits);
  if(o.length < 4 || o.some(x => x > 255) || !(bits >= 20 && bits <= 32)) return [];
  const addr = o.reduce((v, x) => v * 256 + x, 0), first = addr - addr % size;
  return Array.from({ length: size > 2? size - 2 : size }, (_, i) => first + i + (size > 2? 1 : 0));
}
async function scanNetwork(){
  const btn = $('#scan'), st = $('#scanstat'), box = $('#scanres'), win = $('#w-scan'), prog = $('#scanprog'), grid = $('#scangrid'); if(markedOff(btn)) return; setDisabled(btn, true); setDisabled($('#scanagain'), true); st.textContent = 'scanning…'; const t0 = Date.now();
  const F = (f, v) => setF(win, f, v), bar = win.querySelector('[data-f="scan.bar"]'), cells = new Map(), chips = new Map();
  const paint = (ip, cls, text) => { const c = cells.get(ip); if(c){ c.className = cls; if(text!==undefined && c._row){ const f = c._row._f, sp = document.createElement('span'); sp.innerHTML = `<b class="${cls}">■</b> ${esc(ip)}${text? ' '+esc(text) : ''}`; sp.style.marginRight = '10px'; f.appendChild(sp); f.title = f.textContent; } } };
  const chip = (ip, html, cls, tip) => { let c = chips.get(ip); if(!c){ c = document.createElement('span'); c.style.cssText = 'display:inline-flex;gap:8px;align-items:center;padding:6px 10px'; chips.set(ip, c); box.appendChild(c); } c.className = 'stamp ' + cls; c.innerHTML = `<span>${html}</span>`; if(tip) c.dataset.tip = tip; else delete c.dataset.tip; return c; };
  const q = $('#cidr').value.trim(); let nHosts = 0, nOpen = 0, nFound = 0, nOther = 0, cidr = q || INFO.cidr || 'the local subnet';
  box.innerHTML = ''; grid.innerHTML = ''; prog.hidden = false; F('scan.phase', 'Starting…'); F('scan.detail', ''); bar.style.width = '0%'; bar.parentElement.classList.remove('busy');
  win.dataset.present = '1'; setWin('scan', 'open', { user:false, reveal:true }); F('scan.sum', `scanning ${cidr}…`);
  const ctl = new AbortController(); INFLIGHT.add(ctl);
  try {
    const r = await fetch('/scan/stream' + (q? '?cidr='+encodeURIComponent(q) : ''), { signal: ctl.signal }); if(!r.ok || !r.body) throw new Error('HTTP ' + r.status);
    const reader = r.body.getReader(), dec = new TextDecoder(); let buf = '', doneEv = null;
    const handle = ev => {
      switch(ev.ev){
        case 'start': { nHosts = ev.hosts; cidr = ev.cidr; const hosts = sweepHosts(cidr), last = hosts.at(-1), frag = document.createDocumentFragment();
          const PER = 64; let row = null;   // 64 columns per row (a /24 = 4 rows); a cell sits in the column of its last octet, so every row lines up
          for(const v of hosts){ const o = v & 255, ip = [v>>>24, (v>>>16)&255, (v>>>8)&255, o].join('.'), c = document.createElement('i'); c.dataset.tip = ip; cells.set(ip, c);
            if(!row || o % PER === 0){ const base = ip.replace(/\.\d+$/, ''), lo = o - (o % PER), hi = Math.min(v - o + lo + PER - 1, last) & 255;   // row range: its first address … the last address of the row or of the sweep
              const l = document.createElement('span'); l.className = 'rl'; l.textContent = hi===o? ip : `${base}.${o} – ${hi}`; row = document.createElement('div'); row.className = 'rr'; const f = document.createElement('span'); f.className = 'rf'; row._f = f; frag.append(l, row, f); }
            c.style.gridColumn = String((o % PER) + 1); row.appendChild(c); c._row = row; }
          grid.appendChild(frag); F('scan.sum', `scanning ${cidr}…`); F('scan.phase', `Phase 1 of 2 — sweeping ${cidr}`); F('scan.detail', `${nHosts} address${nHosts===1?'':'es'} · TCP port 80 · ${ev.parallel} in parallel · ${ev.port_timeout} s per host`); break; }
        case 'open': { nOpen++; paint(ev.ip, 'open'); chip(ev.ip, `<b>${esc(ev.ip)}</b> · port 80 open · identifying…`, 'pending', 'Answers on TCP port 80; the Mozart API is being asked who it is.'); break; }
        case 'progress': { for(const ip of ev.closed||[]) paint(ip, 'no'); const pct = nHosts? Math.round(ev.done/nHosts*100) : 0; bar.style.width = pct + '%'; F('scan.detail', `${ev.done} / ${nHosts} address${nHosts===1?'':'es'} · ${nOpen} answering on port 80 · ${ev.secs} s`); st.textContent = `scanning… ${pct}%`; break; }
        case 'identify': { F('scan.phase', `Phase 2 of 2 — identifying ${ev.hosts.length} host${ev.hosts.length===1?'':'s'} with port 80 open`); F('scan.detail', ev.hosts.length? `asking ${ev.hosts.join(', ')} who ${ev.hosts.length===1? 'it is' : 'they are'}` : 'nothing answered on port 80'); bar.style.width = '100%'; if(ev.hosts.length) bar.parentElement.classList.add('busy'); break; }
        case 'found': { nFound++; const silent = ev.api!=='ok'; paint(ev.ip, silent? 'silent' : 'bo', ev.name || ev.model); if(ev.serial) serials.set(ev.ip, ev.serial);
          const c = chip(ev.ip, `<b>${esc(ev.name || ev.model)}</b> · ${esc(ev.ip)}${ev.serial? ' · serial '+esc(ev.serial):''}${ev.mac? ' · '+esc(ev.mac):''}${silent? ' · <span style="color:var(--err-t)">API not responding</span>':''}`, silent? 'silent' : '', ev.jid || 'Port 80 open and a Bang & Olufsen MAC, but the Mozart API did not answer. Switch the speaker off and on.');
          const b = document.createElement('button'); b.className = 'sm'; b.textContent = speakers.has(ev.ip)? 'added' : 'Add'; b.disabled = speakers.has(ev.ip); b.onclick = () => { addSpeaker(ev.ip, { reveal:true }); b.textContent = 'added'; setDisabled(b, true); }; c.appendChild(b); break; }
        case 'other': { nOther++; paint(ev.ip, 'other', '');   // beside its row the address is enough; the chip below says why it is no speaker
          chip(ev.ip, `${esc(ev.ip)} · ${esc(ev.why)}${ev.mac? ' · '+esc(ev.mac):''}`, 'other', 'Not a Bang & Olufsen speaker.'); break; }
        case 'error': throw new Error(ev.error);
        case 'done': doneEv = ev; break;
      }
    };
    while(true){ const { value, done } = await reader.read(); if(done) break; buf += dec.decode(value, { stream:true }); let i; while((i = buf.indexOf('\n')) >= 0){ const line = buf.slice(0, i).trim(); buf = buf.slice(i+1); if(line) handle(JSON.parse(line)); } }
    if(buf.trim()) handle(JSON.parse(buf));
    if(!doneEv) throw new Error('the scan stream ended early');
    const secs = doneEv.secs ?? ((Date.now()-t0)/1000).toFixed(1); bar.parentElement.classList.remove('busy'); bar.style.width = '100%';
    F('scan.phase', `Done — ${nFound} Bang & Olufsen device${nFound===1?'':'s'} on ${cidr}`); F('scan.detail', `${doneEv.hosts} address${doneEv.hosts===1?'':'es'} swept · ${doneEv.open} answered on port 80 · ${nOther} other web server${nOther===1?'':'s'} · ${secs} s · ${hms()}`);
    st.textContent = `${cidr}: ${nFound} device${nFound===1?'':'s'} in ${secs} s · ${hms()}`; announce('Scan ' + st.textContent); log(`scan ${cidr}: ${nFound} device${nFound===1?'':'s'}, ${doneEv.open} host${doneEv.open===1?'':'s'} on port 80, ${secs} s`, 'g');
    lastScanAt = hms(); F('scan.sum', `${cidr} · ${nFound} device${nFound===1?'':'s'} · ${doneEv.open} on port 80 · ${secs} s · ${hms()}`);
    if(!nFound && !nOther) box.innerHTML = '<span class="sub" style="margin:0">No Bang &amp; Olufsen speakers found on this subnet.</span>';
  } catch(e){ const rst = e==='reset' || e?.name==='AbortError', msg = e?.message || String(e), what = rst? 'scan cancelled by Reset' : 'scan failed: ' + msg; st.textContent = what; announce(st.textContent); log(what, rst? 'w' : 'e'); bar.parentElement.classList.remove('busy');
    lastScanAt = hms(); F('scan.sum', what); F('scan.phase', rst? 'Scan cancelled by Reset' : 'Scan failed'); F('scan.detail', rst? '' : msg); }
  finally { INFLIGHT.delete(ctl); setDisabled(btn, false); setDisabled($('#scanagain'), false); updateSetupSum(); }
}
$('#scan').onclick = scanNetwork;
