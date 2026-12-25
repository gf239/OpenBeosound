// One speaker card: loading, polling, WebSocket events, every control, confirmed writes.
'use strict';

function same(a, b, tol){ if(typeof a==='number' && typeof b==='number') return Math.abs(a-b) <= tol; if(a && b && typeof a==='object' && typeof b==='object') return Object.keys(b).every(k => same(a[k], b[k], tol)); return a===b; }
function fmtv(v){ if(typeof v==='boolean') return v? 'on' : 'off'; if(v===undefined) return 'nothing'; if(typeof v==='object' && v!==null) return Object.entries(v).map(([k,x]) => `${k}=${typeof x==='object'&&x!==null? j(x): x}`).join(', '); return String(v); }
function fmt(k, v){ if(v===undefined||v===null) return '–'; return k==='volume'? String(v) : (v>0?'+':'')+v; }

// The remote menu (GET remote, the Beoremote One list) as the groups a card draws: folders (MUSIC, LIST, TV) hold items, and only an item
// with an action can be triggered (a folder → 400 “without any contentUri or sceneSettings”). Each group is a folder with the items in it
// that are not folders themselves, or an item at the top. Every item gets one place: the first list that reaches it, or the top when it
// has no parent. A list ends at an item that already has a place, and after 200 items. So items that share children or contain themselves
// are drawn once, and the work grows with the size of the answer, whatever a device sends.
function remoteMenu(items){
  const byId = new Map(items && typeof items==='object'? Object.entries(items) : []);
  const get = id => { const it = id? byId.get(String(id)) : undefined; return it && typeof it==='object'? it : undefined; };
  const acts = it => (it.actionList||[]).length, label = (id, it) => it.label || id.slice(0,8);
  const placed = new Set(), lists = new Map();
  const kids = id => { let out = lists.get(id); if(out) return out; out = []; lists.set(id, out);
    for(let c = get(id).firstChildMenuItemId; get(c) && !placed.has(String(c)) && out.length < 200; c = get(c).nextSiblingMenuItemId){ placed.add(String(c)); out.push(String(c)); }
    return out; };
  const groups = [];
  const roots = [...byId.keys()].filter(id => get(id) && !get(id).parentMenuItemId).map(id => [id, String(get(id).label||'')]).sort((a,b) => a[1].localeCompare(b[1])).map(([id]) => id);
  for(const root of roots){ if(placed.has(root)) continue; placed.add(root);
    const todo = [root];   // a folder's subfolders are drawn after it, in their order; a stack rather than recursion, as a menu can nest without end
    while(todo.length){ const id = todo.pop(), it = get(id), ch = kids(id); if(!ch.length && !acts(it)) continue;
      const leaves = [];
      if(ch.length){ if(acts(it)) leaves.push({ id, item: it, text: `open ${it.label}` }); for(const c of ch) if(!kids(c).length && acts(get(c))) leaves.push({ id: c, item: get(c), text: label(c, get(c)) }); }
      else leaves.push({ id, item: it, text: label(id, it) });
      if(leaves.length) groups.push({ id, label: label(id, it), folder: ch.length > 0, leaves });
      for(let i = ch.length; i--; ) if(kids(ch[i]).length) todo.push(ch[i]); } }
  return groups;
}

// one-word status from the state object
function statusWord(st){
  if(!st) return ['UNKNOWN','dim'];
  const sys = st.systemState || '', pw = st.powerState?.value || '', pb = st.playback?.state?.value || '';
  if(sys==='error') return ['ERROR','off'];
  if(sys==='firmwareUpdate') return ['UPDATING','warn'];
  if(sys==='roomCompensation') return ['CALIBRATING','warn'];
  if(sys==='selfDiagnostics') return ['DIAGNOSING','warn'];
  if(sys==='shuttingDown') return ['SHUTDOWN','warn'];
  if(sys==='initializing') return ['BOOTING','warn'];   // 'booted' = boot finished, fall through
  if(/standby/i.test(pw)) return ['STANDBY','dim'];
  if(pb==='started') return [st.volume?.muted?.muted? 'MUTED' : 'PLAYING','play'];
  if(pb==='paused') return ['PAUSED',''];
  return ['IDLE',''];
}

class Speaker {
  constructor(base){ this.base = base; this.ip = base.split('/')[0]; this.via = base.includes('/proxy/')? base.split('/')[0] : null; this.serial = base.includes('/proxy/')? base.split('/').pop() : null;
    if(!this.serial) this.serial = serials.get()[base] || null;
    this.name = this.via? `serial ${this.serial}` : this.ip; this.d = {}; this.state = null; this.modes = []; this.active = null; this.ws = null;
    this.online = null; this.lastCheck = null; this.lastOnline = null; this.loaded = false; this.assoc = null;
    this.el = this.render(); $('#grid').appendChild(this.el); scheduleAlign(); }

