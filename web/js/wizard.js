// The pairing wizard.
'use strict';

const wiz = { a:null, b:null, sideA:null, base:'Beolab 8', vol:50, step:1, abort:false, running:false, opener:null };
async function openWizard(preselect){
  wiz.step = 1; wiz.sideA = null; wiz.vol = Math.min(60, Math.max(5, testVol())); wiz.opener = document.activeElement; $$('section.win, #grid').forEach(el => el.inert = true);   // Tab stays inside the modal (the header remains reachable)
  $('#wiz').classList.add('on'); wizSteps(); $('#wizbody').innerHTML = '<p class="sub">Checking the speakers…</p>';
  // The association cached at load can be minutes old. Read it fresh, or the wizard offers a speaker that is still (half) paired
  // and posts a second association against it.
  await refreshAssociations(); if(!$('#wiz').classList.contains('on')) return;
  const cands = standaloneOnline(); wiz.a = preselect && cands.includes(preselect)? preselect : cands[0] || null; wiz.b = cands.find(s => s!==wiz.a) || null;
  renderWiz();
}
async function refreshAssociations(){
  await Promise.all([...speakers.values()].filter(s => !s.via && s.online && s.loaded).map(async s => {
    try { s.assoc = await s.readD('speakerlink/association'); if(s.assoc?.type!=='standalone') await s.readD('speakerlink/secondaries'); } catch {} }));
}
// A primary whose association is not standalone: "already paired" when its secondary is connected, "stuck" when it never joined.
function renderUnpairOffer(body, prim){
  const serial = prim.assoc?.secondary?.serialNumber? String(prim.assoc.secondary.serialNumber) : null;
  // a card that has loaded carries the real name; an offline card that never loaded is still named by its address
  const cards = serial? [...speakers.values()].filter(s => String(s.serial)===serial && (s.via===prim.ip || !s.via)) : [];
  const other = (cards.find(s => s.via && s.loaded) || cards.find(s => s.loaded))?.name || 'the other speaker';
  const joined = !!serial && (prim.d['speakerlink/secondaries']||[]).some(x => String(x.serialNumber)===serial);
  // LAN cards other than the pair's that are still being checked or loaded are counted when, with those found not paired, they make two
  // or more: two of those could then be paired instead. A LAN card with the secondary's serial number is one of the pair's.
  const pending = notLoadedYet().filter(s => !cards.includes(s)).length, found = standaloneOnline().filter(s => !cards.includes(s)).length;
  body.innerHTML = `<p class="lead">${joined? `<b>${esc(prim.name)}</b> and <b>${esc(other)}</b> are already paired.` : `<b>${esc(prim.name)}</b> is set up as a pair, but <b>${esc(other)}</b> never joined it.`}</p>
    <p class="sub">Click Unpair. The wizard continues on its own when both speakers are back.</p>${pending && found + pending >= 2? `<p class="sub">Still being checked or loaded: ${pending}. To pair other speakers instead, open Pair speakers… again in a few seconds.</p>` : ''}
    <div class="row"><button class="big" id="wunpair">Unpair</button><button class="ghost" data-wiz-close>Cancel</button></div><div class="prog" id="wprog"></div>`;
  $('#wunpair').onclick = () => unpairThenContinue(prim, serial, other);
}
async function unpairThenContinue(prim, serial, other){
  const prog = $('#wprog'), btn = $('#wunpair'); if(wiz.running || !prog) return;
  wiz.running = true; wiz.abort = false; const gen = RESET_GEN; btn.disabled = true;
  const alive = () => !wiz.abort && gen===RESET_GEN && document.contains(prog);
  const line = (t, cls) => { const d = document.createElement('div'); prog.appendChild(d); set(d, t, cls); return d; };
  // Screen readers hear each new line and each outcome (announce); a running line that only counts its seconds up is not read again.
  const set = (d, t, cls) => { if(cls!=='run' || d.className!=='run') announce(t); d.className = cls; d.textContent = `${hms()}  ${t}`; };
  // After a Reset the line that was running stops spinning, and one more says why the wizard stopped. A closed wizard is left alone.
  const stop = () => { if(document.contains(prog) && $('#wiz').classList.contains('on')){ $$('.run', prog).forEach(d => { d.className = 'bad'; }); line('Cancelled by Reset. Open Pair speakers… again to see where the pair stands.', 'bad'); } };
  try {
    let l = line('Unpairing…', 'run'); log(`pairing: unpair ${prim.name} (${prim.ip}) before pairing again`);
    const ok = await prim.unpair(); if(!alive()) return stop();
    if(!ok){ set(l, 'Unpairing failed. Click Unpair to try again.', 'bad'); btn.disabled = false; return; }
    set(l, `${prim.name} is no longer paired`, 'ok');
    let back = null;
    if(serial){
      l = line(`Waiting for ${other} to reconnect to your Wi-Fi…`, 'run');
      back = await waitForStandalone(serial, alive, s => set(l, `Waiting for ${other} to reconnect to your Wi-Fi… ${s} s`, 'run'));
      if(!alive()) return stop();
      if(!back){ set(l, `${other} did not come back within two minutes. Switch it off and on, then click Pair speakers… again.`, 'bad'); return; }
      set(l, `${back.name} is back on your Wi-Fi`, 'ok');
    }
    await sleep(700); if(!alive()) return stop();
    const cands = standaloneOnline(); wiz.a = cands.includes(prim)? prim : cands[0] || null; wiz.b = back && cands.includes(back)? back : cands.find(s => s!==wiz.a) || null;
    wiz.running = false; wiz.step = 1; renderWiz();
  } finally { wiz.running = false; }
}
// After an unpair the secondary rejoins the home Wi-Fi, possibly at a new address: wait for a standalone card with its serial,
// and while none answers on a known address, look for it with a network scan: the first after 20 s, then again 20 s after each
// scan that did not find it (a speaker can take longer than one scan to rejoin).
async function waitForStandalone(serial, alive, tick){
  const t0 = Date.now(); let nextScan = t0 + 20000;
  while(alive() && Date.now()-t0 < 120000){
    const sp = [...speakers.values()].find(s => !s.via && String(s.serial)===serial && s.online && s.loaded);
    if(sp){ try { sp.assoc = await sp.readD('speakerlink/association'); } catch {} if(sp.assoc?.type==='standalone') return sp; }
    if(!sp && Date.now() >= nextScan){ const ip = await findIpBySerial(serial, alive); nextScan = Date.now() + 20000; if(!alive()) return null;
      if(ip && !speakers.has(ip)){ for(const [b, s] of [...speakers]) if(!s.via && String(s.serial)===serial) removeSpeaker(b); addSpeaker(ip); log(`pairing: serial ${serial} found at ${ip}`, 'g'); } }
    tick(Math.round((Date.now()-t0)/1000)); await sleep(3000);
  }
  return null;
}
async function findIpBySerial(serial, alive){
  const ctl = new AbortController(); INFLIGHT.add(ctl);
  try {
    const r = await fetch('/scan/stream', { signal: ctl.signal }); if(!r.ok || !r.body) return null;
    const reader = r.body.getReader(), dec = new TextDecoder(); let buf = '';
    while(alive()){ const { value, done } = await reader.read(); if(done) break; buf += dec.decode(value, { stream:true }); let i;
      while((i = buf.indexOf('\n')) >= 0){ const s = buf.slice(0, i).trim(); buf = buf.slice(i+1); let ev; try { ev = JSON.parse(s); } catch { continue; }
        if(ev.ev==='found' && ev.api==='ok' && String(ev.serial)===serial){ ctl.abort('found'); return ev.ip; } } }
    return null;
  } catch { return null; } finally { INFLIGHT.delete(ctl); }
}
// The focus goes back to the control that had it when the wizard opened. It is not moved when that was the page itself, as after a
// click: WebKit focuses no button on a click. That control can be gone or hidden by then, as the pairing notice is drawn again or
// withdrawn when the speakers change. The first of these that can take the focus then takes it: the notice's Pair speakers…, the one
// in Setup, Setup's title and Setup's chip in the Hidden strip.
function closeWizard(){ $('#wiz').classList.remove('on'); $$('section.win, #grid').forEach(el => el.inert = false);
  if(wiz.opener && wiz.opener!==document.body) focusFirst([wiz.opener, $('#bannerbody [data-b="go"]'), $('#pairbtn'), $('#w-setup .win-title'), $('#dock [data-dock="setup"]')]); }
