// Helpers, the log, tooltips, the API client with Reset, user-facing texts, storage.
'use strict';

const $ = (s, r=document) => r.querySelector(s);
const $$ = (s, r=document) => [...r.querySelectorAll(s)];
// Gives the focus to the first of els that takes it: focus() does nothing on an element that is gone, hidden, inert or disabled.
function focusFirst(els){ for(const el of els){ el?.focus(); if(el && document.activeElement===el) return; } }
// Disables control b, or enables it again. While b has the focus, as after a key press on it, it is marked aria-disabled instead and
// keeps the focus: a disabled control drops it to the page. A press on it still runs its handler; one that must not run then checks markedOff(b).
function setDisabled(b, on){ const keep = on && document.activeElement===b; b.disabled = on && !keep;
  if(keep) b.setAttribute('aria-disabled', 'true'); else b.removeAttribute('aria-disabled'); }
const markedOff = b => b.getAttribute('aria-disabled')==='true';
// Local time unless the app's "Show times in UTC" setting is on (TIME_UTC comes from /info).
let TIME_UTC = false;
// What the app reports at /info: its build, the test-sound listener and its clips, the voices, the saved speakers in use
// (none set aside), the test volume. main.js reads it at start-up and again every few seconds, so a change in the app's
// Settings arrives here.
let INFO = {};
// Overlay volume for test sounds (0–100), from Settings › Sound tests; the clips are peak-normalised.
const testVol = () => Number.isInteger(INFO.test_volume)? Math.min(100, Math.max(0, INFO.test_volume)) : 50;
// A track title or artist as the speaker reports it. A Bluetooth source with no track information sends the words "Not Provided" in its place.
const told = v => { const s = String(v ?? '').trim(); return /^not provided$/i.test(s)? '' : s; };
// A canvas or a generated SVG keeps the colours of the appearance it was drawn in. Whoever caches such a drawing keys it by this.
const darkScheme = () => matchMedia('(prefers-color-scheme: dark)').matches;
// "Reduce motion" in the system settings: windows jump into view instead of gliding there.
const reducedMotion = () => matchMedia('(prefers-reduced-motion: reduce)').matches;
const dateTime = (d=new Date()) => TIME_UTC? d.toISOString().replace('T',' ').slice(0,19)+' UTC' : d.toLocaleString();
const hms = (d=new Date()) => TIME_UTC? d.toISOString().slice(11,19)+' UTC' : d.toLocaleTimeString();
const tickClock = () => { $('#clock').textContent = 'now ' + dateTime(); }; setInterval(tickClock, 1000); tickClock();
const logEl = $('#log'); let logN = 0, logE = 0, logW = 0, logNew = 0;   // counters for the Log window bar; logNew = errors logged while the window was not open
function logSum(){ const parts = [`${logN} line${logN===1?'':'s'}`]; if(logE) parts.push(`${logE} error${logE===1?'':'s'}`); if(logW) parts.push(`${logW} warning${logW===1?'':'s'}`); if(logNew) parts.push(`+${logNew} new`);
  const b = $('[data-f="log.sum"]'); if(b){ b.textContent = parts.join(' · '); b.className = 'badge ' + (logE? 'err' : 'dim'); }
  const l = $('[data-f="log.last"]'); if(l) l.textContent = logEl.firstElementChild? logEl.firstElementChild.textContent : ''; }
function logSeen(){ logNew = 0; logSum(); }
function log(msg, cls=''){ if(cls==='ws' && !$('#logws').checked) return; const l = document.createElement('div'); if(cls && cls!=='ws') l.className = cls; l.textContent = dateTime()+'  '+msg; logEl.prepend(l); while(logEl.childElementCount>600) logEl.lastChild.remove();
  logN = logEl.childElementCount; if(cls==='e') logE++; if(cls==='w') logW++; if(cls==='e' && $('#w-log').dataset.state!=='open') logNew++; logSum(); }
$('#clearlog').onclick = () => { logEl.innerHTML = ''; logN = logE = logW = logNew = 0; logSum(); };
// Outcomes for screen readers: the hidden status line #live (role=status) is read out. What arrives within 150 ms is written at once,
// one line per message, so writes to several speakers are all heard; the line is emptied first, so the same message is read again.
let liveQ = [], liveT = 0;
function announce(text){ liveQ.push(text); if(liveT) return; $('#live').textContent = '';
  liveT = setTimeout(() => { liveT = 0; $('#live').replaceChildren(...liveQ.splice(0).map(t => Object.assign(document.createElement('div'), { textContent: t }))); }, 150); }
