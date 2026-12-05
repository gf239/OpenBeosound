// Window-like sections: open / minimised / hidden state, the dock, the Layout menu, row alignment.
'use strict';

// ---- window layout state: localStorage openbeosound.ui — one versioned object; a user choice always beats an automatic one
const UI = (() => {
  let d = { v:1, win:{} };
  // Only entries of the expected shape are kept: a state that is not open / min / closed, or an entry that is not an object, is dropped.
  try { const s = JSON.parse(localStorage.getItem('openbeosound.ui')||'null');
    if(s && s.v===1 && s.win && typeof s.win==='object' && !Array.isArray(s.win)) for(const [id, w] of Object.entries(s.win)){ if(id==='__proto__' || !w || typeof w!=='object' || Array.isArray(w)) continue;
      const e = {}; if(['open','min','closed'].includes(w.s)) e.s = w.s; if(w.auto) e.auto = true; if(typeof w.tab==='string') e.tab = w.tab; if(w.d) e.d = true; if(Number.isFinite(w.h) && w.h > 0) e.h = w.h; d.win[id] = e; } } catch {}
  let t = null; const save = () => { clearTimeout(t); t = setTimeout(() => { try { localStorage.setItem('openbeosound.ui', JSON.stringify(d)); } catch {} }, 100); };
  return { get: id => d.win[id] || {},
    set(id, patch){ if(id==='scan' || id==='banner') return; d.win[id] = Object.assign({}, d.win[id], patch); save(); },   // scan results and the pairing notice are session-only
    del(id){ delete d.win[id]; save(); },
    reset(){ clearTimeout(t); d = { v:1, win:{} }; try { localStorage.removeItem('openbeosound.ui'); } catch {} } };
})();
const CHEVRON = '<svg viewBox="0 0 14 14"><path d="M3 5l4 4 4-4"/></svg>', CROSS = '<svg viewBox="0 0 14 14"><path d="M3.5 3.5l7 7M10.5 3.5l-7 7"/></svg>';
const WB_MIN = `<button class="wb" data-w="min" aria-expanded="true" aria-label="Minimise" data-tip="Minimise / expand">${CHEVRON}</button>`;
const WB_CLOSE = `<button class="wb" data-w="close" aria-label="Hide" data-tip="Hide this window. Bring it back from the Hidden strip in the header.">${CROSS}</button>`;
const WIN_DEFAULT = { setup: () => store.get().length? 'min' : 'open', scan: () => 'closed', pair: () => 'open', log: () => 'min' };
const winDefault = id => (WIN_DEFAULT[id] || (() => 'open'))();
const winEl = id => document.querySelector(`.win[data-win="${CSS.escape(id)}"]`);
function winAria(el, open){ const v = String(!!open); el.querySelector('.wb[data-w="min"]')?.setAttribute('aria-expanded', v); el.querySelector('.win-title')?.setAttribute('aria-expanded', v); }   // the title button and the chevron both announce the state
// A button that shows a choice or a switch as class on (segment, tab, chip, Mute) tells screen readers the same with aria-pressed.
function setPressed(b, on){ b.classList.toggle('on', on); b.setAttribute('aria-pressed', String(on)); }
function setWin(id, s, { user=true, reveal=false } = {}){
  const el = winEl(id); if(!el) return;
  const cur = UI.get(id); if(!user && cur.s && !cur.auto) return;          // a user choice always wins over an automatic one
  el.dataset.state = s; winAria(el, s==='open');
  UI.set(id, { s, auto: !user }); dockRender();
  if(s==='open' && id==='log') logSeen();
  if(s==='open' && id==='pair'){ pair.forceSparks = true; pair.eventsDirty = true; }
  if(reveal){ el.classList.remove('reveal'); void el.offsetWidth; el.classList.add('reveal'); el.scrollIntoView({ block:'start', behavior: reducedMotion()? 'auto' : 'smooth' }); el.querySelector('.wb[data-w="min"]')?.focus({ preventScroll:true }); }
}
function toggleDetails(on){ const w = $('#w-pair'); const v = on ?? (w.dataset.details!=='1'); if(v && w.dataset.state==='min') setWin('pair', 'open');   // Details on a minimised window: expand first, then unfold
  w.dataset.details = v? '1':'0'; $('[data-w="details"]', w).setAttribute('aria-expanded', String(v)); UI.set('pair', { d:v });
  if(v){ pair.forceSparks = true; pair.eventsDirty = true; $('#pp-details')?.scrollIntoView({ block:'nearest', behavior: reducedMotion()? 'auto' : 'smooth' }); } }