// ×, Esc and the backdrop go through here: a running pairing asks first, then aborts exactly like Reset
function wizClose(){ if(wiz.running){ if(!confirm('Pairing is in progress. Stop it and close? Every request in flight on this page is cancelled.')) return; wiz.abort = true; resetAll(); } closeWizard(); }
function wizSteps(){ $$('#wiz .steps span').forEach(s => { const n = +s.dataset.step; s.className = n===wiz.step? 'on' : n<wiz.step? 'done' : ''; if(n===wiz.step) s.setAttribute('aria-current', 'step'); else s.removeAttribute('aria-current'); }); }
// Test sound: a clip the speaker fetches from this Mac. There is no fallback to the speaker's own
// text-to-speech, because B&O renders that online.
// The clip for one speaker and the words that describe it: spoken when that clip exists, beeps otherwise.
function wizClip(letter){ const l = letter.toLowerCase(), spoken = `speaker-${l}.wav`;
  return (INFO.media_files||[]).includes(spoken)? { file:spoken, what:`“This is speaker ${letter}”` } : { file:`beep-${l}.wav`, what: letter==='A'? 'one beep' : letter==='B'? 'two beeps' : 'three beeps' }; }
async function say(sp, letter){
  if(!INFO.media_base) throw new Error('test sounds are unavailable: check the port and the LAN address in the app’s Settings › Sound tests');
  return api(sp.base, 'POST', 'overlay/play', { uri:{ location:`${INFO.media_base}/${wizClip(letter).file}` }, volumeAbsolute: wiz.vol }, 30000);
}
// Every step replaces the dialog's content, and with it the control that had focus. Focus goes to the step's first control, so Tab
// continues inside the dialog instead of starting again in the page header. When that control is the step's main action (Pair now,
// Unpair, Done) the dialog body takes the focus instead: a key still held from the previous step must not press it.
function renderWiz(){ renderWizStep(); if(!$('#wiz').classList.contains('on')) return;
  const body = $('#wizbody'), first = body.querySelector('select, input, button:not([disabled])');
  if(first && !first.classList.contains('big')) first.focus({ preventScroll:true }); else { body.tabIndex = -1; body.focus({ preventScroll:true }); } }