  render(){
    const el = document.createElement('section'); this.el = el; el.className = 'win card'; el.dataset.win = 'spk:' + this.base; el.dataset.state = 'open';
    el.innerHTML = `
      <div class="win-bar">
        <span class="dot"></span><span class="side-mark" title="Physical side, derived from the stereo pair channels or from “Left”/“Right” in the name. Cards are placed left → right accordingly."></span>
        <h2 class="win-h"><button class="win-title" type="button" aria-expanded="true"><span class="name">${esc(this.name)}</span></button></h2>
        <span class="role-mark" title="Stereo pair role (PRI = primary, SEC = secondary). The PRIMARY holds the pair settings, streams to the SECONDARY over its own Wi-Fi access point (SpeakerLink-<serial>) and proxies its API; the SECONDARY is reachable only through the primary."><span class="rm-f"></span><span class="rm-s"></span></span>
        <span class="btchip" data-v="btchip" data-tip="Bluetooth: shown while a device is connected or the speaker is in pairing mode."></span>
        <span class="wsum" data-v="wsum"></span>
        <span class="health dim" data-tip="${esc(TIP.status)}">CHECKING</span>
        <span class="win-tools">${WB_MIN}${WB_CLOSE}</span>
      </div>
      <div class="win-body"><div class="win-inner"><div class="win-pad">
      <div class="sub cardsub"><span class="si">${esc(this.via? this.serial+' via '+this.via : this.ip)}</span><span class="src"><span class="si">–</span><span class="si">–</span></span><span class="si nw"><span class="hstat"></span><button class="sm ghost xs" data-a="reload" aria-label="Reload" title="Reload everything from the speaker.">⟳</button><button class="sm ghost xs" data-a="remove" data-quick title="Forget this speaker: removes the card and its address from the saved list. The speaker itself is not touched.">Forget</button></span></div>
      <div class="lastchg" data-v="lastchg">no changes yet</div>
      <div class="tabs">${['sound:Sound','modes:Modes','pair:Pairing','beolink:Beolink','play:Player','remote:Remote','sys:System','raw:Raw'].map(t=>{const [k,n]=t.split(':');return `<button data-tab="${k}"${k==='sound'?' class="on"':''} aria-pressed="${k==='sound'}">${n}</button>`}).join('')}</div>

      <div class="sec on" data-sec="sound">
        <div class="row"><label>Volume</label><input type="range" min="0" max="100" data-k="volume" aria-label="Volume"><span class="val" data-v="volume">–</span><button class="sm ghost" data-a="mute">Mute</button><span class="st" data-st="volume"></span></div>
        <div class="row"><label>Bass</label><input type="range" min="-6" max="6" data-k="bass" aria-label="Bass"><span class="val" data-v="bass">–</span><span class="st" data-st="bass"></span></div>
        <div class="row"><label>Treble</label><input type="range" min="-6" max="6" data-k="treble" aria-label="Treble"><span class="val" data-v="treble">–</span><span class="st" data-st="treble"></span></div>
        <div class="row"><span class="grp">${L('Directivity',TIP.directivity)}<span class="seg" role="group" aria-label="Directivity"><button data-dir="narrow">narrow</button><button data-dir="wide">wide</button></span><span class="st" data-st="directivity"></span></span>
          <span class="grp">${L('Loudness',TIP.loudness)}<span class="seg" role="group" aria-label="Loudness"><button data-loud="true">on</button><button data-loud="false">off</button></span><span class="st" data-st="loudness"></span></span>
          <span class="grp">${L('Fade-in',TIP.fadein)}<span class="seg" role="group" aria-label="Fade-in"><button data-fade="true">on</button><button data-fade="false">off</button></span><span class="st" data-st="fadein"></span></span></div>
        <div class="row" style="align-items:flex-start">${L('Beosonic',TIP.beosonic)}
          <div class="pad" data-pad title="${esc(TIP.beosonic)}"><canvas width="340" height="340"></canvas></div>
          <div class="ttbox">
            <div class="kv"><span>x (warm ↔ bright)</span><b data-v="ttx">–</b><span>y (relaxed ↔ energetic)</span><b data-v="tty">–</b></div>
            <div class="row"><span class="grp"><input type="number" step="0.05" min="-1" max="1" data-tt="x" placeholder="x" style="width:64px"><input type="number" step="0.05" min="-1" max="1" data-tt="y" placeholder="y" style="width:64px"></span><span class="grp"><button class="sm" data-a="tt-apply">Apply</button><button class="sm ghost" data-a="tt-reset">0,0</button></span><span class="st" data-st="toneTouch"></span></div>
          </div></div>
        <div class="row"><span class="grp">${L('Ambience',TIP.ambience)}<input type="number" step="0.1" data-adj="ambience" aria-label="Ambience" style="width:68px"></span><span class="grp">${L('Balance',TIP.balance)}<input type="number" step="0.1" data-adj="balance" aria-label="Balance" placeholder="–" style="width:68px"></span><span class="grp">${L('Fader',TIP.fader)}<input type="number" step="0.1" data-adj="fader" aria-label="Fader" placeholder="–" style="width:68px"></span><span class="grp">${L('Beamforming',TIP.beamforming)}<input type="number" step="1" data-adj="advancedBeamforming" aria-label="Beamforming" style="width:68px"></span></div>
        <div class="row"><span class="grp">${L('Compression',TIP.compression)}<select data-adj="compression" aria-label="Compression"><option value="false">off</option><option value="medium">medium</option><option value="maximum">maximum</option></select><button class="sm" data-a="adj-apply" title="Apply ambience, balance, fader, beamforming and compression. ${esc(TIP.exp)}">Apply</button></span><span class="st" data-st="adj"></span></div>   <!-- the four numeric adjustments share a row; the select, Apply and its badge stay on one line in a 430 px row -->
        <h3 title="${esc(TIP.rc)}">Room compensation</h3>
        <div class="kv"><span>Status</span><b data-v="rc">–</b><span>Last run</span><b data-v="rcrun">–</b><span>Result</span><b data-v="rcres">–</b><span title="Correction algorithm version / number of filter coefficient sets the speaker holds; 0 / 0 = no usable measurement.">Algorithm / coefficients</span><b data-v="rcv">–</b><span title="Where the measurement placed the speaker: free = away from walls, nearWall = close to a wall.">Placement</span><b data-v="rcp">–</b><span title="${esc(TIP.rcmode)}">In active mode</span><b data-v="rcmode">–</b></div>
        <div class="row"><button class="sm olive" data-a="rc-run" title="${esc(TIP.rc)} The microphone must be on. Takes about a minute.">Run calibration</button><span class="st" data-st="rc"></span>
          <span class="grp"><span class="seg" role="group" aria-label="Room compensation" title="${esc(TIP.rcmode)}"><button data-rcm="on">correction on</button><button data-rcm="off">bypass</button></span><span class="st" data-st="rcm"></span></span>
          <span class="sub" data-v="rcnote" style="margin:0;color:var(--err-t);font-weight:600;display:none"></span></div>
        <div class="rcchart" data-v="rcchart" hidden></div>
        <div class="sub" style="margin:0 0 6px">The correction (measured room response → filter) is computed inside the speaker; the API has no route to type gains in by hand. What you control: run the calibration, and switch the correction on or off per listening mode — here for the active mode, or per mode in the editor on the Modes tab.</div>
        <div class="kv"><span>Power</span><b data-v="power">–</b><span>Track</span><b data-v="track">–</b><span>Microphone</span><b data-v="mic">–</b></div>
        <div class="row"><button class="sm olive" data-cmd="prev" aria-label="Previous track" title="Previous track">⏮</button><button class="sm olive" data-cmd="play" aria-label="Play" title="Play">▶</button><button class="sm olive" data-cmd="pause" aria-label="Pause" title="Pause">❚❚</button><button class="sm olive" data-cmd="skip" aria-label="Next track" title="Next track">⏭</button><span class="st" data-st="play"></span>
          <button class="sm ghost" data-a="standby" title="${esc(TIP.standby)}">Standby</button><span class="st" data-st="standby"></span></div>
      </div>

      <div class="sec" data-sec="modes">
        <div class="modenote" data-v="modenote" hidden></div>
        <div class="row"><label>Modes</label><span class="chips modes"></span><span class="st" data-st="mode"></span></div>
        <h3>Edit / create</h3>
        <div class="row"><span class="grp"><label>Mode</label><select data-m="id" aria-label="Mode"><option value="">— new —</option></select></span><span class="grp"><label>Name</label><input type="text" data-m="name" placeholder="name" style="width:130px">
          <select data-m="role" aria-label="Role" title="${esc(TIP.role)}"><option>standalone</option><option>multichannel</option><option>all</option></select></span></div>
        <div class="row"><span class="grp">${L('Directivity',TIP.directivity)}<select data-m="dir" aria-label="Directivity"><option>narrow</option><option>wide</option><option>omni</option><option>front</option><option>left</option><option>right</option><option>standalone</option></select></span>
          <span class="grp">${L('Beosonic',TIP.beosonic)}<input type="number" step="0.05" min="-1" max="1" data-m="x" placeholder="x" style="width:68px"><input type="number" step="0.05" min="-1" max="1" data-m="y" placeholder="y" style="width:68px"></span>
          <span class="grp">${L('PL preset',TIP.plpreset)}<input type="number" step="1" min="0" data-m="preset" aria-label="PL preset" style="width:64px"></span>
          <span class="grp">${L('Room comp.',TIP.rcedit)}<select data-m="rc" aria-label="Room compensation"><option value="">as is</option><option value="on">correction on</option><option value="off">bypass</option></select></span></div>
        <div class="row"><button class="sm" data-a="mode-save" title="${esc(TIP.exp)}">Save</button><span class="st" data-st="modesave"></span></div>
      </div>

      <div class="sec" data-sec="pair">
        <div class="kv"><span title="${esc(TIP.speakerlink)}">SpeakerLink</span><b data-v="sl">–</b><span>This speaker</span><b data-v="slrole">–</b><span>Association</span><b data-v="assoc">–</b><span>Secondaries</span><b data-v="slsec">–</b></div>
        <div class="row"><button class="sm" data-a="wiz-here">Pair with another speaker…</button><button class="sm danger" data-a="unpair">Unpair</button><span class="st" data-st="pair"></span></div>
        <pre class="out" data-out="pair" tabindex="0" role="region" aria-label="Pairing output"></pre>
      </div>

      <div class="sec" data-sec="beolink">
        <div class="row"><label>Peers</label><span class="peers chips"></span><span class="st" data-st="peers"></span></div>
        <div class="row"><button class="sm ghost" data-a="bl-leave">Leave session</button><button class="sm danger" data-a="bl-allstandby" title="Broadcast standby to every Beolink device on the network.">All Beolink to standby</button></div>
        <h3>Beolink settings</h3>
        <div class="row"><span class="grp">${L('Transport',TIP.transport)}<select data-bl="audioTransport" aria-label="Transport"><option>auto</option><option>v1</option><option>v2</option></select></span>
          <span class="grp">${L('PTP mode',TIP.ptp)}<input type="text" data-bl="ptpMode" aria-label="PTP mode" style="width:140px"></span>
          <label class="link" title="${esc(TIP.joinpaused)}"><input type="checkbox" data-bl="allowJoiningPausedExperience"> join while paused</label>
          <label class="link" title="${esc(TIP.retrans)}"><input type="checkbox" data-bl="enableRetransmissions"> retransmissions</label></div>
        <div class="row"><span class="grp">${L('Latency, ms',TIP.latency)}wired <input type="number" data-bl="wiredMs" aria-label="Latency wired" style="width:76px"></span><span class="grp">wireless <input type="number" data-bl="wirelessMs" aria-label="Latency wireless" style="width:76px"><button class="sm" data-a="bl-apply">Apply</button></span><span class="st" data-st="bl"></span></div>
      </div>

      <div class="sec" data-sec="play">
        <div class="row"><label>Source</label><span class="chips sources"></span><span class="st" data-st="source"></span></div>
        <div class="row"><label>Presets</label><span class="chips presets"></span><span class="st" data-st="preset"></span></div>
        <div class="row"><label>Scenes</label><span class="chips scenes"></span><span class="st" data-st="scene"></span></div>
        <div class="sub" data-v="nowplay" style="margin:0 0 6px" title="What the speaker reports as playing; the highlighted preset or scene is the one whose content matches it.">now: –</div>
        <div class="row"><span class="grp"><label>Queue</label><label class="link"><input type="checkbox" data-q="shuffle"> shuffle</label></span><label class="link"><input type="checkbox" data-q="gapless"> gapless</label><label class="link" title="Remove items from the queue once played."><input type="checkbox" data-q="consume"> consume</label>
          <span class="grp"><label>Repeat</label><select data-q="repeat" aria-label="Repeat"><option>none</option><option>all</option><option>track</option></select><button class="sm" data-a="q-apply">Apply</button></span><span class="st" data-st="queue"></span></div>
        <div class="row"><span class="grp"><label>Seek, s</label><input type="number" data-seek aria-label="Seek" style="width:68px"><button class="sm" data-a="seek" aria-label="Seek">→</button></span><span class="grp grow"><label>URI</label><input type="text" data-uri aria-label="URI" placeholder="http://…/stream.mp3" style="flex:1;min-width:160px"><button class="sm" data-a="uri">Play</button></span><span class="st" data-st="uri"></span></div>
        <h3 title="${esc(TIP.overlay)}">Speak / overlay</h3>
        <div class="row"><input type="text" data-tts="text" placeholder="text to speak on this speaker" style="flex:1;min-width:160px"><select data-tts="voice" aria-label="Voice" title="macOS voice that renders the words on this Mac." style="max-width:170px"></select><input type="number" data-tts="vol" placeholder="vol" min="0" max="100" style="width:64px" title="Overlay volume 0–100; empty = current volume."><button class="sm" data-a="tts">Speak</button><span class="st" data-st="tts"></span></div>
        <div class="row"><select data-ovsel aria-label="Test sound" title="Test sounds served from this Mac."><option value="">test sound…</option></select><input type="text" data-ovuri placeholder="or a link to an mp3/wav/flac" title="A direct http(s) link to an mp3, wav or flac file." style="flex:1;min-width:160px"><input type="number" data-ov="vol" placeholder="vol" min="0" max="100" style="width:64px" title="Overlay volume 0–100; empty = current volume."><button class="sm" data-a="ov-uri">Play over</button><span class="st" data-st="ov"></span></div>
        <h3 data-tip="${esc(TIP.bt)}">Bluetooth</h3>
        <div class="kv"><span>Status</span><b data-v="btstat">–</b><span>Pairing mode</span><b data-v="btpair">–</b><span>Paired devices</span><b data-v="btcount">–</b></div>
        <div class="row"><span class="chips btlist"></span><span class="st" data-st="bt"></span></div>
        <div class="sub" style="margin:2px 0 0">To pair a new phone or computer: touch the top plate so the controls light up, then hold the Bluetooth symbol until its light flashes blue — the speaker is discoverable for about a minute. The API has no route for this; the panel reports the pairing state live when the speaker announces it.</div>
      </div>

      <div class="sec" data-sec="remote">
        <div class="row"><span class="grp"><label>Key</label><select data-rk aria-label="Key" style="min-width:160px"></select><button class="sm" data-a="rk">Press</button></span><span class="st" data-st="rk"></span></div>
        <div class="row" style="align-items:flex-start"><label>Remote menu</label><span class="chips rmenu"></span><span class="st" data-st="rmenu"></span></div>
        <div class="kv"><span>Bluetooth remotes</span><b data-v="remotes">–</b><span>Bluetooth devices</span><b data-v="btdev">–</b></div>
      </div>

      <div class="sec" data-sec="sys">
        <div class="row"><span class="grp"><label>Name</label><input type="text" data-sys="name" aria-label="Name" style="width:200px"><button class="sm" data-a="rename">Rename</button></span><span class="st" data-st="name"></span></div>
        <div class="row right"><span class="st" data-st="power"></span><button class="sm danger" data-a="reboot" title="${esc(TIP.reboot)}">Reboot</button>
          <button class="sm danger" data-a="remove" title="Forget this speaker: removes the card and its address from the saved list. The speaker itself is not touched.">Forget speaker</button></div>
        <div class="row"><span class="grp"><label>Volume limits</label>default <input type="number" min="0" max="100" data-vs="default" aria-label="Default volume" style="width:68px"></span><span class="grp">max <input type="number" min="0" max="100" data-vs="maximum" aria-label="Max volume" style="width:68px"><button class="sm" data-a="vs-apply">Apply</button></span><span class="st" data-st="vs"></span></div>
        <div class="row"><span class="grp"><label>Updates</label><label class="link"><input type="checkbox" data-sys="autoupdate"> automatic update</label><button class="sm" data-a="autoupdate">Apply</button></span><span class="st" data-st="swu"></span></div>
        <div class="row"><span class="grp">${L('Proximity',TIP.proximity)}<label class="link"><input type="checkbox" data-sys="proximity"> sensor enabled</label><button class="sm" data-a="proximity">Apply</button></span><span class="st" data-st="prox"></span></div>
        <div class="row"><span class="grp">${L('Powerlink',TIP.powerlink)}<label class="link"><input type="checkbox" data-pl="enabled"> enabled</label></span><span class="grp"><label>Channel</label><select data-pl="channel-select" aria-label="Channel"><option>left</option><option>right</option></select></span><span class="grp"><label>Latency</label><input type="number" data-pl="audio-latency-ms" aria-label="Latency" style="width:68px"> ms <button class="sm" data-a="pl-apply">Apply</button></span><span class="st" data-st="pl"></span><span data-v="plstat" class="sub"></span></div>
        <h3>Speaker</h3><table class="t" data-t="product"></table>
        <h3>Network</h3><table class="t" data-t="network"></table>
        <div class="kv"><span>Alarms / timers</span><b data-v="alarms">–</b></div>
      </div>

      <div class="sec" data-sec="raw">
        <div class="row"><select data-raw="route" aria-label="Route" style="max-width:100%"></select></div>
        <div class="row"><select data-raw="method" aria-label="Method"><option>GET</option><option>PUT</option><option>POST</option><option>DELETE</option></select><input type="text" data-raw="path" style="flex:1;min-width:200px" placeholder="sound/settings"><button class="sm" data-a="raw-send">Send</button></div>
        <textarea data-raw="body" placeholder="JSON body (PUT/POST)"></textarea>
        <pre class="out" data-out="raw" tabindex="0" role="region" aria-label="Raw output"></pre>
      </div>
      </div></div></div>`;

    $$('[data-tab]', el).forEach(b => b.onclick = () => { $$('[data-tab]', el).forEach(x => setPressed(x, x===b)); $$('.sec', el).forEach(s => s.classList.toggle('on', s.dataset.sec===b.dataset.tab)); UI.set('spk:'+this.base, { tab: b.dataset.tab }); scheduleAlign(); });
    // A field the user has edited and not yet applied keeps its value: the 5 s repaint skips fields marked dirty (see paint()). The mark
    // goes when a write that covers the field succeeds, on ⟳ and on Reset. Setting .value from code fires no event, so it marks nothing.
    const mark = e => { const t = e.target; if(t.matches?.('[data-adj],[data-tt],[data-bl],[data-q],[data-vs],[data-sys],[data-pl]')) t.dataset.dirty = '1'; };
    el.addEventListener('input', mark); el.addEventListener('change', mark);
    $$('input[type=range]', el).forEach(r => { r.addEventListener('input', () => $(`[data-v="${r.dataset.k}"]`, el).textContent = fmt(r.dataset.k, +r.value)); r.addEventListener('change', () => this.set(r.dataset.k, +r.value, true));
      const end = () => { delete r.dataset.drag; }; r.addEventListener('pointerdown', () => { r.dataset.drag = '1'; }); r.addEventListener('pointerup', end); r.addEventListener('pointercancel', end); });
    $$('[data-dir]', el).forEach(b => b.onclick = () => this.set('directivity', b.dataset.dir, true));
    $$('[data-loud]', el).forEach(b => b.onclick = () => this.set('loudness', b.dataset.loud==='true', true));
    $$('[data-fade]', el).forEach(b => b.onclick = () => this.set('fadein', b.dataset.fade==='true', true));
    $$('[data-cmd]', el).forEach(b => b.onclick = () => { const c = b.dataset.cmd; const exp = { play:'started', pause:'paused' }[c];
      this.apply({ key:'play', label: ({ prev:'previous track', skip:'next track' })[c] || c, method:'POST', path:`playback/command/${c}`, expected:exp, verifyMs:[800,2000,4000], read: exp? () => this.readState(st => st.playback?.state?.value) : undefined }); });
    const A = (name, fn) => { const b = $(`[data-a="${name}"]`, el); if(b) b.onclick = () => { if(!markedOff(b)) fn(); }; };   // as on a disabled button, a press on one setDisabled() marked does nothing
    A('mute', () => { const m = !(this.state?.volume?.muted?.muted); this.apply({ key:'volume', label:'mute', method:'PUT', path:'sound/volume/mute', body:{muted:m}, expected:m, read: () => this.readState(st => !!st.volume?.muted?.muted) }); });
    A('standby', () => this.apply({ key:'standby', label:'standby', method:'PUT', path:'state/standby', expected:true, read: () => this.readState(st => /standby/i.test(st.powerState?.value||'')) }));
    A('reload', () => { this.clean('[data-dirty]'); this.load(); });
    $$('[data-a="remove"]', el).forEach(b => b.onclick = () => { if(confirm(`${this.name}: forget this speaker? The card is removed and the address leaves the saved list.`)) removeSpeaker(this.base); });
    A('tt-apply', () => { const x = numIn($('[data-tt="x"]', el)), y = numIn($('[data-tt="y"]', el)); if(x===null || y===null){ this.st('toneTouch', 'fail', 'enter both x and y'); return; } this.setTone(x, y, true); });
    A('tt-reset', () => this.setTone(0, 0, true));
    A('adj-apply', async () => { const want = {}; for(const k of ['ambience','balance','fader','advancedBeamforming']){ const v = $(`[data-adj="${k}"]`, el).value; if(v!=='') want[k] = +v; }
      const c = $('[data-adj="compression"]', el).value; want.compression = c==='false'? false: c;
      const gen = RESET_GEN; this.st('adj','pending','sending…'); let failed = null;
      for(const [k,v] of Object.entries(want)){ try { await this.call('PUT', `sound/settings/adjustments/${k}`, {value:v}); } catch(e){ failed = `${k}: ${e.message}`; break; } }
      if(failed){ const rst = gen!==RESET_GEN; this.st('adj','fail', rst? 'cancelled by Reset' : 'failed', failed); this.lastChange(rst? 'adjustments: cancelled by Reset' : `adjustments: FAILED — ${failed}`, true); return; }   // as apply() says of its own write
      if(await this.apply({ key:'adj', label:'adjustments', method:'GET', path:'state', okText:'applied', expected:want, tolerance:0.011, read: () => this.readState(st => { const a = st.soundSettings?.adjustments||{}; const o = {}; for(const k of Object.keys(want)) o[k] = a[k]; return o; }) })) this.clean('[data-adj]'); });
    // The speaker keeps the result of the previous run, so "done" alone proves nothing. This run counts once the speaker has shown it:
    // it reports that it is calibrating, a run state other than done/error, or a new time stamp. Without any of these the badge says "started", not "applied".
    A('rc-run', async () => { if(!confirm(`${this.name}: run the calibration? The speaker plays test sweeps.`)) return;
      const gen = RESET_GEN, before = this.state?.soundSettings?.roomCompensation?.lastRun?.timeStamp; let mine = false, polled = false;
      const ok = await this.apply({ key:'rc', label:'room compensation', method:'PUT', path:'sound/settings/roomCompensation', body:{value:'simple'}, okText:'applied', expected:'done', timeoutMs:30000, verifyMs:[1500, 4000, 8000, 15000, 30000, 60000, 90000],
        read: () => this.readState(st => { const rc = st.soundSettings?.roomCompensation, r = rc?.lastRun; polled = true;
          if(st.systemState==='roomCompensation'){ mine = true; return 'calibrating'; }   // still measuring: lastRun is the previous run's until it ends
          if((r?.state && r.state!=='done' && r.state!=='error') || (r?.timeStamp && r.timeStamp!==before)) mine = true;
          if(!mine) return 'no new run reported yet';
          return r?.state==='done' ? (rc.version?.coefficients > 0 ? 'done' : 'done but no coefficients — microphone off?') : (r?.state==='error' ? `error: ${rcErrText(r.error) || r.error}` : r?.state); }) });
      if(!ok && polled && !mine && gen===RESET_GEN && isCurrent(this) && $('[data-st="rc"]', el).classList.contains('fail')){
        this.st('rc', 'sent', `started ${hms()}`, 'The speaker accepted the request but has not reported a new run within 90 s. See “Last run” above for what it holds.'); this.lastChange(`room compensation: started ${hms()}, no new run reported yet`); } });
    this.initPad($('[data-pad]', el));
    $('[data-m="id"]', el).onchange = () => this.fillModeForm();
    A('mode-save', () => this.saveMode());
    A('wiz-here', () => openWizard(this));
    A('unpair', () => { if(this.isSecondary()){ this.st('pair', 'fail', 'unpair from the primary’s card'); return; } if(confirm(`${this.name}: unpair the two speakers?`)) this.unpair(); });
    A('bl-leave', () => this.apply({ key:'peers', label:'Beolink leave', method:'POST', path:'beolink/leave' }).then(() => setTimeout(refreshAll, 1500)));   // nothing to read back: reported as sent
    A('bl-allstandby', () => { if(confirm('Send every Beolink device to standby?')) this.apply({ key:'peers', label:'all standby', method:'POST', path:'beolink/allstandby', expected:true, verifyMs:[2000,5000], read: () => this.readState(st => /standby/i.test(st.powerState?.value||'')) }).then(refreshAll); });
    A('bl-apply', async () => { const want = { audioTransport: $('[data-bl="audioTransport"]', el).value, ptpMode: $('[data-bl="ptpMode"]', el).value, allowJoiningPausedExperience: $('[data-bl="allowJoiningPausedExperience"]', el).checked, enableRetransmissions: $('[data-bl="enableRetransmissions"]', el).checked };
      const ok = await this.apply({ key:'bl', label:'Beolink settings', method:'PUT', path:'beolink/settings', body:want, okText:'applied', expected:want, read: () => this.readD('beolink/settings', v => ({ audioTransport:v.audioTransport, ptpMode:v.ptpMode, allowJoiningPausedExperience:v.allowJoiningPausedExperience, enableRetransmissions:v.enableRetransmissions })) });
      if(ok) this.clean('[data-bl="audioTransport"],[data-bl="ptpMode"],[data-bl="allowJoiningPausedExperience"],[data-bl="enableRetransmissions"]');
      const w = numIn($('[data-bl="wiredMs"]', el)), wl = numIn($('[data-bl="wirelessMs"]', el));
      if(ok && w!==null && wl!==null && await this.apply({ key:'bl', label:'Beolink latency', method:'PUT', path:'beolink/latency', body:{wiredMs:w, wirelessMs:wl}, okText:'applied', expected:{wiredMs:w, wirelessMs:wl}, read: () => this.readD('beolink/latency', v => ({wiredMs:v.wiredMs, wirelessMs:v.wirelessMs})) })) this.clean('[data-bl="wiredMs"],[data-bl="wirelessMs"]'); });
    A('q-apply', () => { const want = { shuffle: $('[data-q="shuffle"]', el).checked, gapless: $('[data-q="gapless"]', el).checked, consume: $('[data-q="consume"]', el).checked, repeat: $('[data-q="repeat"]', el).value };
      this.apply({ key:'queue', label:'queue settings', method:'PUT', path:'playback/queue/settings', body:want, okText:'applied', expected:want, read: () => this.readD('playback/queue/settings', v => ({shuffle:!!v.shuffle, gapless:!!v.gapless, consume:!!v.consume, repeat:v.repeat})) }).then(ok => ok && this.clean('[data-q]')); });
    A('seek', () => { const s = numIn($('[data-seek]', el)); if(s===null || s < 0){ this.st('uri', 'fail', 'enter a position in seconds'); return; } this.apply({ key:'uri', label:'seek', method:'PUT', path:`playback/seek?position_ms=${Math.round(s*1000)}` }); });
    // "started" alone does not show that this URI plays: music that was already on gives the same state. A clip served by this Mac must
    // also be downloaded by the speaker; for any other URI there is nothing to check, so it is reported as sent.
    A('uri', () => { const u = $('[data-uri]', el).value.trim(); if(!u) return; const file = ourClip(u), t0 = Date.now() - 1000;
      this.apply({ key:'uri', label:'play URI', method:'POST', path:'playback/uri', body:{location:u}, expected: file? 'started' : undefined, verifyMs:[1500,4000,8000],
        read: file? async () => { const v = await this.readState(st => st.playback?.state?.value); return v==='started' && !(await mediaDownloads(t0, file))? `started, but the speaker has not fetched ${file}` : v; } : undefined }); });
    $$('[data-rcm]', el).forEach(b => b.onclick = () => { if(!markedOff(b)) this.setRcMode(b.dataset.rcm==='on'); });
    A('tts', async () => { const t = $('[data-tts="text"]', el).value.trim(); if(!t) return; const v = $('[data-tts="vol"]', el).value, voice = $('[data-tts="voice"]', el).value;
      const gen = RESET_GEN; this.st('tts', 'pending', 'rendering speech on this Mac…');
      let r; try { r = await sayRender(t, voice); } catch(e){ if(gen!==RESET_GEN || !isCurrent(this)) return; this.st('tts', 'fail', 'failed', e.message); this.lastChange(`speak: FAILED — ${e.message}`, true); log(`${this.name}: speak — ${e.message}`, 'e'); return; }
      if(gen!==RESET_GEN || !isCurrent(this)) return;   // Reset while the clip was rendered: nothing is played
      this.playOverlay('tts', `speak “${t.length > 28? t.slice(0,28)+'…' : t}”`, r.url, v===''? undefined : +v); });
    $('[data-ovsel]', el).onchange = () => { const v = $('[data-ovsel]', el).value; if(v && INFO.media_base) $('[data-ovuri]', el).value = `${INFO.media_base}/${v}`; };
    A('ov-uri', () => { const u = $('[data-ovuri]', el).value.trim(); if(!u) return; if(!/^https?:\/\//i.test(u)){ this.st('ov', 'fail', 'failed', 'The speaker fetches the clip itself: give it a direct http(s) link to an audio file (mp3/wav/flac).'); return; } const v = $('[data-ov="vol"]', el).value; this.playOverlay('ov', 'overlay', u, v===''? undefined : +v); });
    A('rk', () => { const k = $('[data-rk]', el).value; if(k) this.apply({ key:'rk', label:`key ${k}`, method:'POST', path:`remote/key/${encodeURIComponent(k)}/trigger` }); });
    A('rename', () => { const n = $('[data-sys="name"]', el).value.trim(); if(n && confirm(`${this.name}: rename to “${n}”?`)) this.rename(n).then(ok => ok && this.clean('[data-sys="name"]')); });
    A('reboot', () => { if(confirm(`${this.name}: reboot the speaker?`)) this.apply({ key:'power', label:'reboot', method:'PUT', path:'state/reboot' }); });
    A('vs-apply', () => { const d = numIn($('[data-vs="default"]', el)), m = numIn($('[data-vs="maximum"]', el)); if(d===null || m===null){ this.st('vs', 'fail', 'enter both the default and the maximum volume'); return; } const want = { default:{level:d}, maximum:{level:m} }; this.apply({ key:'vs', label:'volume limits', method:'PUT', path:'sound/volume/settings', body:want, okText:'applied', expected:want, read: () => this.readD('sound/volume/settings', v => ({default:{level:v.default?.level}, maximum:{level:v.maximum?.level}})) }).then(ok => ok && this.clean('[data-vs]')); });
    A('autoupdate', () => { const v = $('[data-sys="autoupdate"]', el).checked; this.apply({ key:'swu', label:'automatic update', method:'PUT', path:'softwareupdate/settings', body:{automaticUpdate:v}, expected:v, read: () => this.readD('softwareupdate/settings', x => !!x.automaticUpdate) }).then(ok => ok && this.clean('[data-sys="autoupdate"]')); });
    A('proximity', () => { const on = $('[data-sys="proximity"]', el).checked; this.apply({ key:'prox', label:'proximity sensor', method:'PUT', path:'proximity/settings', body:{disabled:!on}, expected:on, read: () => this.readD('proximity/settings', x => !x.disabled) }).then(ok => ok && this.clean('[data-sys="proximity"]')); });
    A('pl-apply', () => { const want = { disabled: !$('[data-pl="enabled"]', el).checked, 'channel-select': $('[data-pl="channel-select"]', el).value, 'audio-latency-ms': numIn($('[data-pl="audio-latency-ms"]', el)) };
      if(want['audio-latency-ms']===null){ this.st('pl', 'fail', 'enter the audio latency in ms'); return; }
      this.apply({ key:'pl', label:'Powerlink', method:'PUT', path:'powerlink/settings', body:want, okText:'applied', expected:want, read: () => this.readD('powerlink/settings', v => ({disabled:v.disabled, 'channel-select':v['channel-select'], 'audio-latency-ms':v['audio-latency-ms']})) }).then(ok => ok && this.clean('[data-pl]')); });
    const rsel = $('[data-raw="route"]', el); ROUTES.forEach(([m,p,b],i) => { const o = document.createElement('option'); o.value = i; o.textContent = `${m} ${p}`; rsel.appendChild(o); });
    rsel.onchange = () => { const [m,p,b] = ROUTES[+rsel.value]; $('[data-raw="method"]', el).value = m; $('[data-raw="path"]', el).value = p.replace(' (unpair)',''); $('[data-raw="body"]', el).value = b || ''; };
    rsel.onchange();
    A('raw-send', async () => { const m = $('[data-raw="method"]', el).value, p = $('[data-raw="path"]', el).value.trim(), bt = $('[data-raw="body"]', el).value.trim(); let body;
      if(bt){ try { body = JSON.parse(bt); } catch(e){ return this.out('raw', 'invalid JSON: '+e.message); } }
      // Every write is confirmed: the speaker's API has no undo, and an empty {} can reset a whole group of settings.
      if(m!=='GET'){ if(/friendlyname/i.test(p) && typeof body==='string') return this.out('raw', 'not sent: a bare string would erase the speaker’s name. Send {"friendlyName": "…"} instead.');
        const risky = /reboot|factoryreset|softwareupdate|association|speakerlink\/role|bluetooth|allstandby/i.test(p) || (body!==undefined && JSON.stringify(body)==='{}');
        if(!confirm(`${this.name}: send ${m} ${p}${body!==undefined? ' with a body' : ''}?${risky? '\n\nThis can reset, restart or unpair the speaker.' : ''}`)) return; }
      try { this.out('raw', await this.call(m, p, body)); } catch(e){ this.out('raw', e.message); } });
    // restore this card's window state and active tab from openbeosound.ui
    const saved = UI.get('spk:'+this.base); el.dataset.state = saved.s || 'open'; winAria(el, el.dataset.state==='open');
    if(saved.tab && saved.tab!=='sound') $$('[data-tab]', el).find(b => b.dataset.tab===saved.tab)?.click();   // matched against the tabs that exist, never put into a selector
    return el;
  }

  // ---- health: every 5 s, GET state with a 3 s timeout; one-word status
  async check(){
    const t = new Date(), gen = RESET_GEN; let ok = false;
    try { const n = this.askState(), st = await api(this.base, 'GET', 'state', undefined, 3000); ok = true; this.takeState(st, n); } catch { ok = false; }
    if(!isCurrent(this) || gen!==RESET_GEN) return;   // forgotten while the request was in flight, or cancelled by Reset, which checks again
    const was = this.online; this.online = ok; this.lastCheck = t; if(ok) this.lastOnline = t;
    this.paintHealth();
    // The first check that answers after an outage, a Reset or on a new card colours the dot now. The load it starts paints only at its
    // end, so until the card is painted again its bar would show the status word with a dot that says the speaker does not answer or is
    // being checked.
    if(ok && was!==true) this.paintDot();
    // window auto-state: a card that is offline on its very first check (and has no stored state) minimises itself; it opens again the first time it is online while still marked auto
    const key = 'spk:'+this.base; if(this.firstCheck===undefined){ this.firstCheck = false; const cur = UI.get(key); if(!ok && (!cur.s || cur.auto)) setWin(key, 'min', { user:false }); }
    if(ok && this.el.dataset.state==='min' && UI.get(key).auto) setWin(key, 'open', { user:false });
    if(ok && (was===false || !this.loaded || this.needsLoad) && !this.loading) { log(`${this.name} [${this.base}]: online — loading`, 'g'); this.load(); }
    else if(ok){ this.paint(); this.retryAssoc(); }
    else if(!ok && was!==false) { log(`${this.name} [${this.base}]: OFFLINE (no answer within 3 s)`, 'e'); this.dropWs(); this.assoc = null; this.needsLoad = true; suggestPairing(); }
  }
  // A card whose association could not be read asks for it again on its next checks, a few times only: another product may have no such route.
  async retryAssoc(){
    if(this.via || this.assoc || !this.loaded || this.loading || (this.assocTries||0) >= 5) return;
    this.assocTries = (this.assocTries||0) + 1; const gen = RESET_GEN; let x; try { x = await this.readAssoc(); } catch { return; }
    if(!x?.type || gen!==RESET_GEN || !isCurrent(this) || !this.online || this.assoc) return;
    this.assoc = x; this.paint(); this.discoverSecondaries(); suggestPairing();
  }
  // The card's dot from the power state the card holds, for a speaker that answers.
  paintDot(){ const pw = this.state?.powerState?.value || '?'; $('.dot', this.el).className = 'dot ' + (pw==='on'?'on': pw.includes('tandby')?'standby':''); }
  paintHealth(){
    const h = $('.health', this.el), s = $('.hstat', this.el);
    // as on a new card: nothing is known, so the status (word, tooltip, dot, border, last check or answer) shows no sign of an earlier outage or power state
    if(this.online===null){ h.textContent = 'CHECKING'; h.className = 'health dim'; h.dataset.tip = TIP.status; s.textContent = ''; this.el.classList.remove('offline'); $('.dot', this.el).className = 'dot'; updateSetupSum(); return; }
    if(!this.online){ h.textContent = 'OFFLINE'; h.className = 'health off'; h.dataset.tip = `No answer within 3 s. Last check ${hms(this.lastCheck)}.` + (this.lastOnline? ` Last seen online ${dateTime(this.lastOnline)}.` : ' Not seen since the page opened.'); s.textContent = this.lastOnline? `last seen online ${dateTime(this.lastOnline)}` : 'not seen since the page opened'; this.el.classList.add('offline'); $('.dot', this.el).className = 'dot err'; updateSetupSum(); return; }
    const [word, cls] = statusWord(this.state);
    h.textContent = word; h.className = 'health ' + cls; h.dataset.tip = `${TIP.status}\nLast check ${hms(this.lastCheck)} · system ${this.state?.systemState||'?'} · power ${this.state?.powerState?.value||'?'} · playback ${this.state?.playback?.state?.value||'?'}`;
    s.textContent = `checked ${hms(this.lastCheck)}`; this.el.classList.remove('offline'); updateSetupSum();
  }

  // Unsaved edits: clean() drops the marks of the fields a successful write covered (or all of them) and repaints, so those fields follow the speaker again.
  clean(sel){ const marked = $$(sel, this.el).filter(i => i.dataset.dirty); if(!marked.length) return; marked.forEach(i => { delete i.dataset.dirty; }); if(this.loaded) this.paint(); }
  isSecondary(){ return !!this.via || roleOf(this)==='secondary'; }
  // Outcomes are read out to screen readers (announce), with the speaker's name. A lastChange() right after the badge names the control
  // as well, so it is read in place of the badge; an outcome that reaches only the badge ("enter a position in seconds") is read as it is.
  st(key, cls, text, title=''){ const b = $(`[data-st="${key}"]`, this.el); if(!b) return; b.className = 'st ' + cls; stText(b, text); if(title) b.dataset.tip = title; else delete b.dataset.tip; b.removeAttribute('title'); if(cls==='pending'){ b.dataset.since = Date.now(); b.dataset.base = text; } else delete b.dataset.since;
    if(['ok','fail','sent'].includes(cls)){ this.stSay = `${this.name}: ${text}${title? ' — '+title : ''}`; queueMicrotask(() => { if(this.stSay) announce(this.stSay); this.stSay = null; }); } scheduleAlign(); }
  lastChange(text, bad=false){ $('[data-v="lastchg"]', this.el).innerHTML = `last change: <b class="${bad?'bad':''}">${esc(text)}</b>`; this.stSay = null; announce(`${this.name}: ${text}`); }
  // Resolves true once the speaker reported the value (or accepted a request with nothing to read back), false when the write failed or
  // Reset cancelled it, and undefined when a newer write to the same control superseded it: that one has the outcome.
  async apply({ key, label, method, path, body, expected, read, tolerance=0, verifyMs=[500, 1200, 2500, 4000], timeoutMs, okText }){
    const gen = RESET_GEN;   // Reset in the middle: no further reads, no repaint of the badge Reset just cleared
    // A newer write to the same control supersedes this one: its result is the one the badge shows.
    this.applySeq = this.applySeq || {}; const seq = this.applySeq[key] = (this.applySeq[key] || 0) + 1;
    const stale = () => gen!==RESET_GEN || this.applySeq[key]!==seq || !isCurrent(this), lost = () => this.applySeq[key]!==seq? undefined : false;
    this.st(key, 'pending', 'sending…'); const t0 = Date.now();
    try { await this.call(method, path, body, timeoutMs); }
    catch(e){ if(this.applySeq[key]!==seq || !isCurrent(this)) return lost(); const rst = gen!==RESET_GEN; this.st(key, 'fail', rst? 'cancelled by Reset' : 'failed', e.message); this.lastChange(rst? `${label}: cancelled by Reset` : `${label}: FAILED — ${e.message}`, true); return false; }
    if(!read){ this.st(key, 'sent', `sent ${hms()}`, `The speaker accepted ${method} ${path}. There is no value to read back.`); this.lastChange(`${label}: sent ${hms()}`); return true; }
    let actual; this.st(key, 'pending', 'verifying…');
    for(const ms of verifyMs){
      const wait = ms - (Date.now()-t0); if(wait > 0) await sleep(wait);
      if(stale()) return lost();
      try { actual = await read(); } catch(e){ if(stale()) return lost(); actual = `read error: ${e.message}`; continue; }
      if(stale()) return lost();
      if(same(actual, expected, tolerance)){ const took = ((Date.now()-t0)/1000).toFixed(1);
        this.st(key, 'ok', `${okText || 'applied'} ${hms()}`, `The speaker reported ${j(actual)} back after ${took} s.`); this.lastChange(`${label}${okText? '' : ' = '+fmtv(expected)} · ${okText || 'applied'} ${hms()} (read back in ${took} s)`);
        log(`${this.name}: ${label} verified = ${j(actual)} (${took} s)`, 'g'); this.paint(); return true; }
    }
    if(stale()) return lost();
    this.st(key, 'fail', `mismatch: ${fmtv(actual)}`, `Expected ${j(expected)}; the speaker reports ${j(actual)} after ${verifyMs.at(-1)/1000} s.`);
    this.lastChange(`${label}: MISMATCH — expected ${fmtv(expected)}, speaker reports ${fmtv(actual)}`, true);
    log(`${this.name}: ${label} MISMATCH — expected ${j(expected)}, speaker reports ${j(actual)}`, 'e'); this.paint(); return false;
  }
  // askState() numbers a reading of the state, the list of listening modes or the active mode as it is asked for, and an event that
  // changes a shown part of the state, or the active mode, takes the next number as it arrives (onEvent). takeState(), takeModes() and
  // takeActive() store a reading only if its number is higher than that of the one the card holds, takeState() and takeModes() only
  // one that brought a state or a list. So a load or a refetch that waited for its other reads does not put back an older reading.
  // takeD() does the same, with a number from askState(), for a reading kept in this.d. A failed read (undefined) clears an older one
  // but takes no number: it says nothing, so a reading asked before it still counts. The event of the software update state numbers
  // d.softwareupdate.
  askState(){ return this.stateAsked = (this.stateAsked||0) + 1; }
  takeState(st, n){ if(st && n > (this.stateN||0)){ this.state = st; this.stateN = n; } }
  takeModes(list, n){ if(Array.isArray(list) && n > (this.modesN||0)){ this.modes = list; this.modesN = n; } }
  takeActive(v, n){ if(n > (this.activeN||0)){ this.active = v?.id ?? null; this.activeN = n; } }
  takeD(k, v, n){ const dN = this.dN ||= {}; if(!(n > (dN[k]||0))) return false; this.d[k] = v; if(v!==undefined) dN[k] = n; return true; }
  async readState(pick){ const n = this.askState(), st = await api(this.base,'GET','state', undefined, 6000); this.takeState(st, n); return pick(st); }
  async readModes(){ const n = this.askState(), list = await this.readD('sound/listening-modes'); this.takeModes(list, n); return list; }
  async readActive(){ const n = this.askState(), v = await this.readD('sound/listening-modes/active'); this.takeActive(v, n); return v?.id; }
  async readD(path, pick){ const n = this.askState(), v = await api(this.base,'GET',path, undefined, 6000); this.takeD(path, v, n); return pick? pick(v) : v; }
  // The association as the newest reading the card holds: this one, or one asked for after it that came back first (takeD).
  async readAssoc(){ const x = await this.readD('speakerlink/association'); return this.d['speakerlink/association'] ?? x; }
  out(which, v){ $(`[data-out="${which}"]`, this.el).textContent = typeof v==='string'? v : JSON.stringify(v, null, 1); }
  async call(method, path, body, timeoutMs){
    try { const r = await api(this.base, method, path, body, timeoutMs); log(`${this.name}: ${method} ${path}${body!==undefined?' '+j(body):''} ✓`); return r; }
    catch(e){ log(`${this.name}: ${e.message}`, /cancelled by Reset$/.test(e.message)? 'w' : 'e'); throw e; }   // a request that Reset cancelled is a warning, not an error: Reset is the user's own action
  }
  async set(k, v, propagate){
    const map = { volume:['sound/volume/level',{level:v}, st => st.volume?.level?.level], bass:['sound/settings/adjustments/bass',{value:v}, st => st.soundSettings?.adjustments?.bass],
      treble:['sound/settings/adjustments/treble',{value:v}, st => st.soundSettings?.adjustments?.treble], directivity:['sound/settings/adjustments/directivity',{value:v}, st => st.soundSettings?.adjustments?.directivity],
      loudness:['sound/settings/adjustments/loudness',{value:v}, st => st.soundSettings?.adjustments?.loudness], fadein:['sound/settings/adjustments/fadein',{value:v}, st => st.soundSettings?.adjustments?.fadein] };
    const [path, body, pick] = map[k];
    if(propagate && $('#linked').checked) for(const s of speakers.values()) if(s!==this && s.online) s.set(k, v, false);
    return this.apply({ key:k, label: k==='fadein'? 'fade-in' : k, method:'PUT', path, body, expected:v, read: () => this.readState(pick) });
  }
  async setTone(x, y, propagate){
    x = Math.max(-1, Math.min(1, +x.toFixed(2))); y = Math.max(-1, Math.min(1, +y.toFixed(2)));
    if(propagate && $('#linked').checked) for(const s of speakers.values()) if(s!==this && s.online) s.setTone(x, y, false);
    const ok = await this.apply({ key:'toneTouch', label:'Beosonic', method:'PUT', path:'sound/settings/toneTouch', body:{x, y}, expected:{x, y}, tolerance:0.011, read: () => this.readState(st => ({ x:+st.soundSettings?.toneTouch?.x, y:+st.soundSettings?.toneTouch?.y })) });
    if(ok) this.clean('[data-tt]'); return ok;
  }
  // overlay: POST overlay/play with a URI. When the clip is served from this Mac, the media log is the read-back: the speaker must actually
  // download it (a GET; its HEAD probe alone does not count).
  playOverlay(key, label, url, vol){
    const body = { uri:{ location:url } }; if(vol!==undefined && !Number.isNaN(vol)) body.volumeAbsolute = vol;
    const file = ourClip(url), ours = !!file; const t0 = Date.now() - 1000;
    return this.apply({ key, label, method:'POST', path:'overlay/play', body, timeoutMs:30000, expected: ours? 'fetched' : undefined, okText: ours? 'fetched by speaker' : undefined, verifyMs:[1200, 3000, 6000, 10000, 16000],
      read: ours? async () => { return (await mediaDownloads(t0, file))? 'fetched' : `accepted, but the speaker has not fetched ${file} (is the test-sound listener ${INFO.media_base} reachable from it?)`; } : undefined });
  }
  // room compensation on/off for the active listening mode: PUT the mode back with roomCompensation = [@internal] / [], read the stored value back, then
  // activate the mode again so that the change takes effect. Nothing the speaker reports shows whether it has (sound/features keeps reporting [@internal]
  // whatever the mode says — it lists the correction data set, not the mode's choice), so the badge says "re-activating…" while the activation is on its
  // way and "re-activation sent" once the speaker accepts it. The activation is guarded as apply() guards its own steps. Returns whether this call saw the
  // mode stored.
  async setRcMode(on){
    const m = this.modes.find(x => x.id===this.active); if(!m){ this.st('rcm', 'fail', 'failed', 'No active listening mode to edit.'); return false; }
    const body = { name:m.name, role:m.role, features:{ ...(m.features||{}), roomCompensation:{ value: on? ['@internal'] : [] } }, triggers:m.triggers||[] };
    const label = `room compensation ${on? 'on' : 'bypassed'} in mode ${m.name}`, act = `sound/listening-modes/${encodeURIComponent(m.id)}/activate`, gen = RESET_GEN;
    const write = this.apply({ key:'rcm', label, method:'PUT', path:`sound/listening-modes/${encodeURIComponent(m.id)}`, body, expected: on? '@internal' : 'off', okText:'stored in the mode', verifyMs:[800, 2000, 4000, 7000],
      read: async () => { const list = await this.readModes(); const v = list.find(x => x.id===m.id)?.features?.roomCompensation?.value; return Array.isArray(v)? (v.length? v.join(',') : 'off') : 'not stored'; } });
    const seq = this.applySeq.rcm;   // the number apply() gave this write before it first waited; a newer click on the switch takes the next
    if(!await write) return false;
    if(gen===RESET_GEN && this.applySeq.rcm===seq && isCurrent(this)) this.st('rcm', 'pending', 'stored, re-activating…');
    try { await this.call('POST', act); }
    catch(e){ if(this.applySeq.rcm===seq && isCurrent(this)){ const rst = gen!==RESET_GEN; this.st('rcm', 'fail', `stored, re-activation ${rst? 'cancelled by Reset' : 'failed'}`, e.message); this.lastChange(`${label}: stored, re-activation ${rst? 'cancelled by Reset' : 'FAILED — ' + e.message}`, true); } return true; }
    if(gen===RESET_GEN && this.applySeq.rcm===seq && isCurrent(this)){ const t = hms();
      this.st('rcm', 'sent', `stored, re-activation sent ${t}`, `The speaker reported the mode stored with the correction ${on? 'on' : 'bypassed'}. It accepted POST ${act}. There is no value to read back that shows whether the change is in effect.`);
      this.lastChange(`${label}: stored, re-activation sent ${t}`); }
    return true;
  }
  rename(n){ return this.apply({ key:'name', label:'name', method:'PUT', path:'product/info/friendlyname', body:{friendlyName:n}, expected:n, verifyMs:[1000,3000,6000], read: async () => { const me = await api(this.base,'GET','beolink/self', undefined, 6000); this.name = me.friendlyName || this.name; $('.name', this.el).textContent = this.name; return me.friendlyName; } }); }
  // secondaryOffLink: the caller has just seen the secondary answer on the home Wi-Fi (a pairing it never joined), so there is nothing to release.
  async unpair({ secondaryOffLink=false } = {}){
    // Order matters: release the secondary first (through the primary's proxy), then dissolve the association on the primary.
    // Dissolving on the primary alone leaves the secondary hunting for a primary on a link that no longer exists, so when the
    // release fails the user decides: nothing is dissolved without a yes.
    // Reset anywhere in the chain stops it right here: the dissolve is never sent after a cancelled release.
    this.unpairNote = null;   // why the last unpair stopped before anything was dissolved; the pair window shows it too
    const gen = RESET_GEN;
    const cancelled = why => { this.st('pair', 'fail', 'cancelled by Reset', why); this.lastChange(`unpair: cancelled by Reset — ${why}`, true); log(`${this.name}: unpair cancelled by Reset — ${why}`, 'w'); return false; };
    // The association names the secondary to release. Without it, as after a failed check, a LAN card reads it first, and sends
    // nothing more when that read fails or the answer has no type; otherwise the unpair goes on as with an association the card knew.
    if(!this.via && !this.assoc){ this.st('pair', 'pending', 'reading the association…');
      try { const x = await this.readAssoc(); if(!x?.type) throw new Error('GET speakerlink/association answered without a type'); this.assoc = x; }
      catch(e){ if(gen!==RESET_GEN || /cancelled by Reset/.test(e.message)) return cancelled('the association is untouched');
        this.unpairNote = 'association not readable — nothing changed'; this.st('pair', 'fail', this.unpairNote, e.message); this.lastChange(`unpair: ${this.unpairNote}`, true); log(`${this.name}: unpair stopped — the association could not be read (${e.message}), nothing changed`, 'w'); return false; } }
    if(this.isSecondary()){ this.unpairNote = 'unpair from the primary’s card'; this.st('pair', 'fail', this.unpairNote, 'The pair is dissolved on its primary, which releases this speaker first.'); return false; }
    const a = this.assoc; const serial = a?.secondary?.serialNumber;
    if(serial && !/^[A-Za-z0-9_-]{1,64}$/.test(String(serial))){ this.unpairNote = 'the association names an invalid serial'; this.st('pair', 'fail', this.unpairNote, 'Nothing was sent. A serial number is 1 to 64 letters, digits, hyphens or underscores.'); return false; }   // the serial goes into the request path
    if(serial){ this.st('pair','pending','releasing secondary…'); let released = false;
      try { await api(`${this.ip}/proxy/${serial}`, 'PUT', 'speakerlink/role', { role:'none', channel:'all' }, 12000); released = true; log(`${this.name}: secondary ${serial} released`, 'g'); }
      catch(e){ if(gen!==RESET_GEN || /cancelled by Reset/.test(e.message)) return cancelled('the secondary may have taken the release; the association is untouched — run Unpair again');
        log(`${this.name}: could not release secondary ${serial} through the proxy (${e.message})`, 'w');
        if(!secondaryOffLink && !confirm(`${this.name}: the secondary (serial ${serial}) could not be released:\n${e.message}\n\nUnpairing now can leave it searching for its primary and off the network until it is switched off and on.\n\nUnpair anyway?`)){
          this.unpairNote = 'secondary not released — association untouched'; this.st('pair', 'fail', this.unpairNote, e.message); this.lastChange(`unpair: ${this.unpairNote}`, true); log(`${this.name}: unpair stopped — the secondary was not released, the association is untouched`, 'w'); return false; }
        log(`${this.name}: dissolving the pair without the release`, 'w'); }
      if(released) await sleep(4000);
      if(gen!==RESET_GEN) return cancelled(released? 'the secondary is released but the association is still stereo — run Unpair again' : 'the association is untouched'); }
    const ok = await this.apply({ key:'pair', label:'unpair', method:'POST', path:'speakerlink/association', body:{type:'standalone'}, expected:'standalone', timeoutMs:25000, verifyMs:[1500,3000,6000,12000,20000],
      read: async () => { const x = this.assoc = await this.readAssoc(); await this.readD('speakerlink/status'); return x.type; } });
    if(ok) setTimeout(() => { refreshAll(); suggestPairing(); }, 3000);
    return ok;
  }
  initPad(pad){
    const cv = $('canvas', pad); this.padCv = cv;
    const pos = e => { const r = cv.getBoundingClientRect(); const x = ((e.clientX - r.left)/r.width)*2-1, y = -(((e.clientY - r.top)/r.height)*2-1); return [x, y]; };
    pad.onpointerdown = e => { if(e.button!==0 || e.ctrlKey) return; this.padDrag = true; pad.setPointerCapture(e.pointerId); const [x,y] = pos(e); this.drawPad(x,y); };
    pad.onpointermove = e => { if(!this.padDrag) return; const [x,y] = pos(e); this.drawPad(x,y); };
    pad.onpointerup = e => { if(!this.padDrag) return; this.padDrag = false; const [x,y] = pos(e); this.setTone(x, y, true); };
    pad.onpointercancel = () => { this.padDrag = false; this.paint(); };
    this.drawPad(0,0);
  }
  drawPad(x, y){ drawPadOn(this.padCv, x, y); $('[data-v="ttx"]', this.el).textContent = x.toFixed(2); $('[data-v="tty"]', this.el).textContent = y.toFixed(2); }
  fillModeForm(){
    const el = this.el, id = $('[data-m="id"]', el).value, m = this.modes.find(x => String(x.id)===id);
    $('[data-m="name"]', el).value = m? m.name : ''; $('[data-m="role"]', el).value = m?.role || 'standalone';
    $('[data-m="dir"]', el).value = m?.features?.directivity?.value || 'narrow';
    $('[data-m="x"]', el).value = (+(m?.features?.toneTouch?.x?.value ?? 0)).toFixed(2); $('[data-m="y"]', el).value = (+(m?.features?.toneTouch?.y?.value ?? 0)).toFixed(2);
    $('[data-m="preset"]', el).value = m?.triggers?.[0]?.powerLinkPreset ?? '';
    $('[data-m="rc"]', el).value = Array.isArray(m?.features?.roomCompensation?.value)? (m.features.roomCompensation.value.length? 'on' : 'off') : '';
  }
  async saveMode(){
    const el = this.el, id = $('[data-m="id"]', el).value, name = $('[data-m="name"]', el).value.trim(); if(!name) return alert('Enter a name for the mode.');
    const x = numIn($('[data-m="x"]', el)), y = numIn($('[data-m="y"]', el)); if(x===null || y===null) return alert('Enter both Beosonic values, x and y.');
    const body = { name, role: $('[data-m="role"]', el).value, features: { directivity:{value:$('[data-m="dir"]', el).value}, toneTouch:{ x:{value:x}, y:{value:y} } }, triggers: [] };
    const p = $('[data-m="preset"]', el).value; if(p!=='') body.triggers.push({ powerLinkPreset:+p });
    const m0 = this.modes.find(x => String(x.id)===id), rcv = $('[data-m="rc"]', el).value; if(rcv) body.features.roomCompensation = { value: rcv==='on'? ['@internal'] : [] }; else if(m0?.features?.roomCompensation) body.features.roomCompensation = m0.features.roomCompensation;
    if(!confirm(`${this.name}: ${id? `update mode ${id}` : 'create a mode'} “${name}”?\n\nRole ${body.role} · directivity ${body.features.directivity.value} · Beosonic ${body.features.toneTouch.x.value}, ${body.features.toneTouch.y.value} · Powerlink preset ${p!==''? p : 'none'}${rcv? ` · room compensation ${rcv==='on'? 'on' : 'bypassed'}` : ''}`)) return;
    // Every field the body writes is read back: a PUT keeps the stored role (see syncModes), and that must show as a mismatch.
    const rc = body.features.roomCompensation;   // compared only when the body carries it
    await this.apply({ key:'modesave', label: id? `mode ${id} update` : 'mode create', method: id? 'PUT':'POST', path: id? `sound/listening-modes/${encodeURIComponent(id)}` : 'sound/listening-modes', body, okText:'applied',
      expected:{ name, role: body.role, dir: body.features.directivity.value, x: body.features.toneTouch.x.value, y: body.features.toneTouch.y.value, preset: p!==''? +p : null, rc: rc? j(rc.value) : null }, tolerance:0.011,
      read: () => this.readModes().then(list => { const m = list.find(x => id? String(x.id)===id : x.name===name);
        return m? { name:m.name, role:m.role, dir:m.features?.directivity?.value, x:+m.features?.toneTouch?.x?.value, y:+m.features?.toneTouch?.y?.value, preset:(m.triggers||[]).map(t => t.powerLinkPreset).find(v => v!==undefined) ?? null, rc: rc? j(m.features?.roomCompensation?.value ?? null) : null } : 'not in list'; }) });
  }

  async load(){
    if(this.loading) return;   // one full load at a time: check() every 5 s and Reset must not stack 30-request loads
    this.loading = true; this.needsLoad = false; this.assocTries = 0; const gen = RESET_GEN;   // needsLoad: the speaker went away, or a load ended early, since the last full one
    try {
    // The secondary of the pair tested answers setup/presets with an error from its net radio service every time: a line in the log, not a warning.
    const G = p => api(this.base,'GET',p, undefined, 10000).catch(e => { log(`${this.base}: ${e.message}`, this.via && p==='setup/presets'? '' : 'w'); return undefined; });
    try { const me = await api(this.base,'GET','beolink/self', undefined, 6000); this.name = me.friendlyName || this.name; this.jid = me.jid; this.serial = me.jid?.split('@')[0].split('.')[2] || this.serial; if(!this.via && this.serial) serials.set(this.base, this.serial); }
    catch(e){ if(gen!==RESET_GEN || !isCurrent(this)) return; this.needsLoad = true; $('.dot', this.el).className = 'dot err'; log(`${this.base}: ${e.message}`, 'e'); return; }
    const keys = ['state','sound/features','sound/listening-modes','sound/listening-modes/active','beolink/peers','beolink/listeners','speakerlink/status','speakerlink/secondaries','speakerlink/association','beolink/settings','beolink/latency',
      'playback/sources','setup/presets','scenes','remote/keys','remote','product/info','network','softwareupdate','softwareupdate/settings','proximity/settings','powerlink/settings','powerlink/status','sound/volume/settings','playback/queue/settings','setup/bluetooth/devices','setup/remotes','alarms','timers','state/microphones','setup/mode'];
    const n = this.askState(), vals = await Promise.all(keys.map(G)); if(gen!==RESET_GEN || !isCurrent(this)) return;   // aborted by Reset: keep the old data, the next check() reloads. Forgotten meanwhile: write nothing back
    keys.forEach((k,i) => this.takeD(k, vals[i], n));
    this.takeState(this.d['state'], n); this.takeModes(this.d['sound/listening-modes'], n); this.takeActive(this.d['sound/listening-modes/active'], n); this.assoc = this.d['speakerlink/association'] || null; this.loaded = true;
    this.paint(); this.paintStatic(); if(!this.via) this.connectWs(); log(`${this.name} [${this.base}]: loaded`); this.discoverSecondaries(); suggestPairing();
    } finally { this.loading = false; }
  }
  async refetch(){
    if(this.online===false || !isCurrent(this)) return;
    if(this.refetching){ this.refetchAgain = true; return; }   // a burst of WebSocket events collapses into one refetch plus one follow-up
    this.refetching = true; try {
    const gen = RESET_GEN, G = p => api(this.base,'GET',p, undefined, 8000).catch(()=>undefined);
    const keys = ['state','sound/features','sound/listening-modes','sound/listening-modes/active','beolink/peers','beolink/listeners','speakerlink/status','speakerlink/secondaries','speakerlink/association','beolink/settings','beolink/latency','softwareupdate','proximity/settings','powerlink/settings','powerlink/status','sound/volume/settings','playback/queue/settings','state/microphones','setup/bluetooth/devices'];
    const n = this.askState(), vals = await Promise.all(keys.map(G)); if(gen!==RESET_GEN){ this.refetchAgain = false; return; } if(!isCurrent(this)) return;   // cancelled by Reset: nothing is written back, as in load(), and a follow-up asked for meanwhile is dropped; Reset marked the card not loaded, so it is loaded again once the speaker answers a check
    // The card's state, modes, active mode and association come only from what this refetch read: a failed read leaves each as it is,
    // as does one older than the reading the card holds (takeD).
    const got = {}; keys.forEach((k,i) => { if(vals[i]!==undefined && this.takeD(k, vals[i], n)) got[k] = vals[i]; });
    this.takeState(got.state, n); this.takeModes(got['sound/listening-modes'], n); if(got['sound/listening-modes/active']?.id!=null) this.takeActive(got['sound/listening-modes/active'], n); this.assoc = got['speakerlink/association'] || this.assoc; this.paint(); this.discoverSecondaries(); suggestPairing();
    } finally { this.refetching = false; if(this.refetchAgain){ this.refetchAgain = false; this.refetch(); } }
  }
  // a primary lists its secondaries with a proxy baseUrl → add cards for them
  discoverSecondaries(){
    // Secondaries are identified by SERIAL (from the association and from speakerlink/status), never by the transient baseUrl:
    // during a link re-negotiation the primary briefly reports baseUrl "" / ip 0.0.0.0 while the proxy path keeps working.
    const st = this.d['speakerlink/status']; const a = this.assoc;
    const serials = new Set();
    for(const sp of (st?.speakers || [])) if(sp.serialNumber) serials.add(String(sp.serialNumber));
    if(a && a.type==='stereo' && a.secondary?.serialNumber) serials.add(String(a.secondary.serialNumber));
    for(const serial of serials){ if(!/^[A-Za-z0-9_-]{1,64}$/.test(String(serial))) continue; const base = `${this.ip}/proxy/${serial}`; if(!speakers.has(base)){ log(`${this.name}: secondary ${serial} reachable via ${this.ip} — adding card`, 'g'); addSpeaker(base); } }
    // prune only when this primary is definitely standalone AND the proxy card has stopped answering — and only after that has been seen twice in a row
    if(this.via || !st) return;
    const standalone = st.type==='standalone' && !(st.speakers||[]).length && (!a || a.type==='standalone');
    for(const [base, sp] of speakers){ if(sp.via!==this.ip) continue;
      const gone = standalone && !serials.has(String(sp.serial)) && sp.online===false;
      sp._goneCount = gone? (sp._goneCount||0)+1 : 0;
      if(sp._goneCount >= 2){ log(`${this.name}: ${base} is no longer a secondary and stopped answering — removing card`, 'w'); removeSpeaker(base); } }
  }

  connectWs(){
    if(this.ws || speakers.get(this.base)!==this) return;   // a forgotten speaker never reconnects
    clearTimeout(this.wsTimer); this.wsTimer = null;
    const ws = new WebSocket(`${location.protocol==='https:'?'wss':'ws'}://${location.host}/ws/${this.ip}`); this.ws = ws;
    ws.onopen = () => log(`${this.name}: WebSocket connected`, 'g');
    ws.onclose = () => { this.ws = null; if(this.online!==false){ log(`${this.name}: WebSocket closed, reconnecting in 5 s`, 'w'); clearTimeout(this.wsTimer); this.wsTimer = setTimeout(() => { this.wsTimer = null; if(this.online!==false) this.connectWs(); }, 5000); } };
    ws.onmessage = ev => { let d; try{ d = JSON.parse(ev.data);}catch{ return; } if(!d || typeof d.eventType!=='string') return; if(!isCurrent(this)){ ws.close(); return; } this.onEvent(d.eventType, d.eventData); };
  }
  onEvent(type, data){
    const st = () => { this.stateN = this.askState(); return this.state || (this.state = {}); }; const short = type.replace('WebSocketEvent','');   // st(): the state, numbered as the newest (takeState)
    switch(type){
      case 'WebSocketEventVolume': st().volume = data; break;
      case 'WebSocketEventSoundSettings': st().soundSettings = data; break;
      case 'WebSocketEventPowerState': st().powerState = data; break;
      case 'WebSocketEventPlaybackState': (st().playback ||= {}).state = data; break;
      case 'WebSocketEventPlaybackMetadata': (st().playback ||= {}).metadata = data; break;
      case 'WebSocketEventPlaybackProgress': ((this.state ||= {}).playback ||= {}).progress = data; return;   // not shown: a number would only keep readings asked for before it from being stored
      case 'WebSocketEventSourceChange': st().source = data; break;
      case 'WebSocketEventActiveListeningMode': this.takeActive(data, this.askState()); break;
      case 'WebSocketEventRole': break;   // the role itself is read from speakerlink/status
      case 'WebSocketEventRoomCompensationState': case 'WebSocketEventRoomCompensationCurrentMeasurementEvent': log(`${this.name}: ${short} ${j(data).slice(0,160)}`,'w'); setTimeout(()=>this.refetch(), 1500); return;
      case 'WebSocketEventBeolinkExperiencesResult': case 'WebSocketEventBeolinkJoinResult': case 'WebSocketEventSpeakerGroupChanged': case 'WebSocketEventSpeakerLinkStatusChanged': case 'WebSocketEventActiveSpeakerGroup': log(`${this.name}: ${short} ${j(data).slice(0,120)}`,'w'); setTimeout(()=>refreshAll(), 1500); return;
      case 'WebSocketEventButton': case 'WebSocketEventBeoRemoteButton': log(`${this.name}: ${short} ${j(data)}`, 'ws'); return;
      case 'WebSocketEventNotification': { const raw = j(data); if(/bluetooth/i.test(raw)){ const pairing = /pairing/i.test(raw); this.btEvent = { t: hms(), ts: Date.now(), pairing, raw: raw.slice(0,160) }; log(`${this.name}: Bluetooth ${pairing? 'pairing state changed' : 'device list changed'}: ${raw.slice(0,140)}`, 'w'); setTimeout(()=>this.refetch(), 800); this.paint(); }
        else log(`${this.name}: notification ${raw.slice(0,160)}`,'ws'); if(/beolink|secondaries|speakerGroup|configuration/i.test(raw)) setTimeout(()=>this.refetch(), 1500); return; }
      case 'WebSocketEventSoftwareUpdateState': (this.d.softwareupdate ||= {}).state = data; (this.dN ||= {}).softwareupdate = this.askState(); break;   // numbered as the newest reading (takeD)
      case 'ProxyError': log(`${this.name}: proxy: ${data.error}`, 'e'); return;
      default: log(`${this.name}: ${short} ${j(data).slice(0,120)}`, 'ws'); return;
    }
    log(`${this.name}: ${short} ${j(data).slice(0,100)}`, 'ws'); this.paint(); this.paintHealth();
  }

  paint(){
    const el = this.el, st = this.state || {}, adj = st.soundSettings?.adjustments || {}, rc = st.soundSettings?.roomCompensation, tt = st.soundSettings?.toneTouch, d = this.d;
    $('.name', el).textContent = this.name;
    const pw = st.powerState?.value || '?'; if(this.online) this.paintDot();   // only while the speaker answers: a card being checked keeps its grey dot, one that does not answer its red one
    const a = this.assoc; const pairTxt = a && a.type!=='standalone' ? `${a.type}${a.primary? ' ('+(this.serialMatches(a)? 'secondary '+(a.secondary?.channel||''): 'primary '+(a.primary?.channel||''))+')' : ''}` : '';
    const subParts = [st.source?.name || '–', st.playback?.state?.value || '–']; if(pairTxt) subParts.push(pairTxt);   // one nowrap item each: a wrap happens between items, never inside one
    const subHtml = subParts.map(p => `<span class="si">${esc(p)}</span>`).join(''); const srcEl = $('.src', el); if(srcEl.innerHTML!==subHtml) srcEl.innerHTML = subHtml;
    // put(): write a value into a field unless the user is in it or has edited it and not applied it yet
    const put = (sel, v, prop='value') => { const i = $(sel, el); if(i && document.activeElement!==i && !i.dataset.dirty) i[prop] = v; };
    // a slider is left alone while it is held, and while its own write is still on its way (the old value would pull the knob back).
    // The focus does not count: an arrow key starts from the value the slider shows, so it must be the speaker's
    const setR = (k, v) => { const r = $(`[data-k="${k}"]`, el); if(r.dataset.drag || $(`[data-st="${k}"]`, el)?.classList.contains('pending')) return; if(v!==undefined) r.value = v; $(`[data-v="${k}"]`, el).textContent = fmt(k, v); };
    setR('volume', st.volume?.level?.level); setR('bass', adj.bass); setR('treble', adj.treble);
    $('[data-v="wsum"]', el).textContent = `vol ${st.volume?.level?.level ?? '–'}${st.volume?.muted?.muted? ' MUTED':''} · ${this.modes.find(m => m.id===this.active)?.name || '–'}`;
    setPressed($('[data-a="mute"]', el), !!st.volume?.muted?.muted);
    $$('[data-dir]', el).forEach(b => setPressed(b, b.dataset.dir===adj.directivity));
    $$('[data-loud]', el).forEach(b => setPressed(b, (b.dataset.loud==='true')===!!adj.loudness));
    $$('[data-fade]', el).forEach(b => setPressed(b, (b.dataset.fade==='true')===!!adj.fadein));
    for(const k of ['ambience','balance','fader','advancedBeamforming']) if(adj[k]!==undefined) put(`[data-adj="${k}"]`, adj[k]);
    for(const k of ['balance','fader']){ const i = $(`[data-adj="${k}"]`, el); if(!i) continue; if(adj[k]===undefined) i.dataset.tip = 'Not reported by this speaker.'; else delete i.dataset.tip; }   // the tip only while the speaker does not report the value
    if(adj.compression!==undefined) put('[data-adj="compression"]', String(adj.compression));
    if(tt){ if(!this.padDrag) this.drawPad(+tt.x||0, +tt.y||0); if(document.activeElement!==$('[data-tt="x"]', el) && document.activeElement!==$('[data-tt="y"]', el)) { put('[data-tt="x"]', (+tt.x||0).toFixed(2)); put('[data-tt="y"]', (+tt.y||0).toFixed(2)); } }   // the speaker reports floats like 0.4000000059604645
    // chips (.modes, .peers, .sources) are rebuilt only when their content key changes: a hovered chip (tooltip, half-click) survives the 5 s paint and WebSocket events; the active mark is toggled in place
    { const note = $('[data-v="modenote"]', el), r = roleOf(this); if(note){
      if(r==='secondary'){ note.hidden = false; note.innerHTML = 'Secondary of the stereo pair: it follows the primary’s mode through Powerlink presets — the primary’s mode with preset <i>n</i> activates the mode here whose trigger is PL <i>n</i>. Keep this list identical to the primary’s with <b>Sync to secondary</b> in the Stereo pair window; a mode that exists only on the primary leaves this speaker on its previous mode.'; }
      else if(r==='primary'){ note.hidden = false; note.textContent = 'Primary of the stereo pair: these are the pair’s modes. The secondary follows through Powerlink presets (see the Stereo pair window).'; }
      else note.hidden = true; } }
    const mBox = $('.modes', el), mck = this.modes.map(m => `${m.id}|${m.name}|${m.role}|${m.features?.directivity?.value}|${m.features?.toneTouch?.x?.value}|${m.features?.toneTouch?.y?.value}|${m.origin}`).join(';');
    if(mck!==this.modeChipsKey){ this.modeChipsKey = mck; const was = $$('button', mBox), at = was.indexOf(document.activeElement); mBox.innerHTML = '';
      for(const m of this.modes){ const b = document.createElement('button'); b.className = 'sm ghost'; b.dataset.mid = m.id; b.textContent = `${m.name} (${m.id})`;
        b.title = `role ${m.role ?? '?'} · directivity ${m.features?.directivity?.value ?? '?'} · Beosonic (${m.features?.toneTouch?.x?.value ?? '?'}, ${m.features?.toneTouch?.y?.value ?? '?'}) · ${m.origin ?? '?'}`;
        b.onclick = () => this.apply({ key:'mode', label:`mode ${m.name}`, method:'POST', path:`sound/listening-modes/${encodeURIComponent(m.id)}/activate`, expected:m.id, read: () => this.readActive() }); mBox.appendChild(b); }
      // A chip that had the focus, as after a key press on it, gives it to the new chip of its mode. When that mode is gone, the chip now
      // in its place takes it, or the last chip, or with none left the Modes tab, which holds them.
      if(at >= 0){ const now = $$('button', mBox); focusFirst([now.find(b => b.dataset.mid===was[at].dataset.mid), now[at], now.at(-1), $('[data-tab="modes"]', el)]); } }
    $$('[data-mid]', mBox).forEach(b => setPressed(b, b.dataset.mid===String(this.active)));
    const msel = $('[data-m="id"]', el), mk = this.modes.map(m => `${m.id}|${m.name}|${m.role}`).join(';');
    if(mk!==this.modesKey){ this.modesKey = mk; const cur = msel.value; msel.innerHTML = '<option value="">— new —</option>' + this.modes.map(m => `<option value="${esc(m.id)}">${esc(m.name)} (${esc(m.id)}, ${esc(m.role)})</option>`).join(''); msel.value = cur; }   // an open dropdown is not closed by every paint
    if(rc){ const run = rc.lastRun || {}, res = rc.lastResult || {}; const tsf = t => t && !String(t).startsWith('1970') ? String(t).replace('T',' ').slice(0,19) + ' UTC' : 'never';
      const noResult = run.state==='done' && !(rc.version?.coefficients > 0);
      $('[data-v="rc"]', el).textContent = `${rc.enabled?.value? 'enabled — a valid correction is stored' : 'disabled — no valid measurement yet'} · type ${rc.type?.value ?? '?'}${rc.debug?.value? ' · debug' : ''}`;
      $('[data-v="rcrun"]', el).textContent = `${run.state||'?'}${rcErrText(run.error)? ' · '+rcErrText(run.error) : ''}${noResult? ' · no usable result (0 coefficients) — run again with the microphone switch on' : ''} · ${tsf(run.timeStamp)}`;
      const curves = ['measuredResponse','referenceResponse','compensation'].filter(k => Array.isArray(res[k]) && res[k].length);
      $('[data-v="rcres"]', el).textContent = `${tsf(res.timeStamp)}${curves.length? ' · curves: '+curves.map(k => `${({ measuredResponse:'measured', referenceResponse:'reference', compensation:'correction' })[k]} (${res[k].length} points)`).join(', ') : ' · no curve data reported by the speaker'}`;
      $('[data-v="rcv"]', el).textContent = `${rc.version?.algorithm ?? '?'} / ${rc.version?.coefficients ?? '?'}`; $('[data-v="rcp"]', el).textContent = res.placement ?? '–';
      const ch = $('[data-v="rcchart"]', el), ck = curves.map(k => `${k}:${res[k].length}:${res.timeStamp}`).join('|') + '|' + darkScheme(); if(ck!==this.rcChartKey){ this.rcChartKey = ck; ch.hidden = !curves.length; ch.innerHTML = curves.length? rcChart(res) : ''; } }
    { const m = this.modes.find(x => x.id===this.active), feat = d['sound/features'], grp = feat? (feat[m?.role] || Object.values(feat)[0]) : null, eff = grp?.roomCompensation?.value;
      const explicit = m?.features?.roomCompensation?.value, on = Array.isArray(explicit)? explicit.length > 0 : (Array.isArray(eff)? eff.length > 0 : null);   // no explicit choice in the mode: the product default (the data set sound/features lists) applies
      $('[data-v="rcmode"]', el).textContent = m? `${on===null? '?' : on? 'correction on' : 'bypassed'} in “${m.name}”${Array.isArray(explicit)? ' (stored in the mode)' : ' (not set in the mode — speaker default)'}` : '–';
      $$('[data-rcm]', el).forEach(b => { setPressed(b, on!==null && (b.dataset.rcm==='on')===on); setDisabled(b, !m); }); }
    { const nowEl = $('[data-v="nowplay"]', el); if(nowEl) nowEl.textContent = 'now: ' + nowText(st); const cur = Object.entries(d['setup/presets']||{}).find(([k,p]) => presetPlaying(st, p))?.[0] ?? null;
      $$('[data-pn]', el).forEach(b => { const on = cur!==null && b.dataset.pn===cur; b.classList.toggle('on', on); b.setAttribute('aria-current', String(on)); }); }   // lit while its content plays: current, not pressed (a press starts it again)
    { const micD = d['state/microphones'] || st.microphones; const swOff = micD?.microphoneSwitchState?.value==='off', muted = micD?.microphoneState?.value==='off';   // a speaker that does not report its microphones is not 'muted'
      const rb = $('[data-a="rc-run"]', el); if(rb){ setDisabled(rb, !!(swOff || muted)); rb.dataset.tip = swOff? 'Cannot run: the microphone slide switch on the speaker’s connection panel is OFF. Flip it on, wait a few seconds, then run.' : muted? 'Cannot run: the microphone is muted from the touch panel. Unmute it, then run.' : TIP.rc + ' The microphone must be on. Takes about a minute.'; }
      const note = $('[data-v="rcnote"]', el); if(note){ note.textContent = swOff? '⚠ microphone switch OFF on the speaker — calibration is blocked until you flip it' : muted? '⚠ microphone muted on the touch panel' : ''; note.style.display = (swOff||muted)? '' : 'none'; } }
    $('[data-v="power"]', el).textContent = `${pw} · ${st.systemState || '?'}`;
    const md = st.playback?.metadata, title = told(md?.title), artist = told(md?.artistName); $('[data-v="track"]', el).textContent = title? `${artist} — ${title}`.replace(/^ — /,'') : '–';
    const mic = d['state/microphones'] || st.microphones; $('[data-v="mic"]', el).textContent = mic? `${mic.microphoneState?.value ?? '?'} (switch ${mic.microphoneSwitchState?.value ?? '?'})` : '–';
    // Bluetooth
    const btd = d['setup/bluetooth/devices']?.items || [], btConn = btd.find(x => x.connected), btSrc = st.source?.id==='bluetooth', btPlaying = btSrc && st.playback?.state?.value==='started';
    const btStat = btPlaying? `streaming from ${btConn?.name || 'a connected device'}${told(st.playback?.metadata?.title)? ' — '+told(st.playback.metadata.title) : ''}` : btConn? `connected: ${btConn.name} (${btConn.address})` : btSrc? 'Bluetooth source selected, nothing connected' : 'idle — no device connected';
    const ev = this.btEvent; const pairingTxt = ev? (ev.pairing? `reported at ${ev.t}` : `device list changed at ${ev.t}`) : 'not reported since the page opened';
    $('[data-v="btstat"]', el).textContent = btStat; $('[data-v="btpair"]', el).textContent = pairingTxt; $('[data-v="btcount"]', el).textContent = btd.length? `${btd.length}` : 'none';
    const chip = $('[data-v="btchip"]', el); const pairingNow = !!(ev && ev.pairing && (Date.now() - (ev.ts||0)) < 120000);
    chip.className = 'btchip' + (btConn || pairingNow? ' on' : '') + (pairingNow? ' pairing' : ''); chip.innerHTML = pairingNow? 'BT<span class="bt-n"> · pairing</span>' : btConn? `BT<span class="bt-n"> · ${esc(btConn.name)}</span>` : ''; chip.dataset.tip = pairingNow? 'Bluetooth pairing mode reported by the speaker.' : btConn? `Bluetooth: connected to ${btConn.name} (${btConn.address}).` : 'Bluetooth';
    const btKey = btd.map(x => x.address+':'+x.connected+':'+x.name).join('|'); const btBox = $('.btlist', el);
    if(btKey !== this.btKey){ this.btKey = btKey; const was = $$('button.danger', btBox), at = was.indexOf(document.activeElement); btBox.innerHTML = '';   // with no device the list stays empty: the row above already says "none"
      for(const x of btd){ const wrap = document.createElement('span'); wrap.className = 'grp'; const b = document.createElement('button'); b.className = 'sm ghost' + (x.connected? ' on':''); b.textContent = (x.connected? '● ':'') + x.name; b.dataset.tip = `${x.address} · ${x.connected? 'connected' : 'paired, not connected'}`;
        b.tabIndex = -1; b.setAttribute('aria-disabled', 'true');   // it shows the device and does nothing: no Tab stop, read as unavailable. A button still, as the UI check finds the names it hides in pictures in .btlist button.ghost
        const f = document.createElement('button'); f.className = 'sm danger xs'; f.textContent = 'Forget'; f._addr = x.address; f.dataset.tip = 'Remove this device from the speaker’s Bluetooth pairing list; it will have to pair again.';
        f.onclick = () => { if(confirm(`${this.name}: forget Bluetooth device “${x.name}” (${x.address})?`)) this.apply({ key:'bt', label:`forget Bluetooth device ${x.name}`, method:'DELETE', path:`setup/bluetooth/devices/${encodeURIComponent(x.address)}`, okText:'removed', expected:'removed', verifyMs:[800,2000,4000], read: () => this.readD('setup/bluetooth/devices', v => (v.items||[]).some(y => y.address===x.address)? 'still paired' : 'removed') }); };
        wrap.append(b, f); btBox.appendChild(wrap); }
      // A Forget that had the focus, as after a key press on it, gives it to the new Forget of its device. When that device is gone,
      // the Player tab, which holds this list, takes it, not another device's Forget: a key still held from the confirmation must not
      // press it.
      if(at >= 0) focusFirst([$$('button.danger', btBox).find(f => f._addr===was[at]._addr), $('[data-tab="play"]', el)]); }
    // A secondary reports the type "standalone" and no speakers, since it leads none, and an association that is its type alone:
    // the pair's name and sides are kept by its primary. Its card says whose it is instead.
    const sl = d['speakerlink/status']; if(sl){ const count = sl.speakers?.length || 0; $('[data-v="sl"]', el).textContent = this.isSecondary()? `led by ${speakers.get(this.via)?.name || 'its primary'}` : `${sl.type} · ${count} ${count===1? 'secondary' : 'secondaries'}`; const r = sl.roleInfo||{}; $('[data-v="slrole"]', el).textContent = `${r.role ?? '?'}${r.desired && r.desired!==r.role? ' (desired '+r.desired+')':''} · channel ${r.channel ?? '?'}${r.primary?' · primary '+r.primary:''}${r.clockSync?' · clock '+r.clockSync:''}`; }
    $('[data-v="assoc"]', el).textContent = a? (a.type==='standalone' || !(a.primary || a.secondary)? a.type || '–' : `${a.type} “${a.name||''}” · primary ${a.primary?.channel||'?'} (${a.primary?.name||''}) · secondary ${a.secondary?.channel||'?'} serial ${a.secondary?.serialNumber||'?'}`) : '–';
    $('[data-v="slsec"]', el).textContent = (d['speakerlink/secondaries']||[]).map(x => `${x.serialNumber ?? '?'} @ ${x.ipAddress ?? '?'}`).join(', ') || 'none';
    { const ub = $('[data-a="unpair"]', el), sec = this.isSecondary(); setDisabled(ub, sec || !(a && a.type!=='standalone')); ub.removeAttribute('title');
      ub.dataset.tip = sec? 'A secondary is unpaired from its primary: use Unpair on the primary’s card or in the Stereo pair window. The primary releases this speaker first.' : 'Releases the secondary, then ends the stereo pair on this speaker. The secondary returns to your Wi-Fi.'; }
    const pBox = $('.peers', el), lset = new Set((d['beolink/listeners']||[]).map(l => l.jid)), peers = d['beolink/peers']||[], pck = peers.map(pr => `${pr.jid}|${pr.friendlyName}|${pr.ipAddress}`).join(';');
    if(pck!==this.peersKey){ this.peersKey = pck; const was = $$('button', pBox), at = was.indexOf(document.activeElement); pBox.innerHTML = '';
      for(const pr of peers){ const b = document.createElement('button'); b.className = 'sm ghost'; b._peer = pr;
        b.onclick = () => { const joined = b.getAttribute('aria-pressed')==='true';   // what the chip shows now
          this.apply({ key:'peers', label:`${joined? 'disconnect' : 'add listener'} ${pr.friendlyName||pr.ipAddress}`, method:'POST', path:`beolink/${joined?'unexpand':'expand'}/${encodeURIComponent(pr.jid)}`, okText: joined? 'disconnected' : 'added', expected:!joined, verifyMs:[1500,3000,6000,10000], read: () => this.readD('beolink/listeners', l => (l||[]).some(x => x.jid===pr.jid)) }).then(refreshAll); }; pBox.appendChild(b); }
      if(!pBox.childElementCount) pBox.textContent = 'no peers visible';
      // A chip that had the focus gives it to the new chip of its peer. When that peer is gone, the chip now in its place takes it, or the
      // last chip, or with none left the Beolink tab, which holds them.
      if(at >= 0){ const now = $$('button', pBox); focusFirst([now.find(b => b._peer.jid===was[at]._peer.jid), now[at], now.at(-1), $('[data-tab="beolink"]', el)]); } }
    // The joined mark, the text and the tip change in place, so a chip pressed with a key keeps the focus. The tip is the chip's title,
    // which VoiceOver reads, until the pointer first hovers the chip. The tooltip layer then moves it to data-tip, where it is written
    // from then on, so that an open tip follows it.
    for(const b of $$('button', pBox)){ const pr = b._peer, joined = lset.has(pr.jid), t = (joined?'● ':'+ ') + (pr.friendlyName || pr.ipAddress); setPressed(b, joined); if(b.textContent!==t) b.textContent = t;
      const tip = joined? `playing together — click to disconnect (${pr.ipAddress})` : `add as listener: it will play what this speaker plays (${pr.ipAddress})`;
      if('tip' in b.dataset) b.dataset.tip = tip; else b.title = tip; }
    const bs = d['beolink/settings']; if(bs){ put('[data-bl="audioTransport"]', bs.audioTransport||'auto'); put('[data-bl="ptpMode"]', bs.ptpMode||''); put('[data-bl="allowJoiningPausedExperience"]', !!bs.allowJoiningPausedExperience, 'checked'); put('[data-bl="enableRetransmissions"]', !!bs.enableRetransmissions, 'checked'); }
    const bl = d['beolink/latency']; if(bl){ put('[data-bl="wiredMs"]', bl.wiredMs); put('[data-bl="wirelessMs"]', bl.wirelessMs); }
    const qs = d['playback/queue/settings']; if(qs){ put('[data-q="shuffle"]', !!qs.shuffle, 'checked'); put('[data-q="gapless"]', !!qs.gapless, 'checked'); put('[data-q="consume"]', !!qs.consume, 'checked'); put('[data-q="repeat"]', qs.repeat||'none'); }
    const sBox = $('.sources', el), srcs = d['playback/sources']?.items||[], sck = srcs.map(s => `${s.id}|${s.name}|${s.isEnabled}|${s.isPlayable}|${s.isMultiroomAvailable}`).join(';');
    if(sck!==this.sourcesKey){ const had = focusedAt(sBox, ['data-sid']); this.sourcesKey = sck; sBox.innerHTML = ''; for(const s of srcs){ const b = document.createElement('button'); b.className = 'sm ghost'; b.dataset.sid = s.id; b.textContent = s.name; b.disabled = !s.isEnabled; b.title = `${s.id} · ${s.isPlayable? 'playable' : 'not playable'} · multiroom ${s.isMultiroomAvailable? 'available' : 'not available'}`; b.onclick = () => this.apply({ key:'source', label:`source ${s.name}`, method:'POST', path:`playback/sources/active/${encodeURIComponent(s.id)}`, expected:s.id, verifyMs:[1000,2500,5000,9000], read: () => this.readState(x => x.source?.id) }); sBox.appendChild(b); } this.focusChip(sBox, had, 'play'); }
    $$('[data-sid]', sBox).forEach(b => setPressed(b, b.dataset.sid===String(st.source?.id)));
    const swuEl = $('[data-v="swu"]', el); if(swuEl) swuEl.textContent = this.swuLine();   // lives in the Speaker table (built by paintStatic)
    if(d['softwareupdate/settings']) put('[data-sys="autoupdate"]', !!d['softwareupdate/settings'].automaticUpdate, 'checked');
    if(d['proximity/settings']) put('[data-sys="proximity"]', !d['proximity/settings'].disabled, 'checked');
    const pl = d['powerlink/settings']; if(pl){ put('[data-pl="enabled"]', !pl.disabled, 'checked'); put('[data-pl="channel-select"]', pl['channel-select']||'left'); put('[data-pl="audio-latency-ms"]', pl['audio-latency-ms']??0); }
    const pls = d['powerlink/status']; if(pls) $('[data-v="plstat"]', el).textContent = `status: ${pls.state ?? '?'} · ${pls['audio-latency-ms'] ?? '?'} ms`;
    const vs = d['sound/volume/settings']; if(vs){ put('[data-vs="default"]', vs.default?.level ?? ''); put('[data-vs="maximum"]', vs.maximum?.level ?? ''); }
    put('[data-sys="name"]', this.name);
    const al = d.alarms?.items?.length||0, tm = d.timers?.items?.length||0; $('[data-v="alarms"]', el).textContent = `${al} / ${tm}`;
    orderCards(); scheduleAlign();
  }
  serialMatches(a){ return a?.secondary?.serialNumber && this.serial && String(a.secondary.serialNumber)===String(this.serial); }
  swuLine(){ const s = this.d.softwareupdate; return s? `${s.softwareVersion||'?'} · ${s.state?.value||'?'}${s.lastCheck? ` · checked ${String(s.lastCheck).replace('T',' ').slice(0,16)}\u00a0UTC` : ''}` : '–'; }   // non-breaking: "UTC" never wraps alone
  // A list drawn anew takes the chip that has the focus with it, and the focus would fall to the page. had is focusedAt's name for that
  // chip: the chip of the same item takes the focus back, or, when it is gone or disabled now, the tab that holds the list.
  focusChip(box, had, tab){ if(had) focusFirst([$$(`[${had[0]}]`, box).find(b => b.getAttribute(had[0])===had[1]), $(`[data-tab="${tab}"]`, this.el)]); }
  paintStatic(){
    const el = this.el, d = this.d;
    fillMediaSelects(el);
    const presets = d['setup/presets']||{}, pTitle = p => p?.title || p?.content?.label || p?.name || '?';
    const pBox = $('.presets', el), hadP = focusedAt(pBox, ['data-pn']); pBox.innerHTML = '';
    for(const [k,p] of Object.entries(presets)){ const b = document.createElement('button'); b.className = 'sm ghost'; b.dataset.pn = k; const title = pTitle(p), empty = !p.content?.contentUri; b.textContent = `${k} · ${title}`; b.disabled = empty;
      b.dataset.tip = empty? `Preset ${k} is empty — assign it in the Bang & Olufsen app.` : `${p.content.contentUri} · ${p.content.source?.value||''} — the chip lights up while this is what plays.`;
      b.onclick = () => this.apply({ key:'preset', label:`preset ${k} (${title})`, method:'POST', path:`playback/preset/${encodeURIComponent(k)}/trigger`, expected:`playing ${title}`, verifyMs:[2000,5000,9000,15000], read: () => this.readState(st => presetPlaying(st, p)? `playing ${title}` : nowText(st)) }); pBox.appendChild(b); }
    if(!pBox.childElementCount) pBox.textContent = d['setup/presets']===undefined? 'not reported by the speaker' : 'none';   // a request that failed is not an empty list
    this.focusChip(pBox, hadP, 'play');
    const scBox = $('.scenes', el), hadS = focusedAt(scBox, ['data-scn']); scBox.innerHTML = '';
    const srcNames = Object.fromEntries((d['playback/sources']?.items||[]).map(s => [s.id, s.name]));
    const srcName = v => SRC_NAMES[v] || srcNames[v] || String(v||'').replace(/([a-z])([A-Z])/g, '$1 $2').toLowerCase();   // netRadio → net radio
    const presetOf = a => { const n = String(a.presetKey||'').replace(/^Preset/, ''); return [n, presets[n] || null]; };
    const action = a => { if(a.type==='sourcePreset'){ const [n, p] = presetOf(a); return `preset ${n}${p? ' · '+pTitle(p) : ' (empty)'}${a.source?.value? ' · '+srcName(a.source.value) : ''}`; } return [a.type, a.presetKey, a.source?.value, a.contentId].filter(Boolean).join(' '); };
    const sceneEntries = Object.entries(d.scenes||{}).map(([id,s]) => [id, s, s.label || (s.actionList||[]).map(action).join(', ') || id.slice(0,8)]).sort((a,b) => a[2].localeCompare(b[2], undefined, {numeric:true}));
    for(const [id,s,cap] of sceneEntries){ const b = document.createElement('button'); b.className = 'sm ghost' + (s.classification==='system'? ' sys' : ''); b.dataset.scn = id; const acts = (s.actionList||[]).map(action).join(', '); b.textContent = cap;
      const pa = (s.actionList||[]).find(a => a.type==='sourcePreset'), [pn, pp] = pa? presetOf(pa) : [null, null]; if(pn) b.dataset.pn = pn; const emptyP = !!pa && !pp?.content?.contentUri; b.disabled = emptyP;
      b.dataset.tip = `${s.classification==='system'? 'built-in scene' : 'scene'} ${id}${s.label && acts? '\n'+acts : ''}${emptyP? `\npreset ${pn} is empty — nothing to play` : pp? '\nsame as the preset chip above; lights up while it plays' : ''}`;
      b.onclick = () => this.apply({ key:'scene', label:`scene ${cap}`, method:'POST', path:`scene/${encodeURIComponent(id)}/trigger`, expected: pp? `playing ${pTitle(pp)}` : undefined, verifyMs:[2000,5000,9000,15000], read: pp? () => this.readState(st => presetPlaying(st, pp)? `playing ${pTitle(pp)}` : nowText(st)) : undefined }); scBox.appendChild(b); }
    if(!scBox.childElementCount) scBox.textContent = 'none';
    this.focusChip(scBox, hadS, 'play');
    const rk = $('[data-rk]', el); rk.innerHTML = (d['remote/keys']?.items||[]).filter(k => !k.startsWith('T/')).map(k => `<option>${esc(k)}</option>`).join('');
    const rm = $('.rmenu', el), hadR = focusedAt(rm, ['data-rid']); rm.innerHTML = '';
    const leaf = (id, it, text) => { const b = document.createElement('button'); b.className = 'sm ghost'; b.dataset.rid = id; b.textContent = text; const act = (it.actionList||[])[0], src = it.content?.source?.value || act?.source?.value;
      b.disabled = !!it.disabled || it.available===false; b.dataset.tip = it.available===false? `${it.label}: not available on this speaker (no account, or the source is not enabled)` : `${act?.type||'action'} ${it.content?.contentUri||src||''}`;
      b.onclick = () => this.apply({ key:'rmenu', label:`menu ${it.label||''}`, method:'POST', path:`remote/${encodeURIComponent(id)}/trigger`, expected: src||undefined, verifyMs:[1500,4000,8000,14000], read: src? () => this.readState(x => x.source?.id) : undefined }); return b; };
    for(const grp of remoteMenu(d.remote)){
      const g = document.createElement('div'); g.className = 'rmgrp'; const l = document.createElement('span'); l.className = 'rml'; l.textContent = grp.label; g.appendChild(l);
      if(grp.folder) l.dataset.tip = 'menu folder — not triggerable by itself; use the items';
      for(const f of grp.leaves) g.appendChild(leaf(f.id, f.item, f.text));
      rm.appendChild(g); }
    if(!rm.childElementCount) rm.textContent = 'no triggerable items';
    this.focusChip(rm, hadR, 'remote');
    $('[data-v="remotes"]', el).textContent = (d['setup/remotes']?.items||[]).map(r => `${r.name} (${r.batteryLevel??'?'}%)`).join(', ') || 'none';
    $('[data-v="btdev"]', el).textContent = (d['setup/bluetooth/devices']?.items||[]).map(b => `${b.name}${b.connected?' ●':''}`).join(', ') || 'none';
    const pi = d['product/info'] || {}, pr = pi.production || {};
    const bl = String(pi.bootloader?.version || ''), blHead = bl.slice(0, 200), blm = /^(\S+\s+\d+(?:\.\d+)*)/.exec(blHead), blShort = blm? blm[1] : blHead.replace(/\s*\(.*$/, '').slice(0, 40);   // "U-Boot 2020.04" on the row, the full build string in the tooltip; the patterns read the first 200 characters only, as the second takes quadratic time on a long run of spaces
    const rows = [['Model', `${pr.productDefaultName||''} · type ${pr.typeNumber||''} · item ${pr.itemNumber||''}`], ['Serial', pr.serialNumber], ['Software', this.swuLine(), 'swu'], ['Produced', `${String(pr.productionTimestamp||'').slice(0,10)} · ${pr.productionSite||''} · HW rev ${pr.hardwareRevision||''}`],
      ['MAC', (pr.macAddresses?.macAddresses||[]).map(m => `${m.name} ${m.mac}`).join(' · ')], ['PCBs', (pi.pcbRevisions?.items||[]).map(p => `${p.pcb} ${p.revision}`).join(', ')],
      ['Versions', `FEP ${pi.fep?.version||'?'} · touch ${pi.touch?.version||'?'}`], ['Bootloader', bl? blShort : undefined, undefined, blShort!==bl? bl : ''], ['Wi-Fi country', pr.wifiCountryCode], ['JID', this.jid], ['Apple Home', j(pi.apple?.homeApp)], ['Setup mode', d['setup/mode']?.mode]];
    $('[data-t="product"]', el).innerHTML = rows.map(([k,v,dv,tip]) => `<tr><td>${k}</td><td${dv? ` data-v="${dv}"` : ''}${tip? ` data-tip="${esc(tip)}"` : ''}>${esc(v??'–')}</td></tr>`).join('');   // the Software cell is refreshed in place by paint()
    const n = d.network || {}, w = n.wireless || {}, ni = w.networkInfo || {}, ip = w.ipInfo || {};
    const nrows = [['Interface', n.activeInterface], ['SSID', `${ni.ssid||'–'} · BSSID ${ni.bssid||''}`], ['Channel', `${ni.channel||'?'} · ${ni.frequency||'?'} MHz · ${ni.bandwidth||'?'} MHz wide`], ['Signal', `${ni.rssi?.level??'?'} dBm (rated ${ni.quality||'?'}) · avg ${ni.rssiAverage?.level??'?'}`],
      ['Bitrate', `rx ${phyRate(ni.rxInfo?.bitrate)} / tx ${phyRate(ni.txInfo?.bitrate)} · tx failed ${ni.txInfo?.failed??'?'}`], ['IP', `${ip.ipAddress||''} / ${ip.subnetMask||''} · gw ${ip.defaultGateway||''}${ip.isDhcp===undefined? '' : ` · DHCP ${ip.isDhcp? 'on' : 'off'}`}`], ['DNS', `${ip.preferredDns||''} ${ip.alternativeDns||''}`], ['Wired', n.wired?.status?.value||'?'], ['Wi-Fi power save', w.autoPowerSave===undefined? undefined : w.autoPowerSave? 'on' : 'off']];
    $('[data-t="network"]', el).innerHTML = nrows.map(([k,v]) => `<tr><td>${k}</td><td>${esc(v??'–')}</td></tr>`).join('');
  }
  dropWs(){ clearTimeout(this.wsTimer); this.wsTimer = null; if(this.ws){ this.ws.onclose = null; this.ws.close(); this.ws = null; } }   // also cancels a pending reconnect (Forget, Reset, offline)
  close(){ this.dropWs(); this.el.remove(); }
}