document.addEventListener('click', e => {
  const wb = e.target.closest('.win .wb[data-w]');
  if(wb){ const w = wb.closest('.win'), id = w.dataset.win;
    if(wb.dataset.w==='min') setWin(id, w.dataset.state==='min'? 'open':'min');
    else if(wb.dataset.w==='close'){ setWin(id, 'closed'); $(`#dock [data-dock="${CSS.escape(id)}"]`)?.focus(); }
    else if(wb.dataset.w==='details') toggleDetails(); return; }
  const title = e.target.closest('.win-title'); const bar = e.target.closest('.win-bar');   // any bar text that is not a control (status badge and stamps included) toggles the window
  if(bar && bar.closest('.win') && (title || !e.target.closest('button,input,select,textarea,label,a'))){ const w = bar.closest('.win'); setWin(w.dataset.win, w.dataset.state==='min'? 'open':'min'); return; }
  const chip = e.target.closest('[data-dock]'); if(chip){ openFromDock(chip); return; }
  const jump = e.target.closest('[data-open-win]'); if(jump){ setWin(jump.dataset.openWin, 'open', { reveal:true }); return; }
  const lay = e.target.closest('[data-layout]'); if(lay){ closeLayout(lay.dataset.layout); return; }
  if(!e.target.closest('#layout')) $('#layout').open = false;
});
function winTitle(w){ const t = w.querySelector('.win-title')?.textContent.trim() || w.dataset.win; const sm = w.querySelector('.win-bar .side-mark.on'); return sm? `${sm.textContent} ${t}` : t; }
function winStatus(w){ const id = w.dataset.win;
  if(id.startsWith('spk:')){ const h = w.querySelector('.health'); return [h.textContent, h.className.replace('health','').trim()]; }
  if(id==='pair') return [pair.lastQ || '', 'q ' + (pair.qClsCur || '')];
  if(id==='log') return [logE? `${logE} error${logE===1?'':'s'}` : '', logE? 'err' : ''];
  if(id==='scan') return [String($$('#scanres .stamp:not(.other):not(.pending)').length || 0) + ' found', ''];
  if(id==='banner') return [w.dataset.kind==='paired'? 'paired' : `${standaloneOnline().length} standalone`, ''];
  return ['', '']; }