// A running pairing that is cancelled or fails removes Cancel, and Pair now too after a failed join, without drawing the step again.
// A control removed while it has the focus would leave the focus on the page, outside the dialog, so the dialog body takes it first.
function wizRemove(...els){ if(els.includes(document.activeElement)){ const body = $('#wizbody'); body.tabIndex = -1; body.focus({ preventScroll:true }); } els.forEach(el => el?.remove()); }
function renderWizStep(){
  wizSteps(); const body = $('#wizbody'); const cands = standaloneOnline(); scheduleAlign();
  if(wiz.step===1){
    if(cands.length < 2){
      const prim = [...speakers.values()].find(s => s.online && s.loaded && s.assoc && s.assoc.type!=='standalone' && !s.isSecondary());   // a pair is unpaired on its primary
      if(prim){ renderUnpairOffer(body, prim); return; }
      const pending = notLoadedYet().length;
      body.innerHTML = `<p>Pairing needs two speakers that are switched on and not paired. Found: ${cands.length}.${pending? ` Still being checked or loaded: ${pending}. Open Pair speakers… again in a few seconds.` : ''}</p><div class="row"><button class="ghost" data-wiz-close>Close</button></div>`; return; }
    const opts = sel => cands.map(s => `<option value="${esc(s.base)}"${sel===s?' selected':''}>${esc(s.name)} · ${esc(s.ip)}</option>`).join('');
    body.innerHTML = `<p>Pick the two speakers. Then the wizard plays a voice test on each so you can say which one stands on the <b>left</b>.</p>
      <div class="row"><label for="wa">Speaker A</label><select id="wa">${opts(wiz.a)}</select></div>
      <div class="row"><label for="wb">Speaker B</label><select id="wb">${opts(wiz.b)}</select></div>
      <div class="row"><label for="wname">Pair name</label><input type="text" id="wname" value="${esc(wiz.base)}" style="width:200px"> <span class="sub" id="whint"></span></div>
      <div class="row"><label for="wvol">Test volume</label><input type="number" id="wvol" min="5" max="60" value="${wiz.vol}"></div>
      <div class="row"><button class="big" id="wnext">Play test on A →</button><button class="ghost" data-wiz-close>Cancel</button></div>`;
    // the names the speakers will get follow the pair name as it is typed; an empty field falls back to the name the Next button uses
    const hint = () => { const b = $('#wname').value.trim() || 'Beolab 8'; $('#whint').textContent = `speakers become “${b} Left” and “${b} Right”`; scheduleAlign(); };
    $('#wname').oninput = hint; hint();
    $('#wnext').onclick = async () => { wiz.a = speakers.get($('#wa').value); wiz.b = speakers.get($('#wb').value); wiz.base = $('#wname').value.trim() || 'Beolab 8'; const vi = $('#wvol'); wiz.vol = Math.min(+vi.max, Math.max(+vi.min, +vi.value || testVol()));
      if(wiz.a===wiz.b){ alert('Pick two different speakers.'); return; } wiz.step = 2; renderWiz(); };
  } else if(wiz.step===2 || wiz.step===3){
    const sp = wiz.step===2? wiz.a : wiz.b, other = wiz.step===2? wiz.b : wiz.a, letter = wiz.step===2? 'A' : 'B';
    const guess = wiz.step===3 ? (wiz.sideA==='left'? 'right' : 'left') : null;
    body.innerHTML = `<p>Playing on <b>${esc(sp.name)}</b> (${esc(sp.ip)}): <b>${wizClip(letter).what}</b>.${guess? ` Since A is ${wiz.sideA}, B should be the <b>${guess}</b> one — confirm what you hear.` : ' Which side is it on, as you face the speakers?'}</p>
      <div class="row"><span id="wsay" class="st pending" style="display:inline">sending test sound…</span><button class="sm ghost" id="wagain">Play again</button></div>
      <div class="row" style="gap:16px;margin-top:14px">
        <button class="side" data-side="left"><b>◀ LEFT</b>this one is on the left</button>
        <button class="side" data-side="right"><b>RIGHT ▶</b>this one is on the right</button>
        <button class="ghost" id="wback">← Back</button></div>`;
    const play = async () => { const s = $('#wsay'); s.className = 'st pending'; s.dataset.since = Date.now(); s.dataset.base = 'sending test sound…'; s.textContent = 'sending test sound…';
      try { await say(sp, letter); s.className = 'st ok'; s.textContent = `${wizClip(letter).what} sent at ${hms()} — listen`; }
      catch(e){ s.className = 'st fail'; s.textContent = /cancelled by Reset$/.test(e.message)? 'test sound cancelled by Reset' : 'test sound failed: '+e.message; } };
    play(); $('#wagain').onclick = play; $('#wback').onclick = () => { wiz.step--; renderWiz(); };
    $$('[data-side]', body).forEach(b => b.onclick = () => { const side = b.dataset.side;
      if(wiz.step===2){ wiz.sideA = side; wiz.step = 3; } else { if(side===wiz.sideA){ const other = side==='left'? 'right' : 'left'; if(!confirm(`Both marked as ${side}. Is A the one on the ${other}?`)) return; wiz.sideA = other; } wiz.step = 4; } renderWiz(); });
  } else if(wiz.step===4){
    const left = wiz.sideA==='left'? wiz.a : wiz.b, right = wiz.sideA==='left'? wiz.b : wiz.a;
    const nl = `${wiz.base} Left`, nr = `${wiz.base} Right`;
    const renames = [[left, nl], [right, nr]].filter(([s, n]) => s.name!==n).map(([s, n]) => `${esc(s.name)} → ${esc(n)}`);
    body.innerHTML = `<p class="lead">Pair <b>${esc(nl)}</b> on your left with <b>${esc(nr)}</b> on your right?</p>
      <p class="sub" id="wnote">${renames.length? `Renames ${renames.join(' and ')}. ` : ''}Takes up to two and a half minutes. Keep this window open. Nothing has changed yet.</p>
      <details><summary>What happens</summary><ol class="plan">
        ${renames.length? `<li>Rename ${renames.join(', ')}, read back.</li>` : ''}
        <li>On ${esc(left.ip)}: POST <code>speakerlink/association</code> {type: stereo, name: “${esc(wiz.base)}”, primary: left, secondary: serial ${esc(right.serial||'?')} right}. The left speaker becomes the primary.</li>
        <li>The right speaker leaves your Wi-Fi and joins the primary’s own network (SpeakerLink-${esc(left.serial||'?')}); the panel then reaches it through the primary.</li>
        <li>Done when the right speaker answers through the primary as secondary. It has 90 s to join; the wizard then waits up to 40 s for its clock to sync.</li></ol></details>
      <div class="row"><button class="big" id="wgo">Pair now</button><button class="ghost" id="wback">← Back</button><button class="ghost" data-wiz-close>Cancel</button></div><div class="prog" id="wprog"></div>`;
    $('#wback').onclick = () => { wiz.step = 3; renderWiz(); };
    $('#wgo').onclick = () => runPairing(left, right);
  } else {
    body.innerHTML = `<div class="prog" id="wprog"></div><p class="sub" style="margin-top:12px">Check it: <b>Say “Left”</b> and <b>Say “Right”</b> in the Stereo pair window must come from your left and your right.</p><div class="row"><button class="big" data-wiz-close>Done</button></div>`;
  }
}
async function runPairing(left, right){
  if(wiz.running) return;
  const prog = $('#wprog'); if(!prog) return;
  wiz.running = true; wiz.abort = false; const gen = RESET_GEN;
  // alive(): not cancelled (Cancel button, wizard × / Esc, Reset) and the progress list is still the one on screen (wizard not closed and reopened meanwhile)
  const alive = () => !wiz.abort && gen===RESET_GEN && document.contains(prog);
  const set = (d, t, cls) => { if(cls!=='run' || d.className!=='run') announce(t); d.className = cls; d.textContent = `${hms()}  ${t}`; };   // read out as in unpairThenContinue
  const line = (t, cls='', lvl=cls==='bad'?'e':cls==='ok'?'g':'') => { const d = document.createElement('div'); prog.appendChild(d); set(d, t, cls); log(`pairing: ${t}`, lvl); return d; };
  let ghosts = [];   // Back and the plan's own Cancel: hidden while running, so there is one Cancel and no Back into a half-done pairing
  const bail = () => { const g = $('#wgo'); if(g) g.disabled = false; wizRemove($('#wcancel')); ghosts.forEach(b => b.hidden = false); return false; };
  const stop = () => { if(document.contains(prog)){ $$('.run', prog).forEach(d => { d.className = 'bad'; }); line('Cancelled. Nothing more is sent.', 'bad', 'w'); } return bail(); };   // the line that was running stops spinning; the log has a warning, not an error: the user stopped the pairing
  try {
  prog.innerHTML = '';   // a retry starts with a clean list
  const go = $('#wgo'); if(go) go.disabled = true;
  ghosts = go? [...go.parentElement.querySelectorAll('button.ghost')] : []; ghosts.forEach(b => b.hidden = true);
  const note = $('#wnote'); if(note) note.textContent = 'Takes up to two and a half minutes. Keep this window open.';
  if(!$('#wcancel')){ const cancel = document.createElement('button'); cancel.id = 'wcancel'; cancel.className = 'sm danger'; cancel.textContent = 'Cancel'; cancel.onclick = () => { wiz.abort = true; resetAll(); }; go?.after(cancel); }
  const nl = `${wiz.base} Left`, nr = `${wiz.base} Right`;
  // The plan was drawn from cached state: re-read both associations and send nothing if either speaker got paired meanwhile.
  let l = line('Checking both speakers…', 'run');
  try { left.assoc = await left.readD('speakerlink/association'); right.assoc = await right.readD('speakerlink/association'); }
  catch(e){ if(!alive()) return stop(); set(l, `Could not reach a speaker: ${e.message}`, 'bad'); return bail(); }
  if(!alive()) return stop();
  if(left.assoc?.type!=='standalone' || right.assoc?.type!=='standalone'){ wiz.running = false; wiz.step = 1; renderWiz(); return false; }   // step 1 offers to unpair
  const serial = String(right.serial || ''); if(!/^[A-Za-z0-9_-]{1,64}$/.test(serial)){ set(l, `The serial number of ${right.name} is not known yet. Reload its card, then start again.`, 'bad'); return bail(); }   // the association names the secondary by serial, and the proxy path carries it; both use this copy, as a reload of the card can change right.serial meanwhile
  set(l, 'Both speakers are ready', 'ok');
  for(const [sp, n] of [[left, nl], [right, nr]]){
    if(sp.name===n) continue;   // already named: no write
    l = line(`Renaming ${sp.name} to ${n}…`, 'run'); const ok = await sp.rename(n); if(!alive()) return stop();
    if(!ok){ set(l, `Could not rename ${sp.name}. Nothing is paired.`, 'bad'); return bail(); }
    set(l, `Renamed to ${n}`, 'ok'); }
  const body = { type:'stereo', name: wiz.base, primary:{ channel:'left', name:'Left' }, secondary:{ channel:'right', serialNumber:serial } };
  l = line(`Linking ${nr} to ${nl}…`, 'run'); log(`pairing: POST speakerlink/association on ${left.ip}: ${j(body)}`);
  try { await left.call('POST', 'speakerlink/association', body, 25000); }
  catch(e){ if(!alive()) return stop(); set(l, `Linking failed: ${e.message}. Nothing is paired.`, 'bad'); return bail(); }
  if(!alive()) return stop();
  set(l, 'Link requested', 'ok');
  // Joined = the primary knows the secondary at a real address. Straight after the POST it already lists the serial with
  // ipAddress 0.0.0.0 and health "unknown", and keeps doing so if the secondary never comes: that entry alone is not a join.
  l = line(`Waiting for ${nr} to join…`, 'run');
  const t0 = Date.now(); let joined = false;
  while(Date.now()-t0 < 90000 && alive()){ await sleep(4000); if(!alive()) break;
    set(l, `Waiting for ${nr} to join… ${Math.round((Date.now()-t0)/1000)} s`, 'run');
    try { const a = await left.readD('speakerlink/association'); left.assoc = a; const st = await left.readD('speakerlink/status'); const secs = await left.readD('speakerlink/secondaries') || [];
      const m = (st.speakers||[]).find(x => String(x.serialNumber)===String(right.serial));
      log(`pairing: ${Math.round((Date.now()-t0)/1000)} s: association ${a.type}, status ${st.type}, member ${m? `${m.ipAddress} health ${m.health}` : 'none'}, secondaries ${secs.length}`);
      joined = a.type==='stereo' && (secs.some(x => String(x.serialNumber)===String(right.serial)) || !!(m?.ipAddress && m.ipAddress!=='0.0.0.0'));
      if(joined) break; } catch {} }
  if(!alive()) return stop();
  if(!joined){ set(l, `${nr} did not join within 90 s.`, 'bad'); return pairFailed(left, right, prog); }
  set(l, `${nr} joined`, 'ok');
  left.discoverSecondaries();
  // clockSync lives in speakerlink/status.roleInfo; speakerlink/role has no such field.
  l = line('Checking that both play in sync…', 'run');
  let role = null, clock = null;
  for(let i=0; i<10 && alive(); i++){ await sleep(i? 4000 : 1500); if(!alive()) break;
    try { const r = await api(`${left.ip}/proxy/${serial}`, 'GET', 'speakerlink/status', undefined, 6000); role = r.roleInfo?.role || null; clock = r.roleInfo?.clockSync || null; if(role==='secondary' && clock==='good') break; } catch {} }
  if(!alive()) return stop();
  if(role!=='secondary'){ set(l, `${nr} does not answer through ${nl}.`, 'bad'); return pairFailed(left, right, prog); }
  set(l, clock==='good'? 'In sync' : `Joined; sync still settling (${clock||'unknown'})`, 'ok');
  line(`Paired. ${nl} plays left, ${nr} plays right.`, 'ok');
  log(`pairing: DONE “${wiz.base}” — ${nl} (${left.ip}, primary) + ${nr} (serial ${right.serial}, via primary); channels ${left.assoc?.primary?.channel}/${left.assoc?.secondary?.channel}`, 'g');
  $('#wcancel')?.remove();
  wiz.step = 5; wizSteps(); const old = prog.cloneNode(true); renderWiz(); $('#wprog')?.replaceWith(old);
  refreshAll(); suggestPairing();
  } finally { wiz.running = false; }
}
// A failed join leaves the left speaker set up as a pair. Undo is offered only while the right speaker still answers on the home
// Wi-Fi: undoing while it is between networks would leave it searching for a primary that no longer exists.
async function pairFailed(left, right, prog){
  wizRemove($('#wcancel'), $('#wgo'));
  const gen = RESET_GEN; let onWifi = false; try { await api(right.base, 'GET', 'state', undefined, 3000); onWifi = true; } catch {}
  if(!document.contains(prog)) return false;
  const note = document.createElement('p'), row = document.createElement('div'); note.className = 'sub'; note.style.marginTop = '10px'; row.className = 'row';
  if(onWifi){
    note.textContent = `${right.name} never left your Wi-Fi, so the pair is not working. Undo it, then try again.`;
    const undo = document.createElement('button'); undo.className = 'big'; undo.textContent = 'Undo and try again';
    undo.onclick = async () => { const gen = RESET_GEN; undo.disabled = true; undo.textContent = 'Undoing…'; const ok = await left.unpair({ secondaryOffLink:true }); if(!document.contains(undo)) return;
      if(ok){ wiz.step = 4; renderWiz(); } else { undo.disabled = false; undo.textContent = gen!==RESET_GEN? 'Undo cancelled by Reset. Try again' : 'Undo failed. Try again'; } };
    row.append(undo);
  } else note.textContent = (gen!==RESET_GEN? `Reset cancelled the check whether ${right.name} still answers on your Wi-Fi.` : `${right.name} left your Wi-Fi but does not answer through ${left.name} yet.`) + ' Wait a minute, then open Pair speakers… again: it shows whether the pair works and offers to unpair if not.';
  const close = document.createElement('button'); close.className = 'ghost'; close.textContent = 'Close'; close.onclick = wizClose; row.append(close);
  prog.after(note, row);
  return false;
}