// ---- own tooltip layer: native title tooltips do not render in embedded browser panes
(() => {
  const tip = $('#tip'); let cur = null, timer = null;
  const place = e => { const pad = 14, w = tip.offsetWidth, h = tip.offsetHeight; let x = e.clientX + pad, y = e.clientY + pad;
    if(x + w > innerWidth - 8) x = e.clientX - w - pad; if(y + h > innerHeight - 8) y = e.clientY - h - pad; tip.style.left = Math.max(4, x) + 'px'; tip.style.top = Math.max(4, y) + 'px'; };
  const hide = () => { cur = null; clearTimeout(timer); tip.classList.remove('on'); };
  document.addEventListener('mouseover', e => {
    const el = e.target.closest('[title],[data-tip]'); if(!el || el===cur) return;
    if(el.hasAttribute('title')){ el.dataset.tip = el.getAttribute('title'); el.removeAttribute('title'); }   // never let the browser draw its own
    if(!el.dataset.tip){ hide(); return; }   // an empty tip (idle apply badge, preset without a URI) draws nothing
    cur = el; clearTimeout(timer); timer = setTimeout(() => { tip.textContent = el.dataset.tip; tip.classList.add('on'); place(e); }, 180);
  });
  // live: a badge repainted while hovered (status every 5 s, apply outcome) updates the open tip instead of going stale
  document.addEventListener('mousemove', e => { if(!tip.classList.contains('on')) return; if(cur && (!cur.isConnected || !cur.dataset.tip)){ hide(); return; } if(cur && tip.textContent!==cur.dataset.tip) tip.textContent = cur.dataset.tip; place(e); });
  document.addEventListener('mouseout', e => { if(cur && !cur.contains(e.relatedTarget)) hide(); });
  document.addEventListener('mousedown', hide);
  // a still pointer gets the update too: any data-tip rewrite on the hovered element (status check, apply outcome, link quality) lands in the open tip
  new MutationObserver(ms => { if(!cur || !tip.classList.contains('on') || !ms.some(m => m.target===cur)) return; if(cur.dataset.tip) tip.textContent = cur.dataset.tip; else hide(); })
    .observe(document.body, { attributes:true, attributeFilter:['data-tip'], subtree:true });
})();
const j = v => JSON.stringify(v);
const esc = s => String(s ?? '').replace(/[&<>"]/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]));
const sleep = ms => new Promise(r => setTimeout(r, ms));
// The number typed into an input, or null when it is empty or not a number: an empty field is never written as 0.
const numIn = input => { const t = String(input?.value ?? '').trim(); if(t==='') return null; const v = Number(t); return Number.isFinite(v) ? v : null; };
// The bitrate of its Wi-Fi link that a speaker reports counts in steps of 100 kbit/s. Every value seen is one of the standard's rates
// read that way (1300 on 20 MHz at 2.4 GHz is 130 Mbit/s, 1376 on 40 MHz at 5 GHz is 137.6) or one cut to a whole step (1548 for
// the standard's 154.9), and none is when read as kbit/s.
const phyRate = v => v==null? '–' : `${+(v / 10).toFixed(1)} Mbit/s`;

// base = "192.168.1.20" or "192.168.1.20/proxy/12345678" (a paired secondary is reachable only through its primary)
const INFLIGHT = new Set();           // every request in progress; Reset aborts them all
let RESET_GEN = 0;                    // bumped by every Reset; a multi-step action captures it at the start and stops when it changed
const DEFAULT_TIMEOUT = 15000;
// The app gives the speaker the whole seconds sent as x-timeout, then answers, with a 504 if the speaker did not. The page waits a
// second longer, so that this answer arrives. Its own timer starts before the call leaves the web view, where it can wait behind
// other calls to the app, so its timeout names no cause.
async function api(base, method, path, body, timeoutMs = DEFAULT_TIMEOUT){
  const ctl = new AbortController(); INFLIGHT.add(ctl); const t0 = Date.now(); const secs = Math.ceil(timeoutMs/1000);
  const timer = setTimeout(() => ctl.abort('timeout'), secs*1000 + 1000);
  try {
    const headers = { 'x-timeout': String(secs) }; if(body!==undefined) headers['content-type'] = 'application/json';
    const r = await fetch(`/p/${base}/api/v1/${path}`, { method, headers, body: body!==undefined? JSON.stringify(body): undefined, signal: ctl.signal });
    const txt = await r.text();
    if(!r.ok){ let msg = txt.slice(0,140); try { const jj = JSON.parse(txt); if(jj.error) msg = jj.error; else if(jj.errorMessage) msg = jj.errorMessage; else if(jj.message) msg = jj.message; } catch {}
      throw new Error(`${method} ${path} → ${r.status} ${msg}`); }
    try { return txt? JSON.parse(txt): null; } catch { return txt; }
  } catch(e){
    if(e.name==='AbortError' || ctl.signal.aborted) throw new Error(ctl.signal.reason==='reset'? `${method} ${path} cancelled by Reset` : `${method} ${path} timed out after ${((Date.now()-t0)/1000).toFixed(0)} s`);
    throw e;
  } finally { clearTimeout(timer); INFLIGHT.delete(ctl); }
}
function resetAll(){
  RESET_GEN++;
  const n = INFLIGHT.size; for(const c of [...INFLIGHT]) c.abort('reset'); INFLIGHT.clear();
  const clearBadges = root => $$('.st', root).forEach(b => { b.className = 'st'; b.textContent = ''; delete b.dataset.tip; delete b.dataset.since; });
  for(const sp of speakers.values()){ clearBadges(sp.el); sp.clean('[data-dirty]'); sp.lastChange(`reset ${hms()} — ${n} request${n===1?'':'s'} cancelled`); sp.dropWs(); sp.online = null; sp.loaded = false; sp.paintHealth(); sp.check(); }
  clearBadges($('#w-pair')); $$('#w-pair [data-dirty]').forEach(i => i.removeAttribute('data-dirty')); scheduleAlign(); suggestPairing();   // no speaker is loaded now: the pairing notice is withdrawn
  wiz.abort = true; log(`RESET: cancelled ${n} request${n===1?'':'s'} in flight, reloading all speakers`, 'w');
}

// Tooltips only where the meaning is not obvious
const TIP = {
  directivity: 'Beam width. Narrow = focused sweet spot, wide = fills the room.',
  loudness: 'Loudness compensation: boosts bass and treble at low volume.',
  fadein: 'Ramp the volume up gently when playback starts.',
  beosonic: 'Beosonic tone wheel: x = warm ↔ bright, y = relaxed ↔ energetic, both −1…+1. Drag the dot or type values.',
  ambience: 'Spaciousness processing amount. Range not documented — use small steps.',
  balance: 'Left/right balance. Negative = left, positive = right.',
  fader: 'Front/rear fader for multichannel setups.',
  compression: 'Dynamic range compression (night mode): off, medium, maximum.',
  beamforming: 'Advanced beamforming, marketed as “stage width”.',
  rc: 'Active Room Compensation: the speaker plays test sweeps, measures the room with its microphone and corrects its response.',
  role: 'Which setup the mode applies to: standalone (single speaker), multichannel (stereo/surround member), all.',
  plpreset: 'Powerlink preset number: how a primary tells its secondary which listening mode to activate (1 Optimal, 2 Social, 3 Speech).',
  speakerlink: 'SpeakerLink = the Mozart stereo/surround link: one primary, one or more secondaries, each with a channel.',
  transport: 'Beolink audio transport: auto, v1 (legacy) or v2.',
  ptp: 'Precision Time Protocol mode that keeps multiroom speakers in sync. LeaderElection = automatic clock master.',
  joinpaused: 'Let other speakers join this one while it is paused.',
  retrans: 'Re-send lost multiroom packets: more robust on Wi-Fi, slightly more latency.',
  latency: 'Multiroom buffering for wired and wireless peers. Larger = more robust, more delay.',
  proximity: 'Proximity sensor: the touch controls light up when a hand approaches.',
  powerlink: 'Powerlink = wired Bang & Olufsen speaker link (RJ45). Enabled = the speaker follows a TV/amplifier over that cable. Channel = which channel it plays. Latency = extra delay for that input.',
  reboot: 'Restart the speaker software; playback stops for about a minute.',
  standby: 'Network standby: off, but still listening on the network.',
  status: 'One-word state, re-checked every 5 s: PLAYING, MUTED, PAUSED, IDLE, STANDBY, BOOTING, UPDATING, CALIBRATING, DIAGNOSING, SHUTDOWN, ERROR, OFFLINE; CHECKING until the first check returns, and again after Reset.',
  exp: 'Undocumented route, verified on Beolab 8. See docs/mozart-api.md at https://github.com/gf239/OpenBeosound/.',
  bt: 'Bluetooth sink (A2DP). Status = whether a device is connected and streaming. Forget removes a device from the speaker’s pairing list. Pairing mode can only be started on the speaker itself.',
  rcmode: 'Room compensation per listening mode: “correction on” stores the speaker’s own correction in the mode, “bypass” stores none — the speaker then plays that mode uncorrected. The mode is activated again after the write and the stored value is read back.',
  rcedit: 'Room compensation for this mode: “correction on” stores the speaker’s own correction, “bypass” stores none, so the mode plays uncorrected, and “as is” keeps the current setting (a new mode then has no setting and follows the speaker’s default). Save does not activate the mode: after changing this for the active mode, click that mode under Modes so that the change takes effect.',
  overlay: 'An overlay is a short clip the speaker fetches and plays over whatever is on (the music ducks, then resumes). Speech is rendered on this Mac with the built-in synthesiser and served by the app’s test-sound listener — nothing goes to the cloud. “fetched by speaker” = the app saw the speaker fetch the clip.',
};

// friendlier source names on scene chips (the speaker's own playback/sources names fill the gaps, then camelCase → words)
const SRC_NAMES = { netRadio:'net radio', deezer:'Deezer', spotify:'Spotify', tidal:'Tidal', lineIn:'line-in', bluetooth:'Bluetooth', airPlay:'AirPlay', chromeCast:'Chromecast', uriStreamer:'URI stream', tv:'TV', usbIn:'USB-in', spdif:'S/PDIF', dlna:'DLNA', generator:'tone generator', tidalConnect:'Tidal Connect', spotifyConnect:'Spotify Connect', beoradio:'B&O Radio', powerLink:'Powerlink' };
const RC_ERR = { microphoneSwitchOff: 'the microphone slide switch on the speaker’s connection panel is OFF — flip it on and run again', microphoneMuted: 'the microphone is muted from the touch panel (soft mute) — unmute and run again',
  microphoneSignalMissing: 'no microphone signal — is the microphone blocked?', noisyEnvironment: 'too much room noise for a valid measurement — try again in silence', internalError: 'internal error on the speaker — the last attempt did not run',
  externalMicrophoneMissing: 'external microphone not connected', externalMicrophoneInvalidPosition: 'external microphone badly placed', speakerMeasurementFailed: 'a speaker measurement failed', invalidSpeakerList: 'invalid speaker list', invalidAction: 'invalid action' };
const rcErrText = e => e && e!=='noError' ? (RC_ERR[e] || e) : '';
const ROUTES = [
 ['GET','state'],['GET','state/power'],['PUT','state/standby'],['PUT','state/reboot'],['GET','state/microphones'],
 ['GET','sound/settings'],['GET','sound/settings/adjustments'],['GET','sound/features'],
 ['PUT','sound/settings/adjustments/bass','{"value":0}'],['PUT','sound/settings/adjustments/treble','{"value":0}'],['PUT','sound/settings/adjustments/loudness','{"value":true}'],
 ['PUT','sound/settings/adjustments/directivity','{"value":"wide"}'],['PUT','sound/settings/adjustments/advancedBeamforming','{"value":0}'],['PUT','sound/settings/adjustments/fadein','{"value":true}'],
 ['PUT','sound/settings/adjustments/ambience','{"value":0.0}'],['PUT','sound/settings/adjustments/balance','{"value":0.0}'],['PUT','sound/settings/adjustments/fader','{"value":0.0}'],['PUT','sound/settings/adjustments/compression','{"value":false}'],
 ['GET','sound/settings/toneTouch'],['PUT','sound/settings/toneTouch','{"x":0.0,"y":0.0}'],['GET','sound/settings/roomCompensation'],['PUT','sound/settings/roomCompensation','{"value":"simple"}'],
 ['GET','sound/listening-modes'],['GET','sound/listening-modes/active'],['POST','sound/listening-modes/100/activate'],
 ['POST','sound/listening-modes','{"name":"My mode","role":"standalone","features":{"directivity":{"value":"narrow"},"toneTouch":{"x":{"value":0},"y":{"value":0}}},"triggers":[{"powerLinkPreset":4}]}'],
 ['PUT','sound/listening-modes/100','{"name":"Optimal","features":{"directivity":{"value":"narrow"},"toneTouch":{"x":{"value":0},"y":{"value":0}}},"role":"standalone","triggers":[{"powerLinkPreset":1}]}'],
 ['GET','sound/speakergroups'],['GET','sound/volume'],['PUT','sound/volume/level','{"level":40}'],['PUT','sound/volume/mute','{"muted":false}'],['GET','sound/volume/settings'],['PUT','sound/volume/settings','{"default":{"level":40},"maximum":{"level":100}}'],
 ['GET','speakerlink/status'],['GET','speakerlink/role'],['GET','speakerlink/secondaries'],['GET','speakerlink/association'],
 ['POST','speakerlink/association','{"type":"stereo","name":"Beolab 8","primary":{"channel":"left","name":"Left"},"secondary":{"channel":"right","serialNumber":"<serial>"}}'],['POST','speakerlink/association (unpair)','{"type":"standalone"}'],
 ['GET','beolink/self'],['GET','beolink/peers'],['GET','beolink/listeners'],['POST','beolink/expand/<jid>'],['POST','beolink/unexpand/<jid>'],['POST','beolink/leave'],['POST','beolink/allstandby'],
 ['GET','beolink/settings'],['PUT','beolink/settings','{"allowJoiningPausedExperience":false,"audioTransport":"auto","enableRetransmissions":true,"ptpMode":"LeaderElection"}'],['GET','beolink/latency'],['PUT','beolink/latency','{"wiredMs":100,"wirelessMs":1000}'],
 ['GET','playback/state'],['GET','playback/sources'],['POST','playback/sources/active/<sourceId>'],['POST','playback/command/play'],['POST','playback/command/pause'],['POST','playback/command/stop'],['POST','playback/command/skip'],['POST','playback/command/prev'],
 ['PUT','playback/seek?position_ms=0'],['POST','playback/uri','{"location":"http://…/stream.mp3"}'],['GET','playback/queue/settings'],['PUT','playback/queue/settings','{"shuffle":false,"repeat":"none","gapless":false,"consume":false}'],['POST','playback/queue/clear'],
 ['POST','playback/preset/1/trigger'],['GET','setup/presets'],['GET','content'],['GET','content/active'],['GET','scenes'],['POST','scene/<id>/trigger'],['POST','overlay/play','{"uri":{"location":"http://…/clip.wav"},"volumeAbsolute":30}'],
 ['GET','remote'],['GET','remote/keys'],['POST','remote/key/<Key>/trigger'],['POST','remote/<id>/trigger'],['GET','setup/remotes'],['GET','setup/bluetooth/devices'],
 ['GET','product/info'],['PUT','product/info/friendlyname','{"friendlyName":"Beolab"}'],['GET','product/licenses'],['GET','network'],['GET','network/wireless'],['GET','network/wired'],
 ['GET','softwareupdate'],['GET','softwareupdate/settings'],['PUT','softwareupdate/settings','{"automaticUpdate":true}'],['GET','proximity/settings'],['PUT','proximity/settings','{"disabled":false}'],
 ['GET','powerlink/settings'],['PUT','powerlink/settings','{"audio-latency-ms":0,"channel-select":"left","disabled":true}'],['GET','powerlink/status'],['GET','alarms'],['GET','timers'],['GET','setup/mode'],['GET','airplay/password'],
];

const speakers = new Map();   // key = base
// Saved data is read defensively: anything that is not the expected shape counts as empty, so a damaged entry cannot stop the page from starting.
const store = { get(){ try{ const v = JSON.parse(localStorage.getItem('openbeosound.bases')||'[]'); return Array.isArray(v)? v.filter(b => typeof b==='string') : []; }catch{ return []; } }, set(v){ try{ localStorage.setItem('openbeosound.bases', JSON.stringify(v)); }catch{} } };
const serials = { get(){ try{ const v = JSON.parse(localStorage.getItem('openbeosound.serials')||'{}'); return v && typeof v==='object' && !Array.isArray(v)? v : {}; }catch{ return {}; } }, set(base, serial){ try{ const m = serials.get(); m[base] = serial; localStorage.setItem('openbeosound.serials', JSON.stringify(m)); }catch{} } };