function dockRender(){
  const wins = $$('.win[data-win]').filter(w => w.dataset.state==='closed' && !w.classList.contains('twin') && w.dataset.present!=='0');
  // The chips are drawn anew. One that had the focus, as after Hide pressed with a key, gives it to the new chip of its window while
  // that window stays hidden. A chip that went, as when its window came back or went on its own, gives it to the first of these that
  // takes it: that window's title, the chips left after it, nearest first, then those before it, nearest first, then Setup's title,
  // then the Layout menu's button.
  const was = $$('#dock .dchip'), i = was.indexOf(document.activeElement), chipOf = c => $(`#dock [data-dock="${CSS.escape(c.dataset.dock)}"]`);
  const dock = $('#dock'); dock.hidden = !wins.length; $('#dockall').hidden = wins.length < 2;
  $('#dockchips').innerHTML = wins.map(w => `<button class="dchip" data-dock="${esc(w.dataset.win)}" title="Show this window again."><span class="dc-t">${esc(winTitle(w))}</span><span class="dc-s"></span></button>`).join(''); dockTick();
  if(i >= 0) focusFirst([chipOf(was[i]), winEl(was[i].dataset.dock)?.querySelector('.win-title'), ...[...was.slice(i + 1), ...was.slice(0, i).reverse()].map(chipOf), $('#w-setup .win-title'), $('summary', $('#layout'))]);
}
// A chip opens its window, revealed. Pressed with a key, the chip goes with the focus: the Layout menu's button holds it, so the
// window's title does not take it and scroll the page, until the window's Minimise button takes it, which it does not while the
// pairing wizard makes the windows inert. As from Show all, a key still held then presses no other chip.
function openFromDock(chip){ if(document.activeElement===chip) $('summary', $('#layout')).focus(); setWin(chip.dataset.dock, 'open', { reveal:true }); }
function dockTick(){ for(const c of $$('#dock .dchip')){ const w = winEl(c.dataset.dock); if(!w) continue; const [t, cls] = winStatus(w); const s = $('.dc-s', c); if(s.textContent!==t) s.textContent = t; const cn = 'dc-s ' + cls; if(s.className!==cn) s.className = cn; } }
setInterval(dockTick, 2000);
// Show all opens every hidden window, which hides the dock and this button. When the button had the focus, as after a key press on it,
// the first window that came back is revealed as from its chip: scrolled into view, with the focus on its Minimise button. While the
// pairing wizard makes the windows inert, that button takes no focus; the Layout menu's button takes it, not Reset beside it: a key
// still held must not press Reset.
function showAll(){ const had = document.activeElement===$('#dockall'), ws = $$('.win[data-state="closed"]').filter(w => w.dataset.present!=='0'); ws.forEach(w => setWin(w.dataset.win, 'open'));
  const first = had && ws.find(w => !w.classList.contains('twin')); if(first) setWin(first.dataset.win, 'open', { reveal:true });
  if(first && document.activeElement!==first.querySelector('.wb[data-w="min"]')) $('summary', $('#layout')).focus(); }
$('#dockall').onclick = showAll;
function layoutAction(a){
  const all = $$('.win[data-win]');
  if(a==='showall') all.filter(w => w.dataset.state==='closed' && w.dataset.present!=='0').forEach(w => setWin(w.dataset.win, 'open'));
  if(a==='expand') all.filter(w => w.dataset.state==='min').forEach(w => setWin(w.dataset.win, 'open'));
  if(a==='collapse') all.filter(w => w.dataset.state==='open').forEach(w => setWin(w.dataset.win, 'min'));
  if(a==='reset'){ toggleDetails(false); logEl.style.height = ''; speakers.forEach(sp => $('[data-tab="sound"]', sp.el).click()); UI.reset();
    all.forEach(w => { w.dataset.state = winDefault(w.dataset.win); winAria(w, w.dataset.state==='open'); });
    if(!speakers.size){ $('#w-setup').dataset.state = 'open'; winAria($('#w-setup'), true); }
    speakers.forEach(sp => { if(sp.online===false) setWin('spk:'+sp.base, 'min', { user:false }); });   // the offline auto-minimise applies to the defaults too
    dockRender(); log('layout reset', 'w'); }
}
// Closes the Layout menu, after the action of the item pressed if any. Closing hides the items, so an item that had the focus, as
// after a key press on it or on Esc, gives it to the menu's own button.
function closeLayout(action){ const m = $('#layout'), back = m.contains(document.activeElement); if(action) layoutAction(action); m.open = false; if(back) $('summary', m).focus(); }
let lastScanAt = null;
function updateSetupSum(){ const el = $('[data-f="setup.sum"]'); if(!el) return; const online = [...speakers.values()].filter(s => s.online).length;
  const t = `${store.get().length} saved · ${online} online · mirror changes ${$('#linked').checked? 'ON' : 'off'} · last scan ${lastScanAt || '–'}`; if(el.textContent!==t) el.textContent = t; }
function winInit(){
  for(const id of ['setup','pair','log']){ const w = winEl(id); w.dataset.state = UI.get(id).s || winDefault(id); winAria(w, w.dataset.state==='open'); }
  if(!store.get().length){ $('#w-setup').dataset.state = 'open'; winAria($('#w-setup'), true); $('#setuphint').hidden = false; }   // session only, not persisted
  $('#w-scan').dataset.state = 'closed';
  const pd = !!UI.get('pair').d; $('#w-pair').dataset.details = pd? '1':'0'; $('[data-w="details"]', $('#w-pair')).setAttribute('aria-expanded', String(pd));
  const lh = UI.get('log').h; if(lh) logEl.style.height = lh + 'px';
  new ResizeObserver(() => document.documentElement.style.setProperty('--hdr-h', $('#top').offsetHeight + 'px')).observe($('#top'));
  addEventListener('scroll', () => $('#top').classList.toggle('scrolled', scrollY > 4), { passive:true });
  let rt = null; new ResizeObserver(() => { clearTimeout(rt); rt = setTimeout(() => { if($('#w-log').dataset.state==='open' && logEl.style.height && logEl.offsetHeight > 0) UI.set('log', { h: logEl.offsetHeight }); }, 300); }).observe(logEl);
  document.addEventListener('keydown', e => { if(e.key!=='Escape') return; if($('#wiz').classList.contains('on')) wizClose(); else closeLayout(); });
  $('#linked').addEventListener('change', updateSetupSum); $('#scanagain').onclick = () => $('#scan').click();
  updateSetupSum(); logSum(); dockRender();
  const anim = () => document.body.classList.remove('noanim'); requestAnimationFrame(() => requestAnimationFrame(anim)); setTimeout(anim, 600);   // timeout: rAF does not run in a hidden tab
}
const L = (text, tip) => `<label${tip?` title="${esc(tip)}"`:''}>${text}</label>`;
// badge text: "applied HH:MM:SS UTC" keeps its first word in a span (.stw) that the narrow-card container query hides — the ✓ glyph already says it; everything else is plain text
function stText(b, text){ const m = /^(applied) (.+)$/.exec(text); b.textContent = ''; if(!m){ b.textContent = text; return; } const w = document.createElement('span'); w.className = 'stw'; w.textContent = m[1] + ' '; const t = document.createElement('span'); t.append(w, m[2]); b.append(t); }
// ---- aligned control column. In a labelled .row (label or labelled group first) every later group, badge, label or note that begins a wrapped flex line gets class ls: a labelled group widens
// its label to the 92 px column, anything else gets the 100 px margin (see the .ls rules). Measured from the tight state each time, so a widened label is dropped again once the row has room;
// widening only pushes later siblings down, so the passes converge in one or two rounds. Hidden rows (other tab, closed wizard) are skipped and measured when they show.
let alignReq = null;
function scheduleAlign(){ if(alignReq) return; alignReq = setTimeout(() => { alignReq = null; alignRows(); }, 16); }   // a timer, not rAF: rAF never runs in a hidden tab, and the marks must be right when the tab comes back
function alignRows(){
  const rows = $$('.row:has(> label:first-child, > .grp:first-child > label:first-child)').filter(r => r.offsetWidth && !r.classList.contains('right'))
    .map(r => [r, [...r.children].filter((c, i) => i > 0 && c.matches('.grp, .st, .sub, label') && c.style.marginLeft!=='auto')]).filter(([, cs]) => cs.length);
  for(const [, cs] of rows) for(const c of cs) c.classList.remove('ls');
  for(let pass = 0; pass < 5; pass++){ let changed = false;
    for(const [r, cs] of rows){ const x0 = r.getBoundingClientRect().left;
      for(const c of cs){ if(!c.offsetWidth || c.classList.contains('ls')) continue; const left = c.getBoundingClientRect().left - (parseFloat(getComputedStyle(c).marginLeft) || 0);
        if(Math.abs(left - x0) < 1){ c.classList.add('ls'); changed = true; } } }
    if(!changed) break; }
  markLineEnds();
}
// separator dots on the card sub-line and the pair glance lines trail their item; the item that ends a visual line gets class le, which hides its dot without changing its width
function markLineEnds(){
  for(const box of $$('.cardsub, .gl')){ if(!box.offsetWidth) continue; const items = $$('.si', box).filter(s => s.offsetWidth);
    for(let i = 0; i < items.length; i++){ const next = items[i+1]; const end = !!next && next.getBoundingClientRect().top > items[i].getBoundingClientRect().top + 1; items[i].classList.toggle('le', end); } }
}
addEventListener('resize', scheduleAlign); if(document.fonts?.ready) document.fonts.ready.then(scheduleAlign);   // web fonts change every text width
