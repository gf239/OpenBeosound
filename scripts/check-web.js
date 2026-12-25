// Run by scripts/test.sh under JavaScriptCore's `jsc`: loads the full panel's scripts in the order
// web/index.html lists them, against an inert stand-in for the browser. The scripts share one global
// scope, so a top-level statement that uses a name declared only in a later script fails here, as
// does any syntax error. While they load, event handlers and network replies never run. After
// loading, a few functions that need no browser are checked for what they compute, and /info is
// answered to check what the page takes from the app.
var __checkWebFiles = typeof scriptArgs !== 'undefined' ? scriptArgs : arguments;
(function () {
  // Anything: callable, constructible, every property is another one, never a settled promise.
  function inert() {
    return new Proxy(function () {}, {
      get(target, key) {
        if (key === Symbol.toPrimitive) return () => '';
        if (key === Symbol.iterator) return function* () {};
        if (key === 'then') return () => inert();
        if (key === 'length') return 0;
        if (typeof key === 'symbol') return undefined;
        return inert();
      },
      set: () => true,
      has: () => true,
      apply: () => inert(),
      construct: () => inert(),
    });
  }

  const g = globalThis;
  let items = {};
  g.window = g.self = g;
  g.console = { log() {}, info() {}, warn() {}, debug() {}, error() {} };
  g.localStorage = g.sessionStorage = {
    getItem: k => (k in items ? items[k] : null),
    setItem: (k, v) => { items[k] = String(v); },
    removeItem: k => { delete items[k]; },
    clear: () => { items = {}; },
  };
  g.setTimeout = g.setInterval = () => 0;
  g.clearTimeout = g.clearInterval = g.queueMicrotask = () => {};
  for (const name of ['document', 'navigator', 'location', 'history', 'performance', 'CSS', 'getComputedStyle',
                      'matchMedia', 'requestAnimationFrame', 'cancelAnimationFrame', 'fetch', 'WebSocket',
                      'AbortController', 'Event', 'CustomEvent', 'MutationObserver', 'ResizeObserver', 'Audio',
                      'Blob', 'FileReader', 'URL', 'URLSearchParams', 'alert', 'confirm', 'prompt',
                      'addEventListener', 'removeEventListener', 'innerWidth', 'innerHeight', 'devicePixelRatio',
                      'webkit', 'crypto']) {
    if (!(name in g) || name === 'URL') g[name] = inert();
  }

  let failed = 0;
  for (const file of __checkWebFiles) {
    try {
      load(file);
    } catch (e) {
      failed++;
      print(file + ': ' + e + (e.stack ? '\n  ' + e.stack.split('\n')[0] : ''));
    }
  }
  if (failed) throw new Error(failed + ' of ' + __checkWebFiles.length + ' panel scripts failed to load');

  const wrong = [];
  let checks = 0;
  const expect = (what, got, want) => { checks++; if (got !== want) wrong.push(what + ': got ' + JSON.stringify(got) + ', expected ' + JSON.stringify(want)); };

  // core.js: a Bluetooth source with no track information sends "Not Provided" where a title belongs.
  expect('told drops the placeholder', told(' Not Provided '), '');
  expect('told keeps a title', told(' Some Title '), 'Some Title');
  expect('told takes nothing for no title', told(undefined), '');

  // pair.js: the link monitor shows the last WINDOW_S seconds, whatever the pace of its samples.
  const t0 = 1e12, s = 1000;
  for (let i = 0; i <= 300; i++) push('rssiS', -40 - (i % 3), t0 + i * s);              // one sample a second for five minutes
  trim(t0 + 300 * s);
  expect('samples that left the window are dropped', pair.at.rssiS[0], t0 + (300 - WINDOW_S) * s);
  expect('values and times stay in step', pair.hist.rssiS.length, pair.at.rssiS.length);
  expect('a value keeps its time', pair.hist.rssiS[0], -40 - ((300 - WINDOW_S) % 3));
  for (let i = 0; i < 1000; i++) push('rttS', 20, t0);                                  // a clock that stands still
  trim(t0);
  expect('the number of samples is bounded', pair.hist.rttS.length, WINDOW_S * 1000 / TICK_MS);
  push('txfS', NaN, t0); push('txfS', null, t0); push('txfS', undefined, t0);
  expect('no reading is no sample', pair.hist.txfS.length, 0);

  const look = { min: 0, max: 10, good: 'GOOD', bad: 'BAD' };
  const full = chart([1, 2, 9], [t0, t0 + 60 * s, t0 + 120 * s], t0 + 120 * s, t0, { ...look, ok: v => v < 5 });
  expect('a sample sits at its own time', full.includes('points="0.0,74.0 240.0,68.0 480.0,26.0"'), true);
  expect('a failing newest value warns', full.includes('stroke="BAD"') && !full.includes('GOOD'), true);
  expect('a watched window says so', full.includes('>last 120 s<'), true);
  const young = chart([9, 2], [t0 + 100 * s, t0 + 120 * s], t0 + 120 * s, t0 + 90 * s, { ...look, ok: v => v < 5 });
  expect('a passing newest value does not warn', young.includes('stroke="GOOD"') && !young.includes('BAD'), true);
  expect('a window still filling says how far', young.includes('>30 of 120 s<'), true);
  expect('a sample older than the window stays at the left edge', chart([1, 2], [t0 - 500 * s, t0], t0, t0 - 500 * s, look).includes('points="0.0,74.0 480.0,68.0"'), true);
  expect('the plot keeps to its band, clear of the axis labels', chart([0, 10], [t0, t0 + s], t0 + s, t0, look).includes('points="476.0,80.0 480.0,20.0"'), true);
  expect('nothing to judge, no warning', chart([0, 0], [t0, t0 + s], t0 + s, t0, look).includes('stroke="GOOD"'), true);
  expect('the stream rate is never judged', CHARTS.thrS.ok, undefined);
  expect('a weak signal warns where the quality rule does', [CHARTS.rssiS.ok(FAIR_DBM), CHARTS.rssiS.ok(FAIR_DBM - 1)].join(), 'true,false');
  expect('failed transmissions warn where the quality rule does', [CHARTS.txfS.ok(FAIR_TXF), CHARTS.txfS.ok(FAIR_TXF + 0.1)].join(), 'true,false');
  expect('a round-trip longer than a tick warns', [CHARTS.rttS.ok(TICK_MS), CHARTS.rttS.ok(TICK_MS + 1)].join(), 'true,false');

  // core.js: the Wi-Fi bitrate arrives in steps of 100 kbit/s.
  expect('a bitrate of 1300 is 130 Mbit/s', phyRate(1300), '130 Mbit/s');
  expect('a bitrate of 1376 is 137.6 Mbit/s', phyRate(1376), '137.6 Mbit/s');
  expect('no bitrate is a dash', phyRate(undefined), '–');

  // core.js: the app answers a call within the whole seconds sent as x-timeout, with a 504 if the speaker did not. The page waits
  // a second longer, so that this answer arrives. Here no answer comes, and the page's own timer is fired by hand.
  const page = { setTimeout: g.setTimeout, AbortController: g.AbortController, fetch: g.fetch }, timers = [], sent = [];
  g.setTimeout = (f, ms) => { timers.push({ f, ms }); return timers.length; };
  g.AbortController = function () { const signal = { aborted: false }; this.signal = signal; this.abort = r => { signal.aborted = true; signal.reason = r; signal.onabort?.(); }; };
  g.fetch = (url, o) => { sent.push(o.headers['x-timeout']); return new Promise((_, fail) => { o.signal.onabort = () => fail(Object.assign(new Error('aborted'), { name: 'AbortError' })); }); };
  // api() arms its timer and sends before it first waits; other scripts' timers can come in between two calls.
  const call = (...args) => { const t = timers.length, s = sent.length, done = api(...args); return { done, timer: timers[t], timeout: sent[s] }; };
  let said = '';
  const probe = call('192.168.1.20', 'GET', 'speakerlink/status', undefined, 2500);
  probe.done.catch(e => { said = e.message; });
  expect('the app is given whole seconds', probe.timeout, '3');
  expect('the page waits a second longer than the app', probe.timer.ms, 4000);
  probe.timer.f(); drainMicrotasks();
  expect('the page\'s own timeout names no cause', /^GET speakerlink\/status timed out after \d+ s$/.test(said), true);
  const plain = call('192.168.1.20', 'GET', 'state');
  plain.done.catch(() => {});
  expect('the default timeout gives the app 15 s', plain.timeout, '15');
  expect('and the page 16 s', plain.timer.ms, 16000);
  plain.timer.f(); drainMicrotasks();
  Object.assign(g, page);

  // pair.js: the speakers' byte counts are 32 bits wide and arrive signed.
  expect('a count past 2 GB is read as it was meant', u32(-226095971), 4068871325);
  expect('a count below 2 GB is left alone', u32(1160000000), 1160000000);
  expect('no count stays no count', fmtB(u32(undefined)), '–');
  expect('growth across the sign change', grown(-2147483648, 2147483647), 1);
  expect('growth across the start at zero', grown(500, -296), 796);
  expect('ordinary growth', grown(1500, 1000), 500);
  expect('a rate from two readings, in kbit/s', rate({ bytes:-1000, packets:20 }, { bytes:-63500, packets:10 }, 0.5), 1000);
  expect('no rate without an earlier reading', rate({ bytes:5, packets:1 }, undefined, 0.5), null);
  expect('no rate without time between two readings', rate({ bytes:5, packets:2 }, { bytes:1, packets:1 }, 0), null);
  expect('no rate across a restart', rate({ bytes:1000, packets:3 }, { bytes:-1294967296, packets:26000000 }, 60), null);

  // cards.js: the room compensation chart draws one line for each curve a speaker reports, over a logarithmic frequency axis.
  const flat = [{ frequency: 100, gain: 0 }, { frequency: 1000, gain: 0 }, { frequency: 10000, gain: 0 }];
  const curves = rcChart({ measuredResponse: flat, compensation: flat, referenceResponse: [] });
  expect('one line for each reported curve', (curves.match(/<polyline/g) || []).length, 2);
  expect('1 kHz lies midway between 100 Hz and 10 kHz', (curves.match(/points="34\.0,[\d.]+ 309\.0,[\d.]+ 584\.0,[\d.]+"/g) || []).length, 2);
  expect('the legend counts the points', curves.includes('measured (3 points)') && curves.includes('correction (3 points)') && !curves.includes('reference'), true);
  expect('no curves, no chart', rcChart({}), '');

  // cards.js: the scan grid has a cell for each address the sweep probes, which it works out from the subnet the sweep's events name.
  const swept = cidr => { const v = sweepHosts(cidr), ip = n => [n >>> 24, (n >>> 16) & 255, (n >>> 8) & 255, n & 255].join('.');
    return v.length > 2 ? `${v.length}: ${ip(v[0])} … ${ip(v.at(-1))}` : v.map(ip).join(', '); };
  expect('a /24 without its network and broadcast addresses', swept('192.168.1.0/24'), '254: 192.168.1.1 … 192.168.1.254');
  expect('an address with a prefix length stands for its subnet', swept('192.168.1.20/24'), '254: 192.168.1.1 … 192.168.1.254');
  expect('a /20, the most a sweep takes', swept('172.16.16.0/20'), '4094: 172.16.16.1 … 172.16.31.254');
  expect('both addresses of a /31', swept('10.0.0.5/31'), '10.0.0.4, 10.0.0.5');
  expect('the one address of a /32', swept('10.0.0.5/32'), '10.0.0.5');
  expect('no cells for anything else', ['10.0.0.0/19', '10.0.0.0/33', '10.0.0.256/24', '10.0.0.0', undefined].map(swept).join('|'), '||||');

  // speaker.js: the remote menu draws each folder with the items in it that can be triggered, in the order the speaker links them.
  const drawn = m => remoteMenu(m).map(g => `${g.label}${g.folder? ' (folder)' : ''}: ${g.leaves.map(l => l.text).join(', ')}`).join(' | ');
  const menu = { M: { label:'MUSIC', firstChildMenuItemId:'m1' }, m1: { label:'Radio', parentMenuItemId:'M', nextSiblingMenuItemId:'m2', actionList:[{ type:'scene' }] },
    m2: { label:'Deezer', parentMenuItemId:'M', actionList:[{ type:'source' }] }, L: { label:'LIST', firstChildMenuItemId:'l1' },
    l1: { label:'Sub A', parentMenuItemId:'L', nextSiblingMenuItemId:'l2', firstChildMenuItemId:'a1' }, a1: { label:'A one', parentMenuItemId:'l1', actionList:[{ type:'scene' }] },
    l2: { label:'Sub B', parentMenuItemId:'L', firstChildMenuItemId:'b1', actionList:[{ type:'open' }] }, b1: { label:'B one', parentMenuItemId:'l2', actionList:[{ type:'scene' }] },
    T: { label:'TV', actionList:[{ type:'source' }] }, E: { label:'Empty' } };
  expect('the remote menu as the speaker lists it', drawn(menu), 'Sub A (folder): A one | Sub B (folder): open Sub B, B one | MUSIC (folder): Radio, Deezer | TV: TV');
  expect('no remote menu', drawn(undefined), '');
  // A device can send items that share children, contain themselves or nest without end. Each item is drawn once, and the work
  // grows with the size of the answer: here 1000 folders all list the same 200 subfolders, and those all list the same 200 items.
  const shared = {};
  for (let i = 0; i < 200; i++) shared['L' + i] = { label:'L' + i, parentMenuItemId:'S0', nextSiblingMenuItemId: i < 199? 'L' + (i + 1) : undefined, actionList:[{ type:'scene' }] };
  for (let i = 0; i < 200; i++) shared['S' + i] = { label:'S' + i, parentMenuItemId:'F0', nextSiblingMenuItemId: i < 199? 'S' + (i + 1) : undefined, firstChildMenuItemId:'L0' };
  for (let i = 0; i < 1000; i++) shared['F' + i] = { label:'F' + i, firstChildMenuItemId:'S0' };
  let reads = 0;
  for (const k of Object.keys(shared)) shared[k] = new Proxy(shared[k], { get: (o, p) => { reads++; return o[p]; } });
  expect('an item that many folders list is drawn once', remoteMenu(shared).reduce((n, g) => n + g.leaves.length, 0), 200);
  expect('the remote menu reads each item a few times at most', reads <= 10 * Object.keys(shared).length, true);
  expect('a folder that contains itself', drawn({ R: { label:'R', firstChildMenuItemId:'R', actionList:[{ type:'scene' }] } }), 'R: R');
  const deep = {};
  for (let i = 0; i < 100000; i++) deep['d' + i] = { label:'d' + i, parentMenuItemId: i? 'd' + (i - 1) : undefined, firstChildMenuItemId: i < 99999? 'd' + (i + 1) : undefined, actionList: i < 99999? [] : [{ type:'scene' }] };
  expect('a menu nested 100000 deep', drawn(deep), 'd99998 (folder): d99999');

  // speaker.js: the room compensation switch stores the choice in the active listening mode, then activates the mode again. A stand-in
  // card records what setRcMode asks of apply() and of the speaker, and what it writes on the switch's badge and under the card's name.
  // Its apply() numbers each write as it starts, as the real one does; the speaker answers the activation as each check needs. Each
  // check of a stored write starts with the same steps: the PUT, then the badge saying the activation is on its way, then the activation.
  const utc = TIME_UTC; TIME_UTC = true;
  let tip = '';
  const rcm = (stored, answer, meanwhile = () => {}) => {
    const seen = [], sp = Object.assign(Object.create(Speaker.prototype), { base: '192.168.1.40', active: 100, modes: [{ id: 100, name: 'Optimal', role: 'standalone', features: {}, triggers: [] }],
      apply(o) { this.applySeq = this.applySeq || {}; this.applySeq[o.key] = (this.applySeq[o.key] || 0) + 1; seen.push(`${o.method} ${o.path}`); return Promise.resolve(stored); },
      call(method, path) { seen.push(`${method} ${path}`); meanwhile(this); return answer === 'accepted' ? Promise.resolve(null) : Promise.reject(new Error(`${method} ${path} ${answer}`)); },
      st(key, cls, text, title) { seen.push(`${key} ${cls}: ${text}`); tip = title; },
      lastChange(text, bad) { seen.push(`${bad ? 'bad ' : ''}last change: ${text}`); } });
    speakers.set(sp.base, sp); sp.setRcMode(false); drainMicrotasks(); speakers.delete(sp.base);
    return seen.join(' | ').replace(/\d\d:\d\d:\d\d UTC/g, '12:00:00 UTC');
  };
  const steps = 'PUT sound/listening-modes/100 | rcm pending: stored, re-activating… | POST sound/listening-modes/100/activate', named = 'room compensation bypassed in mode Optimal';
  expect('an accepted activation is sent, and the last change names the switch', rcm(true, 'accepted'),
    `${steps} | rcm sent: stored, re-activation sent 12:00:00 UTC | last change: ${named}: stored, re-activation sent 12:00:00 UTC`);
  expect('its tooltip says what was read back and what was sent', tip, 'The speaker reported the mode stored with the correction bypassed. ' +
    'It accepted POST sound/listening-modes/100/activate. There is no value to read back that shows whether the change is in effect.');
  expect('a refused activation fails', rcm(true, '→ 500 refused'),
    `${steps} | rcm fail: stored, re-activation failed | bad last change: ${named}: stored, re-activation FAILED — POST sound/listening-modes/100/activate → 500 refused`);
  expect('a write that was not stored sends no activation', rcm(false, 'accepted'), 'PUT sound/listening-modes/100');
  const either = meanwhile => [rcm(true, 'accepted', meanwhile), rcm(true, '→ 500 refused', meanwhile)].join(' / ');
  expect('an activation that a newer click superseded paints nothing', either(sp => { sp.applySeq.rcm++; }), `${steps} / ${steps}`);
  expect('nor does one for a card forgotten meanwhile', either(sp => { speakers.delete(sp.base); }), `${steps} / ${steps}`);
  expect('nor one accepted after a Reset', rcm(true, 'accepted', () => { RESET_GEN++; }), steps);
  expect('one that Reset cancelled says so', rcm(true, 'cancelled by Reset', () => { RESET_GEN++; }),
    `${steps} | rcm fail: stored, re-activation cancelled by Reset | bad last change: ${named}: stored, re-activation cancelled by Reset`);
  TIME_UTC = utc;

  // cards.js and main.js: a panel with no speakers of its own takes on the ones the app has saved, until a card leaves its list.
  expect('the app\'s speakers, without its secondaries', fromApp(['192.168.1.20', '192.168.1.20/proxy/12345678', 7], 0, false).join(), '192.168.1.20');
  expect('none while the panel has speakers of its own', fromApp(['192.168.1.20'], 1, false).length, 0);
  expect('none once a card has left the list', fromApp(['192.168.1.20'], 0, true).length, 0);
  expect('none without a list', fromApp(undefined, 0, false).length, 0);
  // The app's first sweep can save a speaker after the page has loaded. Each /info read here is answered at once.
  let info = { speakers: [] };
  g.fetch = url => url === '/info' ? Promise.resolve({ json: () => Promise.resolve(info) }) : new Promise(() => {});
  const read = () => { loadInfo(); drainMicrotasks(); return [...speakers.keys()].join(); };
  expect('an empty list in the app adds nothing', read(), '');
  info = { speakers: ['192.168.1.20'] };
  expect('a later read adds what the app saved since', read(), '192.168.1.20');
  info = { speakers: ['192.168.1.20', '192.168.1.30'] };
  expect('a panel with speakers of its own takes no more', read(), '192.168.1.20');
  removeSpeaker('192.168.1.20');
  expect('a list emptied with Forget stays empty', read(), '');

  // speaker.js and pair.js: Reset cancels every request in flight and checks each speaker again. Two stand-in cards form a watched
  // pair. A request is answered at once, or, while `hold` says so, held until it is answered, fails or is cancelled.
  const hub = '192.168.1.60', sat = hub + '/proxy/12345678', held = [];
  const assoc = { type: 'stereo', primary: { channel: 'left' }, secondary: { channel: 'right', serialNumber: '12345678' } };
  const replies = { 'speakerlink/association': assoc, 'speakerlink/status': { type: 'stereo', speakers: [{ health: 'good' }], roleInfo: { role: 'primary', clockSync: 'good' } },
    network: { wireless: { networkInfo: { rssi: { level: -50 }, txInfo: { failed: 0 }, rxInfo: { bytes: 0, packets: 0 } } } } };
  let hold = () => false;
  g.AbortController = function () { const signal = { aborted: false }; this.signal = signal; this.abort = r => { signal.aborted = true; signal.reason = r; signal.onabort?.(); }; };
  g.fetch = (url, o) => new Promise((done, fail) => { const [, base, path] = /^\/p\/(.+?)\/api\/v1\/(.+)$/.exec(url);
    const reply = () => done({ ok: true, status: 200, text: () => Promise.resolve(JSON.stringify(replies[path] ?? {})) });
    if (!hold(base, path)) return reply();
    held.push({ base, path, reply, fail }); o.signal.onabort = () => fail(Object.assign(new Error('aborted'), { name: 'AbortError' })); });
  const card = (base, more) => Object.assign(Object.create(Speaker.prototype), { base, ip: hub, via: base === hub ? null : hub, serial: base === hub ? null : '12345678',
    name: base, d: {}, state: {}, modes: [], online: true, loaded: true, firstCheck: false, assoc: null, el: inert(), paint() {}, paintHealth() { this.painted = this.online; }, load() {} }, more);
  const prim = card(hub, { assoc }), sec = card(sat);
  speakers.set(hub, prim); speakers.set(sat, sec);
  pairTick(); drainMicrotasks();
  expect('the stand-in pair is watched', pair.lastQ, 'EXCELLENT');
  const events = pair.events.length;
  hold = () => true; prim.check(); pairTick(); resetAll(); drainMicrotasks();
  expect('a check that Reset cancelled leaves its speaker being checked', prim.online, null);
  expect('and each card shows its speaker being checked', `${prim.painted}|${sec.painted}`, 'null|null');
  expect('and keeps its association', prim.assoc?.secondary?.serialNumber, '12345678');
  expect('an update of the pair window that Reset cancelled rates nothing', pair.lastQ, 'EXCELLENT');
  expect('and logs no event', pair.events.length, events);
  // speaker.js: a card being checked shows the status of a new card, whatever it showed before.
  const parts = { '.health': { dataset: { tip: 'No answer within 3 s.' }, className: 'health off', textContent: 'OFFLINE' }, '.hstat': { textContent: 'not seen since the page opened' }, '.dot': { className: 'dot err' } };
  const marks = new Set(['offline']);
  Object.assign(Object.create(Speaker.prototype), { online: null, el: { querySelector: sel => parts[sel], classList: { add: c => marks.add(c), remove: c => marks.delete(c) } } }).paintHealth();
  expect('a card being checked says so', `${parts['.health'].textContent} ${parts['.health'].className}`, 'CHECKING health dim');
  expect('with the status tooltip', parts['.health'].dataset.tip, TIP.status);
  expect('and no sign of an earlier outage', `${parts['.hstat'].textContent}|${parts['.dot'].className}|${marks.has('offline')}`, '|dot|false');
  // A speaker being checked is not taken for one that does not answer. The primary answers the check Reset started, and the window
  // is updated while the secondary's check is still open.
  hold = () => false; held.findLast(r => r.base === hub && r.path === 'state').reply(); drainMicrotasks();
  pairTick(); drainMicrotasks();
  expect('a secondary being checked is asked, not taken for down', pair.lastQ, 'EXCELLENT');
  expect('and shown as being checked', pairWord(sec).join(), 'CHECKING,dim');
  expect('a speaker that does not answer is shown offline', pairWord({ online: false }).join(), 'OFFLINE,off');
  expect('its settings are not compared yet', syncCheck(prim, sec)[0], 'secondary being checked — cannot compare');
  expect('nor are those of a missing one', syncCheck(prim, null)[0], 'secondary missing — cannot compare');
  expect('nor those of one that answered without its state', syncCheck(prim, { online: true, state: null })[0], 'secondary sent no state — cannot compare');
  expect('the link to a missing one is not called unreachable', linkQuality(null, false, undefined, 0, null, true)[2], 'secondary missing');
  expect('the link to one that does not answer is', linkQuality(null, false, undefined, 0, null, false)[2], 'secondary not reachable');
  expect('a test is refused with the reason', testRefusal('both', [prim, sec]), 'the secondary speaker is being checked');
  expect('also for a primary being checked', testRefusal('both', [{ online: null }, sec]), 'the primary speaker is being checked');
  expect('a speaker that does not answer is not reachable', testRefusal('left', [{ online: false }]), 'the left speaker is not reachable');
  expect('a speaker with no card is missing', testRefusal('right', [null]), 'the right speaker is missing');
  expect('speakers that answer are sent the test', testRefusal('both', [prim, prim]), null);
  // pair.js: a slow update of the window reads both speakers' state. While it waits, the primary's event says it went to standby,
  // and a check of the secondary, asked after those reads, finds it in standby too. Neither card takes the update's older readings.
  const slowAt = held.length; pair.tick = 0; hold = () => true; pairTick(); sec.check(); prim.onEvent('WebSocketEventPowerState', { value: 'standby' });
  replies.state = { powerState: { value: 'standby' } }; held.at(-1).reply(); drainMicrotasks();   // the check of the secondary
  delete replies.state; hold = () => false; for (const r of held.slice(slowAt, -1)) r.reply(); drainMicrotasks();   // the update's reads
  expect('the states the cards store while a slow update of the window waits outlast its older readings', `${prim.state?.powerState?.value}|${sec.state?.powerState?.value}`, 'standby|standby');
  // An update of the window that was waiting for its reads when a failed check cleared the association draws nothing from it. In
  // a swapped pair, the window would show the primary on the left.
  const swapped = { type: 'stereo', primary: { channel: 'right' }, secondary: { channel: 'left', serialNumber: '12345678' } };
  replies['speakerlink/association'] = swapped; prim.assoc = swapped; sec.online = true;
  pairTick(); drainMicrotasks();
  expect('a pair whose primary plays right is drawn so', pair.sides, 'right');
  const waiting = held.length; pair.tick = 1; hold = () => true; pairTick();   // a fast update: it does not read the association
  prim.online = false; prim.assoc = null;   // what a failed check does
  pair.lastQ = 'GOOD';   // a rating its reads would not give
  hold = () => false; for (const r of held.slice(waiting)) r.reply(); drainMicrotasks();
  expect('and stays so when a failed check clears the association meanwhile', pair.sides, 'right');
  expect('that update rates nothing either', pair.lastQ, 'GOOD');
  // While the primary is not found, each speaker's word in the window, and the window bar, follow the cards: none from before stays.
  const shown = {}, el = sel => ({ get textContent() { return shown[sel] ?? ''; }, set textContent(v) { shown[sel] = v; }, className: '', dataset: {}, removeAttribute() {} });
  sec.online = null; pairUnreachable(prim, { querySelectorAll: sel => [el(sel)], querySelector: () => null });
  expect('the window gives each speaker the word of its card', ['p.status', 's.status', 'bar.sum'].map(f => shown[`[data-f="${f}"]`]).join('|'),
    'OFFLINE|CHECKING|L CHECKING · R OFFLINE · vol – · –');
  prim.online = true; prim.state = { powerState: { value: 'on' } }; pairUnreachable(prim, { querySelectorAll: sel => [el(sel)], querySelector: () => null });
  expect('also to a primary that answers, with the reason it is not found yet', ['p.status', 'qwhy', 'bar.sum'].map(f => shown[`[data-f="${f}"]`]).join('|'),
    'IDLE|the primary answers; the pair is not confirmed yet|L CHECKING · R IDLE · vol – · –');
  expect('and the stamp says so', shown['[data-f="upd"]'].replace(/ · .*/, ''), 'pair not confirmed');
  // speaker.js: a refetch that Reset cancelled writes nothing back, repaints nothing and drops the follow-up asked for meanwhile, so its
  // card stays as Reset drew it.
  let repainted = false;
  prim.online = true; prim.state = {}; prim.paint = () => { repainted = true; };
  hold = () => true; prim.refetch(); prim.refetch();   // the second call asks for a follow-up
  replies.state = { powerState: { value: 'on' } }; held.findLast(r => r.base === hub && r.path === 'state').reply(); drainMicrotasks(); delete replies.state;   // its read of the state is answered before Reset
  resetAll(); hold = () => false; drainMicrotasks();
  expect('a refetch that Reset cancelled writes nothing back and repaints nothing, nor does a follow-up asked for meanwhile', `${repainted}|${JSON.stringify(prim.state)}|${prim.d.state}`, 'false|{}|undefined');
  // speaker.js: the first check that answers after an outage, a Reset or on a new card colours the dot; the load it starts paints only
  // at its end.
  const dot = { className: '' }, back = card('192.168.1.61', { ip: '192.168.1.61', via: null, el: { querySelector: sel => sel === '.dot' ? dot : inert(), dataset: {} } });
  speakers.set(back.base, back); replies.state = { powerState: { value: 'on' } };
  const dots = [[false, 'dot err'], [null, 'dot']].map(([before, cls]) => {   // after an outage the card stays loaded; after Reset it does not
    Object.assign(back, { online: before, loaded: before === false }); dot.className = cls; back.check(); drainMicrotasks(); return dot.className; });
  delete replies.state; speakers.delete(back.base);
  expect('a speaker that answers again after an outage or a Reset shows its power state at once', dots.join(), 'dot on,dot on');
  // pair.js and speaker.js: a write that Reset cancelled says so, and an unpair says what the secondary may have done meanwhile.
  const badges = [];
  hold = () => true; syncModes(prim, sec, (k, cls, text) => badges.push(`${k} ${cls}: ${text}`)); resetAll(); hold = () => false; drainMicrotasks();
  expect('a Sync to secondary that Reset cancelled says so', badges.join(' | '), 'msync pending: reading both mode lists… | msync fail: cancelled by Reset');
  let unpaired = '';
  prim.assoc = assoc; prim.lastChange = text => { unpaired = text; };
  hold = () => true; prim.unpair(); resetAll(); hold = () => false; drainMicrotasks();
  expect('an unpair whose release Reset cancelled says what may have happened', unpaired,
    'unpair: cancelled by Reset — the secondary may have taken the release; the association is untouched — run Unpair again');
  // speaker.js: an unpair on a LAN card that does not know its association, as after a failed check, reads it first, then releases
  // the secondary it names before anything else is sent. No timer fires here, so the unpair stops in its wait after the release.
  const asked = [], relay = g.fetch; let refuse = false;
  g.fetch = (url, o) => { asked.push(`${o.method} ${url.slice(3).replace('/api/v1/', ' ')}`);
    return refuse && url.endsWith('/association') ? Promise.resolve({ ok: false, status: 500, text: () => Promise.resolve('refused') }) : relay(url, o); };
  prim.assoc = null; prim.unpair(); drainMicrotasks();
  expect('an unpair that does not know the association reads it, then releases the secondary', asked.join(' | '), `GET ${hub} speakerlink/association | PUT ${sat} speakerlink/role`);
  // One whose read is refused or answered without a type sends nothing more and says why, as does one whose read Reset cancelled.
  // Each starts with no last change recorded, and the checks that Reset starts are left out of what was sent.
  const unread = reset => { asked.length = 0; unpaired = ''; prim.assoc = null; hold = () => reset; prim.unpair(); if (reset) resetAll(); hold = () => false; drainMicrotasks();
    return `${asked.filter(r => !r.endsWith(' state')).join(' | ')} → ${unpaired}`; };
  const notRead = `GET ${hub} speakerlink/association → unpair: association not readable — nothing changed`;
  refuse = true; expect('one whose read of the association is refused sends nothing more and says why', unread(false), notRead); refuse = false;
  expect('and gives the stereo pair window the reason', prim.unpairNote, 'association not readable — nothing changed');
  replies['speakerlink/association'] = {}; expect('as does one whose read is answered without a type', unread(false), notRead); replies['speakerlink/association'] = swapped;
  expect('and gives the stereo pair window the same reason', prim.unpairNote, 'association not readable — nothing changed');
  expect('one whose read Reset cancelled sends nothing more and says so', unread(true), `GET ${hub} speakerlink/association → unpair: cancelled by Reset — the association is untouched`);
  g.fetch = relay; prim.assoc = assoc;
  // pair.js: after Forget on the secondary's card, the window gives the reason for the link's DOWN: the secondary is missing.
  held.findLast(r => r.base === hub && r.path === 'state').reply(); drainMicrotasks();   // the primary answers the check of the last Reset
  const realDoc = g.document, reason = {};
  const field = sel => new Proxy({}, { get: (o, k) => k === 'textContent' ? reason[sel] : inert(), set: (o, k, v) => { if (k === 'textContent') reason[sel] = v; return true; } });
  const wPair = new Proxy({}, { get: (o, k) => k === 'querySelectorAll' ? sel => [field(sel)] : inert() });
  g.document = { querySelector: sel => sel === '#w-pair' ? wPair : inert(), querySelectorAll: () => [] };
  speakers.delete(sat); pair.tick = 1; pairTick(); drainMicrotasks(); g.document = realDoc;
  expect('the link to a secondary with no card is down because it is missing', reason['[data-f="qwhy"]'], 'secondary missing');
  // pair.js: a control of the stereo pair window that has the focus, as after a key press on it, keeps it when the window is drawn
  // anew for the same primary. For another primary, or when that control is not drawn again, the window's title takes it. When the
  // window goes, the focus goes to something shown. fDoc is a stand-in document whose elements are built from the HTML the panel
  // writes: the focus of an element that is removed falls to the page, and an element that is detached, or in a window that is hidden
  // or not present, takes none. Setup is minimised.
  const fDoc = { activeElement: null }, fIds = {}, fWins = [], cssWas = g.CSS, fData = k => 'data-' + String(k).replace(/[A-Z]/g, c => '-' + c.toLowerCase());
  const fMatch = (n, sel) => { const m = /^(\w*)(?:\.([\w-]+))?(?:\[([\w-]+)(?:="?([^"\]]*)"?)?\])?$/.exec(sel);
    return !!m && (!m[1] || n.tag === m[1]) && (!m[2] || n.classList.contains(m[2])) && (!m[3] || (m[3] in n.attrs && (m[4] === undefined || n.attrs[m[3]] === m[4]))); };
  const fAll = (e, sel) => e.kids.flatMap(k => [...(fMatch(k, sel) ? [k] : []), ...fAll(k, sel)]);
  const fShown = e => { for (let n = e; n; n = n.up) { if (n === fDoc.body) return true; if (n.hidden || (n.classList.contains('win') && (n.dataset.state === 'closed' || n.dataset.present === '0'))) return false; } return false; };
  const fEl = (tag, attrs = {}, up = fDoc.body) => { const e = { tag, attrs, up, kids: [], className: attrs.class || '', textContent: '', value: attrs.value ?? '', html: '',
      dataset: new Proxy({}, { get: (o, k) => e.attrs[fData(k)], set: (o, k, v) => { e.attrs[fData(k)] = String(v); return true; }, deleteProperty: (o, k) => delete e.attrs[fData(k)] }),
      classList: { contains: c => e.className.split(' ').includes(c), toggle: (c, on) => { e.className = [...e.className.split(' ').filter(x => x && x !== c), ...(on ? [c] : [])].join(' '); } },
      getAttribute: n => e.attrs[n] ?? null, setAttribute: (n, v) => { e.attrs[n] = String(v); }, hasAttribute: n => n in e.attrs, removeAttribute: n => { delete e.attrs[n]; },
      addEventListener() {}, getContext: () => inert(), focus() { if (fShown(e)) fDoc.activeElement = e; },
      contains: n => { for (; n; n = n.up) if (n === e) return true; return false; }, closest: sel => { for (let n = e; n; n = n.up) if (fMatch(n, sel)) return n; return null; },
      querySelectorAll: sel => fAll(e, sel), querySelector: sel => fAll(e, sel)[0] ?? null,
      set innerHTML(h) { const lost = fDoc.activeElement !== e && e.contains(fDoc.activeElement), open = [e]; for (const k of e.kids) k.up = null; e.kids = []; e.html = h;
        for (const [, end, t, at] of h.matchAll(/<(\/?)([\w-]+)((?:[^>"]|"[^"]*")*)>/g)) { if (end) { if (open.length > 1) open.pop(); continue; }
          const k = fEl(t, Object.fromEntries([...at.matchAll(/([\w-]+)(?:="([^"]*)")?/g)].map(([, n, v = '']) => [n, v])), open.at(-1)); if (t !== 'input' && !at.endsWith('/')) open.push(k); }
        if (lost) fDoc.activeElement = fDoc.body; } };
    if (up) up.kids.push(e); return e; };
  fDoc.body = fEl('body', {}, null);
  const fAt = () => { const e = fDoc.activeElement; return e?.label || (e?.hasAttribute('data-dock') ? 'chip ' + e.getAttribute('data-dock') : e?.tag); };   // where the focus is
  const fPair = fEl('section', { class: 'win pair', 'data-win': 'pair', 'data-state': 'open', 'data-present': '1' }), fPairBody = fEl('div', { id: 'pp-body' }, fPair);
  Object.assign(fEl('button', { class: 'win-title' }, fPair), { label: 'pair title' });   // the title in the window's bar, which names the pair
  const fCard = fEl('section', { class: 'win card', 'data-win': 'spk:' + hub, 'data-state': 'open' }), fCardTitle = Object.assign(fEl('button', { class: 'win-title' }, fCard), { label: 'card title' });
  const fSetup = fEl('section', { class: 'win', 'data-win': 'setup', 'data-state': 'min' }), fSetupTitle = Object.assign(fEl('button', { class: 'win-title' }, fSetup), { label: 'Setup title' });
  const fChips = fEl('span', { id: 'dockchips' }, fEl('div', { id: 'dock' })), fOut = Object.assign(fEl('button', { id: 'reset' }), { label: 'Reset' });   // as Reset in the page header
  fWins.push(fPair, fCard, fSetup);
  Object.assign(fIds, { '#w-pair': fPair, '#pp-body': fPairBody, [`.win[data-win="spk:${hub}"]`]: fCard, '#w-setup .win-title': fSetupTitle, '#dock': fChips.up, '#dockchips': fChips });
  const fView = new Proxy(Object.assign(fDoc, { querySelector: sel => fIds[sel] ?? (sel.startsWith('#dock ') ? fChips.querySelector(sel.slice(6)) : inert()),
    querySelectorAll: sel => sel === '.win[data-win]' ? [...fWins] : [] }), { get: (o, k) => k in o ? o[k] : inert() });
  g.document = fView; g.CSS = { escape: String };
  prim.loaded = true; prim.assoc = swapped; pair.tick = 1; pairTick(); drainMicrotasks();   // the window, drawn with the primary on the right
  const swapWas = $('[data-pa="swap"]', fPairBody); swapWas.focus(); buildPairPanel(prim, null, true, true);
  expect('a control of the stereo pair window that has the focus keeps it when the window is drawn anew, as after Swap L/R', `${fDoc.activeElement !== swapWas}|${fDoc.activeElement.getAttribute('data-pa')}`, 'true|swap');
  const evWas = $('[data-f="events"]', fPairBody); evWas.focus(); buildPairPanel(prim, null, true, true);
  expect('and so does the list of pair events', `${fDoc.activeElement !== evWas}|${fDoc.activeElement.getAttribute('data-f')}`, 'true|events');
  const [ttX, ttY] = $$('[data-ptt]', fPairBody); ttX.value = '0.30'; ttX.dataset.dirty = '1'; ttY.value = '0.10'; ttX.focus(); buildPairPanel(prim, null, true, true);
  const [ttX2, ttY2] = $$('[data-ptt]', fPairBody);
  expect('so does a Beosonic field being typed in, and both fields keep what they hold', `${fDoc.activeElement === ttX2}|${ttX2.value}|${ttX2.dataset.dirty}|${ttY2.value}`, 'true|0.30|1|0.10');
  // The Beosonic pad of the window drawn anew shows the primary's values, not the 0,0 its new canvas starts with. Here each dot drawn
  // is recorded, and the page is in light mode.
  const padWas = g.drawPadOn, mediaWas = g.matchMedia, stateWas = prim.state, padDots = []; g.drawPadOn = (cv, x, y) => padDots.push(`${x},${y}`); g.matchMedia = () => ({ matches: false });
  prim.state = { soundSettings: { toneTouch: { x: 0.4, y: -0.2 } } }; pair.tick = 1; pairTick(); drainMicrotasks(); buildPairPanel(prim, null, true, true); pair.tick = 1; pairTick(); drainMicrotasks();
  g.drawPadOn = padWas; g.matchMedia = mediaWas; prim.state = stateWas;
  expect('the Beosonic pad of the stereo pair window drawn anew shows the primary\'s values', padDots.join(' '), '0.4,-0.2 0,0 0.4,-0.2');
  const typedNow = () => $$('[data-ptt]', fPairBody).map(i => i.value + (i.dataset.dirty ?? '')).join();   // each Beosonic field's value and dirty mark
  fOut.focus(); buildPairPanel(prim, null, false, false);   // as for a pair drawn again after its window went
  expect('a window drawn again after it went takes none of the Beosonic values typed before, and focus outside it stays where it is',
    `${typedNow()}|${fAt()}`, ',|Reset');
  const ttX3 = $('[data-ptt="x"]', fPairBody); ttX3.value = '0.30'; ttX3.dataset.dirty = '1'; ttX3.focus();   // with the focus in a field, the repaint fills neither
  pair.key = `${hub}|${sat}`; pair.tick = 1; pairTick(); drainMicrotasks();   // the window was drawn with the secondary's card, which has gone since
  expect('an update that draws the window anew for the same primary, as when the secondary\'s card has gone, keeps the focus and the values typed',
    `${fDoc.activeElement === $('[data-ptt="x"]', fPairBody)}|${typedNow()}`, 'true|0.301,');
  pair.key = '192.168.1.99|-'; pair.tick = 1; pairTick(); drainMicrotasks();   // the window was drawn for another primary
  expect('one that draws it for another primary gives the focus to the window\'s title and takes none of the values typed before',
    `${fAt()}|${typedNow()}`, 'pair title|,');
  buildPairPanel(prim, { base: sat }, true, true); $(`[data-open-win="spk:${sat}"]`, fPairBody).focus();   // Open card › of the secondary
  pair.key = `${hub}|${sat}`; pair.tick = 1; pairTick(); drainMicrotasks();   // the secondary's card has gone
  expect('the title also takes the focus when the control that had it is not drawn again, as the secondary\'s Open card › after its card went',
    fAt(), 'pair title');
  prim.modes = [{ id: 1, name: 'Optimal', role: 'standalone' }, { id: 2, name: 'Social', role: 'standalone' }]; prim.active = 1; paintPairModes(prim, fPair);
  const chipWas = $('[data-pm="2"]', fPairBody); chipWas.focus(); buildPairPanel(prim, null, true, true);
  const chipNow = fDoc.activeElement;
  expect('and so does a mode chip', `${chipNow !== chipWas}|${chipNow.getAttribute('data-pm')}`, 'true|2');
  prim.active = 2; pair.tick = 1; pairTick(); drainMicrotasks();   // an update of the window, as after the chip's read-back
  expect('a mode chip chosen with a key keeps the focus when its mode becomes active, and the mark moves in place', `${fDoc.activeElement === chipNow}|${$$('[data-pm]', fPairBody).map(b => b.getAttribute('aria-pressed'))}`, 'true|false,true');
  prim.modes[1].name = 'Party'; pair.tick = 1; pairTick(); drainMicrotasks();   // and one after the mode was renamed
  expect('a renamed mode is drawn anew, and its chip gets the focus back', `${fDoc.activeElement !== chipNow}|${fDoc.activeElement.getAttribute('data-pm')}|${$('[data-f="modes"]', fPairBody).html.includes('>Party</button>')}`, 'true|2|true');
  const unpairBtn = $('[data-pa="unpair"]', fPairBody); unpairBtn.focus();
  replies['speakerlink/association'] = { type: 'standalone' }; pair.tick = 0; pairTick(); drainMicrotasks();   // an update that reads the association
  expect('an update that finds the pair dissolved draws nothing, so the window keeps its sides and its focus', `${pair.sides}|${fDoc.activeElement === unpairBtn}`, 'right|true');
  pairTick(); drainMicrotasks();
  expect('the next update hides the window and gives the focus to the title of the former primary\'s card', `${fPair.dataset.present}|${fAt()}`, '0|card title');
  fOut.focus(); fPair.dataset.present = '1'; pairTick(); drainMicrotasks();
  expect('focus outside the window stays where it is when the window goes', `${fPair.dataset.present}|${fAt()}`, '0|Reset');
  const fAway = sp => { fDoc.activeElement = unpairBtn; focusAway(sp); return fAt(); };   // as from Unpair in the window that went
  fCard.dataset.state = 'closed'; dockRender(); const toChip = fAway(prim);
  fWins.splice(fWins.indexOf(fCard), 1); delete fIds[`.win[data-win="spk:${hub}"]`]; dockRender(); const toSetup = fAway(prim);   // the card forgotten
  fSetup.dataset.state = 'closed'; dockRender();
  expect('the focus goes to the card\'s chip while the card is hidden, with no card to Setup\'s title, and to Setup\'s chip while Setup is hidden',
    [toChip, toSetup, fAway(prim)].join(), `chip spk:${hub},Setup title,chip setup`);
  g.document = realDoc; g.CSS = cssWas; replies['speakerlink/association'] = swapped;
  for (const base of [hub, sat]) speakers.delete(base);
  // pair.js: in a swapped pair the primary plays right. While its association is not known, Say “Left” and Say “Right” go by the side
  // the window shows the primary on.
  const lead = { assoc: null }, other = {};
  expect('Say “Left” goes to the secondary', testTargets('left', lead, other, 'right')[0], other);
  expect('Say “Right” goes to the primary', testTargets('right', lead, other, 'right')[0], lead);
  expect('Say “Left” goes to a primary the window shows on the left', testTargets('left', lead, other, 'left')[0], lead);
  lead.assoc = { primary: { channel: 'left' } };
  expect('the association decides once it is known', testTargets('left', lead, other, 'right')[0], lead);
  const both = testTargets('both', lead, other, 'right');
  expect('Say “A” on both goes to both', both.length === 2 && both[0] === lead && both[1] === other, true);
  // wizard.js: opened while speakers are still being checked or loaded, as after Reset, the first step counts them apart. A speaker
  // that does not answer is not counted.
  const wizBody = { innerHTML: '' };
  g.document = { querySelector: sel => sel === '#wizbody' ? wizBody : inert(), querySelectorAll: () => [] };
  const solo = ip => card(ip, { ip, via: null, assoc: { type: 'standalone' } });
  const ready = solo('192.168.1.70'), checking = solo('192.168.1.71'), loading = solo('192.168.1.72'), silent = solo('192.168.1.73');
  Object.assign(checking, { online: null, loaded: false }); Object.assign(loading, { loaded: false }); Object.assign(silent, { online: false, loaded: false });
  for (const sp of [ready, checking, loading, silent]) speakers.set(sp.base, sp);
  const step1 = () => { wiz.step = 1; renderWizStep(); return /<p>(.*?)<\/p>/.exec(wizBody.innerHTML)?.[1]; };
  const needs = 'Pairing needs two speakers that are switched on and not paired. Found: 1.';
  expect('the wizard counts the speakers still being checked or loaded', step1(), `${needs} Still being checked or loaded: 2. Open Pair speakers… again in a few seconds.`);
  checking.online = loading.online = false;
  expect('and none once they do not answer', step1(), needs);
  for (const sp of [ready, checking, loading, silent]) speakers.delete(sp.base);
  // wizard.js: with a pair loaded and fewer than two speakers found not paired, the first step offers to unpair the pair. It counts the
  // other LAN cards still being checked or loaded when, with those found not paired, they make two or more. A LAN card with the
  // secondary's serial number is one of the pair's.
  const duo = card('192.168.1.74', { ip: '192.168.1.74', via: null, serial: '11111111', assoc: { type: 'stereo', secondary: { serialNumber: '22222222' } } });
  const lanTwin = Object.assign(solo('192.168.1.75'), { serial: '22222222', online: null, loaded: false });   // being checked
  const lone = solo('192.168.1.76'), unsure = Object.assign(solo('192.168.1.77'), { online: null, loaded: false });
  for (const sp of [duo, lanTwin, lone, unsure]) speakers.set(sp.base, sp);
  const offer = () => { wiz.step = 1; renderWizStep(); return [...wizBody.innerHTML.matchAll(/<p class="sub">(.*?)<\/p>/g)].map(m => m[1]).join(' | '); };
  const unpairNow = 'Click Unpair. The wizard continues on its own when both speakers are back.';
  expect('the offer to unpair counts the other speakers still being checked or loaded', offer(),
    `${unpairNow} | Still being checked or loaded: 1. To pair other speakers instead, open Pair speakers… again in a few seconds.`);
  lone.online = false;
  expect('but not when, with those found not paired, they are fewer than two', offer(), unpairNow);
  Object.assign(lanTwin, { online: true, loaded: true });   // the secondary never left the home Wi-Fi
  expect('the secondary\'s own LAN card is not counted as a speaker found not paired', offer(), unpairNow);
  for (const sp of [duo, lanTwin, lone, unsure]) speakers.delete(sp.base);
  // A running pairing that is cancelled or fails removes Cancel, and Pair now too after a failed join, without drawing the step again.
  // When Cancel has the focus, as after a key press on it, the dialog body takes it first; focus anywhere else stays. Here a pairing is
  // cancelled at its first read, and pairFailed is called as after a failed join.
  const wizDoc = { activeElement: null, body: { id: 'body' } }, wizIds = {};   // a stand-in document, and the elements of the step on screen by selector
  const wizEl = id => { const e = { id, className: '', style: {}, kids: [], attrs: {}, parentElement: { querySelectorAll: () => [] }, focus: () => { wizDoc.activeElement = e; },
    getAttribute: n => e.attrs[n] ?? null, setAttribute: (n, v) => { e.attrs[n] = String(v); }, removeAttribute: n => { delete e.attrs[n]; },
    get disabled() { return !!e.off; }, set disabled(v) { e.off = v; if (v && wizDoc.activeElement === e) wizDoc.activeElement = wizDoc.body; },   // a control disabled with the focus on it leaves the focus to the page
    appendChild: d => { e.kids.push(d); }, append: (...d) => { e.kids.push(...d); }, querySelectorAll: sel => e.kids.filter(d => '.' + d.className === sel),
    after: (...d) => { for (const n of d) if (n.id) wizIds['#' + n.id] = n; },
    remove: () => { if (wizDoc.activeElement === e) wizDoc.activeElement = wizDoc.body; delete wizIds['#' + e.id]; } };   // as in a browser, the focus of a removed element falls to the page
    if (id) wizIds['#' + id] = e; return e; };
  const wizProg = wizEl('wprog'); wizEl('wizbody'); wizEl('wgo');
  g.document = Object.assign(wizDoc, { querySelector: sel => wizIds[sel] ?? (sel === '#wcancel' ? null : inert()), querySelectorAll: () => [],   // no Cancel until a pairing adds it
    createElement: () => wizEl(), contains: n => n === wizProg });
  const pairL = solo('192.168.1.90'), pairR = solo('192.168.1.91');
  wizDoc.activeElement = wizIds['#wgo']; hold = () => true; runPairing(pairL, pairR); drainMicrotasks();   // Pair now pressed with a key; the pairing waits for its first read
  expect('Pair now pressed with a key keeps the focus while the pairing runs, marked unavailable', `${wizDoc.activeElement?.id}|${wizIds['#wgo'].getAttribute('aria-disabled')}`, 'wgo|true');
  wizDoc.activeElement = wizIds['#wcancel']; wizIds['#wcancel'].onclick(); hold = () => false; drainMicrotasks();
  expect('Cancel pressed with a key in a running pairing leaves the focus in the dialog', wizDoc.activeElement?.id, 'wizbody');
  expect('and Pair now is a plain button again', `${wizIds['#wgo'].disabled}|${wizIds['#wgo'].getAttribute('aria-disabled')}`, 'false|null');
  wizDoc.activeElement = wizEl('wcancel'); pairFailed(pairL, pairR, wizProg); drainMicrotasks();
  expect('and so does a failed join, which removes Cancel and Pair now', `${wizDoc.activeElement?.id}|${'#wcancel' in wizIds}|${'#wgo' in wizIds}`, 'wizbody|false|false');
  const headerReset = Object.assign(wizEl(), { id: 'reset' }); wizDoc.activeElement = headerReset; pairFailed(pairL, pairR, wizProg); drainMicrotasks();   // as on Reset in the page header
  expect('but focus outside the step stays where it is', wizDoc.activeElement?.id, 'reset');
  // Unpair in the first step, and Undo and try again after a failed join, pressed with a key keep the focus while the unpair runs,
  // marked unavailable, and take no second press. A failed unpair makes Unpair a plain button again. Each unpair waits for the check.
  let unpairsAsked = 0, endUnpair = null;
  const waitUnpair = () => { unpairsAsked++; return new Promise(r => { endUnpair = r; }); };
  const wizUnpair = wizEl('wunpair'); wizUnpair.focus(); unpairThenContinue(Object.assign(solo('192.168.1.92'), { unpair: waitUnpair }), '', 'the other speaker'); drainMicrotasks();
  const wizUnpairHeld = `${wizDoc.activeElement?.id}|${wizUnpair.getAttribute('aria-disabled')}`; endUnpair(false); drainMicrotasks();
  expect('Unpair pressed with a key keeps the focus while the unpair runs, marked unavailable, and is a plain button again when it fails',
    `${wizUnpairHeld}|${wizDoc.activeElement?.id}|${wizUnpair.disabled}|${wizUnpair.getAttribute('aria-disabled')}`, 'wunpair|true|wunpair|false|null');
  const undoRow = [], afterWas = wizProg.after; wizProg.after = (...d) => { undoRow.push(...d); };   // pairFailed puts its note and buttons after the progress list
  pairL.unpair = waitUnpair; pairFailed(pairL, pairR, wizProg); drainMicrotasks(); wizProg.after = afterWas;
  const undo = undoRow[1].kids[0]; undo.focus(); undo.onclick(); undo.onclick();
  expect('so does Undo and try again, which takes no second press', `${wizDoc.activeElement === undo}|${undo.getAttribute('aria-disabled')}|${unpairsAsked}`, 'true|true|2');
  endUnpair(false); drainMicrotasks(); delete pairL.unpair;
  // After a Reset during the unpair, Unpair stays unavailable, as the wizard says to open it again: a press on it sends nothing.
  const wizStuck = Object.assign(solo('192.168.1.93'), { unpair: waitUnpair });
  wizUnpair.focus(); unpairThenContinue(wizStuck, '', 'the other speaker'); drainMicrotasks(); wiz.abort = true; endUnpair(true); drainMicrotasks();
  unpairThenContinue(wizStuck, '', 'the other speaker'); drainMicrotasks();
  expect('after a Reset during the unpair, a press on Unpair sends nothing', `${wizDoc.activeElement?.id}|${wizUnpair.getAttribute('aria-disabled')}|${unpairsAsked}`, 'wunpair|true|3');
  endUnpair(false); drainMicrotasks(); wiz.abort = false;
  g.document = realDoc;
  // wizard.js and core.js: closing the wizard gives the focus back to the control that opened it, as after a key press on it. When
  // that control is gone or hidden by then, the first of these that can take the focus takes it: the notice's Pair speakers…, the one
  // in Setup, Setup's title and Setup's chip. A wizard opened with a click moves no focus as it closes. Here an element takes the focus
  // while it is on screen, and the focus starts on the wizard's Done.
  const shut = { activeElement: null, body: { name: 'page', focus() {} } }, onScreen = new Set(), openerWas = wiz.opener;
  const focusable = name => { const e = { name, focus: () => { if (onScreen.has(e)) shut.activeElement = e; } }; return e; };
  const [opener, noticeGo, setupPair, setupTitle, setupChip, wizDone] = ['opener', 'notice', 'Setup', 'title', 'chip', 'Done'].map(focusable);
  const shutIds = { '#wiz': { classList: { remove() {} } }, '#bannerbody [data-b="go"]': noticeGo, '#pairbtn': setupPair, '#w-setup .win-title': setupTitle, '#dock [data-dock="setup"]': setupChip };
  g.document = Object.assign(shut, { querySelector: sel => shutIds[sel] ?? null, querySelectorAll: () => [] });
  const closedTo = (shown, from = opener) => { onScreen.clear(); for (const e of [wizDone, ...shown]) onScreen.add(e); shut.activeElement = wizDone; wiz.opener = from; closeWizard(); return shut.activeElement.name; };
  expect('closing the wizard gives the focus to its opener, or else to the first of the others that can take it, and moves none after a click',
    [[opener, noticeGo, setupPair, setupTitle, setupChip], [noticeGo, setupPair, setupTitle, setupChip], [setupPair, setupTitle, setupChip], [setupTitle, setupChip], [setupChip]].map(on => closedTo(on))
      .concat(closedTo([opener, setupPair], shut.body)).join('|'), 'opener|notice|Setup|title|chip|Done');
  wiz.opener = openerWas; g.document = realDoc;
  // pair.js and core.js: Reset withdraws the pairing notice until the speakers are loaded again. The notice keeps its kind meanwhile, so
  // one the user hid stays hidden when it comes back.
  const realCSS = g.CSS, banner = { dataset: { state: 'open' }, classList: { toggle() {} }, querySelector: () => inert(), querySelectorAll: () => [] };
  g.CSS = { escape: String };
  const bannerDoc = { querySelector: sel => sel === '#banner' || sel === '.win[data-win="banner"]' ? banner : inert(), querySelectorAll: () => [] };
  g.document = new Proxy(bannerDoc, { get: (o, k) => k in o ? o[k] : inert() });   // Reset also writes to the log
  const spA = solo('192.168.1.80'), spB = solo('192.168.1.81');
  for (const sp of [spA, spB]) speakers.set(sp.base, sp);
  suggestPairing(); banner.dataset.state = 'closed';   // Not now
  resetAll(); drainMicrotasks();
  const withdrawn = banner.dataset.present;
  spA.loaded = true; suggestPairing(); spB.loaded = true; suggestPairing();   // the loads end one at a time
  expect('Reset withdraws the pairing notice, and one the user hid stays hidden', `${withdrawn}|${banner.dataset.present}|${banner.dataset.state}`, '0|1|closed');
  // So do a speaker's outage and a load that did not read its association. The notice keeps its kind, so one the user hid stays hidden
  // once the speaker is loaded again.
  const gone = [{ online: false, assoc: null }, { assoc: null }].map(lost => { const kept = spA.assoc;
    Object.assign(spA, lost); suggestPairing(); const out = banner.dataset.present;
    Object.assign(spA, { online: true, assoc: kept }); suggestPairing(); return `${out}|${banner.dataset.present}|${banner.dataset.state}`; });
  expect('so do an outage and an association that was not read, and one the user hid stays hidden', gone.join(), '0|1|closed,0|1|closed');
  for (const sp of [spA, spB]) speakers.delete(sp.base);
  g.document = realDoc; g.CSS = realCSS;
  // pair.js: a button of the pairing notice that has the focus keeps it when the notice is drawn anew, and the focus goes to something
  // shown when the notice goes: after Not now, or withdrawn. The notice's stand-in joins fDoc, the stand-in document of the stereo pair
  // window's checks, with Setup minimised and no stereo pair window; three standalone speakers come and go, and one is found paired.
  const nWin = fEl('section', { class: 'win', 'data-win': 'banner', 'data-state': 'open', 'data-present': '0' }), nBody = fEl('div', { id: 'bannerbody' }, nWin);
  const nTitle = Object.assign(fEl('button', { class: 'win-title' }, nWin), { label: 'notice title' });
  Object.assign(fIds, { '#banner': nWin, '#bannerbody': nBody, '.win[data-win="banner"]': nWin }); fWins.splice(0, fWins.length, nWin, fSetup); fSetup.dataset.state = 'min';
  g.document = fView; g.CSS = { escape: String }; dockRender();
  const solos = ['192.168.1.84', '192.168.1.85', '192.168.1.86'].map(solo), primWas = pair.primary; pair.primary = null;
  speakers.set(solos[0].base, solos[0]); speakers.set(solos[1].base, solos[1]); suggestPairing(); const goWas = $('[data-b="go"]', nBody); goWas.focus();
  speakers.set(solos[2].base, solos[2]); suggestPairing();   // a third speaker: the notice is drawn anew
  expect('a button of the pairing notice that has the focus keeps it when the notice is drawn anew', `${fDoc.activeElement !== goWas}|${fDoc.activeElement.getAttribute('data-b')}`, 'true|go');
  solos[0].assoc = { type: 'stereo', primary: { channel: 'left' }, secondary: { channel: 'right', serialNumber: '33333333' } }; suggestPairing();   // a pair: the other kind of notice
  expect('in a notice of the other kind, which has not that button, the title takes the focus', fAt(), 'notice title');
  for (const sp of solos) sp.online = false; suggestPairing(); const toSetupTitle = fAt();   // none answers: the notice is withdrawn
  for (const sp of solos) sp.online = true; suggestPairing(); fOut.focus(); for (const sp of solos) sp.online = false; suggestPairing();
  expect('a notice withdrawn with the focus in it gives the focus to Setup\'s title, and focus elsewhere stays where it is', `${toSetupTitle}|${fAt()}`, 'Setup title|Reset');
  solos[0].assoc = { type: 'standalone' }; for (const sp of solos) sp.online = true; suggestPairing(); const noBtn = $('[data-b="no"]', nBody); noBtn.focus(); noBtn.onclick();
  expect('Not now gives the focus to the notice\'s chip in the Hidden strip, as its × does', fAt(), 'chip banner');
  for (const sp of solos) speakers.delete(sp.base);
  pair.primary = primWas; g.document = realDoc; g.CSS = realCSS;
  // windows.js: the dock's chips are drawn anew whenever a window changes state, and Show all hides the dock with its own button. A
  // chip that had the focus, as after Hide pressed with a key, gives it to the new chip of its window while that window stays hidden.
  // Show all pressed with a key gives it to the first window that came back, revealed as from its chip, or while the pairing wizard
  // makes the windows inert to the Layout menu's button. Closing the Layout menu hides its items: an item that had the focus gives it
  // to the menu's own button after its action, and on Esc. Focus anywhere else stays where it is. The click handlers of Show all and
  // of the menu's items are added while the scripts load, out of reach here, so the check calls showAll, and closeLayout as the items'
  // handler calls it; Esc goes through the handler that winInit() adds. Here the windows, the dock and the menu are stand-ins: an
  // element takes the focus while it is shown, a window's Minimise button only while the windows are not inert, and Show all or a
  // menu item hidden, or a chip drawn anew, with the focus on it leaves the focus to the page; a window hidden with the focus in it
  // keeps it. A window's title, like its Minimise button, takes the focus only while the window is shown and not inert, and scrolls the
  // page to itself unless told not to. The first window is a LAN card hidden as the twin of a secondary's card.
  const layDoc = { activeElement: null, body: { name: 'page' } }, layWins = {}, layChips = [], elsewhere = { name: 'Reset' }, layDock = { hidden: true };
  let layInert = false;   // true while the windows are inert, as with the pairing wizard open
  const layWin = (id, state, twin = false) => { const w = { dataset: { win: id, state }, classList: { contains: c => c === 'twin' && twin, add() {}, remove() {} }, offsetWidth: 1,
      scrollIntoView: () => { w.scrolled = true; }, querySelector: sel => sel === '.wb[data-w="min"]' ? w.min : sel === '.win-title' ? w.title : null };
    const shown = () => w.dataset.state !== 'closed' && w.dataset.present !== '0' && !twin && !layInert;
    w.min = { name: id + ' Minimise', setAttribute() {}, focus: () => { if (shown()) layDoc.activeElement = w.min; } };
    w.title = { name: id + ' title', textContent: id, setAttribute() {}, focus: o => { if (shown()) { layDoc.activeElement = w.title; w.jumped = !o?.preventScroll; } } }; layWins[id] = w; };
  const layBox = { set innerHTML(html) { if (layChips.includes(layDoc.activeElement)) layDoc.activeElement = layDoc.body;
    layChips.splice(0, layChips.length, ...[...html.matchAll(/data-dock="([^"]*)"/g)].map(([, id]) => { const c = { name: 'chip ' + id, dataset: { dock: id },
      querySelector: () => ({ textContent: '', className: '' }), focus: () => { if (layChips.includes(c)) layDoc.activeElement = c; } }; return c; })); } };
  const layAll = { name: 'Show all', shown: false, get hidden() { return !this.shown; }, set hidden(v) { this.shown = !v; if (v && layDoc.activeElement === this) layDoc.activeElement = layDoc.body; },
    focus() { if (this.shown) layDoc.activeElement = this; } };
  const laySummary = { name: 'Layout', focus: () => { layDoc.activeElement = laySummary; } }, layItem = { name: 'Minimise all', focus: () => { if (layMenu.open) layDoc.activeElement = layItem; } };
  const layMenu = { isOpen: false, get open() { return this.isOpen; }, set open(v) { this.isOpen = v; if (!v && layDoc.activeElement === layItem) layDoc.activeElement = layDoc.body; },
    contains: n => n === laySummary || n === layItem, querySelector: sel => sel === 'summary' ? laySummary : null };
  const laySetup = { name: 'Setup title', focus: () => { if (!layInert) layDoc.activeElement = laySetup; } };
  const layIds = { '#layout': layMenu, '#dock': layDock, '#dockall': layAll, '#dockchips': layBox, '#wiz': { classList: { contains: () => false } }, '#w-setup .win-title': laySetup };
  let layEsc = null;   // the Esc handler winInit() adds; all else it changes is inert
  g.document = new Proxy({ addEventListener: (type, f) => { if (type === 'keydown') layEsc = f; } }, { get: (o, k) => k in o ? o[k] : inert() }); winInit();
  g.CSS = { escape: String };
  g.document = Object.assign(layDoc, { querySelector: sel => { const id = sel.split('"')[1];   // a window or a chip by the id in its selector
      return (sel.startsWith('.win[data-win=') ? layWins[id] : sel.startsWith('#dock [data-dock=') ? layChips.find(c => c.dataset.dock === id) : layIds[sel]) ?? null; },
    querySelectorAll: sel => sel === '#dock .dchip' ? [...layChips] : sel === '.win[data-win]' ? Object.values(layWins) : sel === '.win[data-state="closed"]' ? Object.values(layWins).filter(w => w.dataset.state === 'closed') : [] });
  layWin('lan', 'closed', true); layWin('alpha', 'closed'); layWin('beta', 'closed'); layWin('delta', 'open');
  dockRender(); layChips.find(c => c.dataset.dock === 'beta').focus(); setWin('delta', 'closed');
  expect('a chip drawn anew while its window stays hidden keeps the focus', `${layDoc.activeElement.name}|${layChips.includes(layDoc.activeElement)}`, 'chip beta|true');
  layAll.focus(); showAll();
  expect('Show all pressed with a key gives the focus to the first window back, revealed as from its chip', `${layDoc.activeElement.name}|${!!layWins.alpha.scrolled}`, 'alpha Minimise|true');
  for (const w of Object.values(layWins)) { w.dataset.state = 'closed'; w.scrolled = false; }
  dockRender(); layDoc.activeElement = elsewhere; showAll();
  expect('and Show all clicked moves no focus and reveals no window', `${layDoc.activeElement.name}|${Object.values(layWins).some(w => w.scrolled)}`, 'Reset|false');
  for (const w of Object.values(layWins)) w.dataset.state = 'closed';
  dockRender(); layAll.focus(); layInert = true; showAll(); layInert = false;   // as while the pairing wizard is open
  expect('Show all pressed with a key while the windows are inert, as with the pairing wizard open, gives the focus to the Layout menu\'s button',
    layDoc.activeElement.name, 'Layout');
  const laid = close => { layMenu.open = true; layItem.focus(); close(); return layDoc.activeElement.name; };
  expect('a Layout item that had the focus gives it to the menu\'s own button after its action, and on Esc',
    [laid(() => closeLayout('collapse')), laid(() => layEsc({ key: 'Escape' }))].join('|'), 'Layout|Layout');
  layMenu.open = true; layDoc.activeElement = elsewhere; closeLayout('expand');
  expect('focus outside the menu stays where it is as the menu closes', `${layDoc.activeElement.name}|${layMenu.open}`, 'Reset|false');
  // A chip that goes with the focus on it, as when its window comes back or goes on its own, gives the focus to that window's title, or
  // else to the nearest chip left, after it first, or else to Setup's title, or while the windows are inert to the Layout menu's
  // button. A chip pressed with a key gives it to its window's Minimise button, or while the pairing wizard makes the windows inert to
  // the Layout menu's button; the window's title does not take it on the way and scroll the page ahead of the reveal. The chips' click
  // handler is added while the scripts load, so the check calls openFromDock as that handler does.
  layWin('epsilon', 'closed'); for (const w of Object.values(layWins)) w.dataset.state = 'closed'; dockRender();   // chips: alpha, beta, delta, epsilon
  const chipGoes = (id, change) => { layChips.find(c => c.dataset.dock === id).focus(); change(layWins[id]); return layDoc.activeElement.name; };
  const withdraw = w => { w.dataset.present = '0'; dockRender(); };   // as the pairing notice or the stereo pair window withdrawn
  const inertly = f => w => { layInert = true; f(w); layInert = false; };
  expect('a chip that goes with the focus on it gives the focus to its window come back, or else to the nearest chip left, or else to Setup\'s title, or else to the Layout menu\'s button',
    [chipGoes('beta', () => { UI.del('beta'); setWin('beta', 'open', { user:false }); }), chipGoes('delta', withdraw), chipGoes('epsilon', withdraw), chipGoes('alpha', withdraw),
      (delete layWins.alpha.dataset.present, dockRender(), chipGoes('alpha', inertly(withdraw)))].join('|'),
    'beta title|chip epsilon|chip alpha|Setup title|Layout');
  for (const w of Object.values(layWins)) { delete w.dataset.present; w.dataset.state = 'closed'; w.scrolled = false; w.jumped = false; }
  dockRender();
  const pressed = (id, wizOpen) => { const c = layChips.find(c => c.dataset.dock === id); c.focus(); layInert = wizOpen; openFromDock(c); layInert = false; const w = layWins[id]; return `${layDoc.activeElement.name}|${!!w.scrolled}|${!!w.jumped}`; };
  expect('a chip pressed with a key reveals its window with the focus on its Minimise button, or while the windows are inert gives the focus to the Layout menu\'s button, and its window\'s title does not jump the page there first',
    [pressed('alpha', false), pressed('beta', true)].join(' / '), 'alpha Minimise|true|false / Layout|true|false');
  for (const id of Object.keys(layWins)) UI.del(id);
  g.CSS = realCSS; g.document = realDoc;
  // speaker.js: a load past its first read, a refetch, a check and a write's read-back wait for their reads while the speaker goes to
  // standby and the event that says so arrives. Then the reads of the state are answered with the speaker on, and the others fail. The
  // stand-in's own load() does nothing, so the real one is called.
  const late = solo('192.168.1.90'); late.discoverSecondaries = () => { late.ended = (late.ended || 0) + 1; };   // load() and refetch() call it after takeState()
  speakers.set(late.base, late); replies.state = { powerState: { value: 'on' } };
  hold = (b, p) => b === late.base && p !== 'beolink/self'; Speaker.prototype.load.call(late); drainMicrotasks(); late.refetch(); late.check(); late.readState(st => late.readBack = st);
  late.onEvent('WebSocketEventPowerState', { value: 'standby' });
  hold = () => false; for (const r of held.filter(h => h.base === late.base)) r.path === 'state' ? r.reply() : r.fail(new Error('refused')); drainMicrotasks();
  expect('the state an event brings while a load, a refetch, a check and a read-back wait outlasts their older readings', late.state?.powerState?.value, 'standby');
  expect('and the load and the refetch still run to their end', late.ended, 2);
  expect('a read-back that the card does not store still gives the state it read', late.readBack?.powerState?.value, 'on');
  late.check(); drainMicrotasks();
  expect('a check asked for after the event stores the state it reads', late.state?.powerState?.value, 'on');
  // A refetch whose reads fail keeps the card's own values, not the older ones its last load read: also the association that a failed
  // check cleared while the refetch waited.
  const quiet = solo('192.168.1.91');
  Object.assign(quiet, { state: { powerState: { value: 'standby' } }, modes: [{ id: 2 }], active: 2,
    d: { state: { powerState: { value: 'on' } }, 'sound/listening-modes': [], 'sound/listening-modes/active': { id: 1 }, 'speakerlink/association': { type: 'standalone' } } });   // d: what the last load read
  speakers.set(quiet.base, quiet); hold = b => b === quiet.base; quiet.refetch();
  Object.assign(quiet, { online: false, assoc: null });   // what a failed check does
  hold = () => false; for (const r of held.filter(h => h.base === quiet.base)) r.fail(new Error('refused')); drainMicrotasks();
  expect('a refetch whose reads fail keeps the card\'s state, modes, active mode and association', `${quiet.state?.powerState?.value}|${quiet.modes[0]?.id}|${quiet.active}|${quiet.assoc}`, 'standby|2|2|null');
  for (const sp of [late, quiet]) speakers.delete(sp.base);
  delete replies.state;
  // speaker.js: a load, a refetch and readActive(), which the mode chips' read-backs call, wait for their reads. Meanwhile the speaker
  // reports a new active listening mode, and readModes(), which the read-backs of the list call, asked after them, brings a new list.
  // Then their own reads of the mode and the list are answered with those from before, and the others fail. None of them replaces the
  // newer mode or list, and readActive() still gives the mode it read. The read-backs themselves are not reached: they come after a
  // wait, and no timer fires here.
  const switcher = solo('192.168.1.96'), answerOld = () => { replies['sound/listening-modes'] = [{ id: 1, name: 'before' }]; hold = () => false;
    for (const r of held.filter(h => h.base === switcher.base)) r.path.startsWith('sound/listening-modes') ? r.reply() : r.fail(new Error('refused')); drainMicrotasks(); };
  speakers.set(switcher.base, switcher); replies['sound/listening-modes/active'] = { id: 1 };
  hold = (b, p) => b === switcher.base && p !== 'beolink/self'; Speaker.prototype.load.call(switcher); drainMicrotasks(); switcher.refetch(); switcher.readActive().then(id => { switcher.readBack = id; }); switcher.readModes();
  switcher.onEvent('WebSocketEventActiveListeningMode', { id: 2 });
  replies['sound/listening-modes'] = [{ id: 2, name: 'after' }]; held.at(-1).reply(); drainMicrotasks();   // the read of readModes()
  answerOld();
  expect('the active mode and the list stored while a load, a refetch and readActive() wait outlast their older readings', `${switcher.active}|${switcher.modes[0]?.name}`, '2|after');
  expect('and readActive() gives the mode it read, which the card does not store', switcher.readBack, 1);
  // pair.js: nor does a load of the secondary's card replace the list that Sync to secondary reads while the load waits. The card above
  // stands in for the secondary, and the primary holds the same list, so the sync ends after that read.
  hold = (b, p) => b === switcher.base && p !== 'beolink/self'; Speaker.prototype.load.call(switcher); drainMicrotasks();
  const reference = solo('192.168.1.94'); replies['sound/listening-modes'] = [{ id: 3, name: 'synced' }];
  syncModes(reference, switcher, () => {}); drainMicrotasks(); held.at(-1).reply(); drainMicrotasks();   // the sync's read of the secondary; the primary's is answered at once
  answerOld();
  expect('nor does a load of the secondary replace the list that Sync to secondary reads while the load waits', switcher.modes[0]?.name, 'synced');
  speakers.delete(switcher.base); delete replies['sound/listening-modes/active']; delete replies['sound/listening-modes'];
  // speaker.js: a load and a refetch wait for their reads while the speaker reports a new software update state. Their reads of
  // softwareupdate, asked before the event, are answered with the state from before, and the others fail. Neither puts it back.
  const updater = Object.assign(solo('192.168.1.97'), { discoverSecondaries() {} });
  speakers.set(updater.base, updater); replies.softwareupdate = { softwareVersion: '1.0', state: { value: 'idle' } };
  hold = (b, p) => b === updater.base && p !== 'beolink/self'; Speaker.prototype.load.call(updater); drainMicrotasks(); updater.refetch();
  updater.onEvent('WebSocketEventSoftwareUpdateState', { value: 'downloading' });
  hold = () => false; for (const r of held.filter(h => h.base === updater.base)) r.path === 'softwareupdate' ? r.reply() : r.fail(new Error('refused')); drainMicrotasks();
  expect('the software update state an event brings while a load and a refetch wait outlasts their older readings', updater.d.softwareupdate?.state?.value, 'downloading');
  speakers.delete(updater.base);
  // speaker.js and pair.js: a load waits for its reads while a refetch, asked after it, finds a newer software version and no pair; the
  // load's reads, answered last, bring what was there before. Then a slow update of the stereo pair window, and then a write's
  // read-back, each asked after another load, find the pair dissolved or automatic update on before that load's reads bring the older
  // readings. The card keeps the newer readings each time.
  const ascWas = replies['speakerlink/association'], pairWas = pair.primary, answer = (from, to, now) => {
    Object.assign(replies, now); hold = () => false; for (const r of held.slice(from, to)) r.reply(); drainMicrotasks(); };
  const before = { softwareupdate: { softwareVersion: '1.0' }, 'speakerlink/association': assoc, 'softwareupdate/settings': { automaticUpdate: false } },
    after = { softwareupdate: { softwareVersion: '2.0' }, 'speakerlink/association': { type: 'standalone' }, 'softwareupdate/settings': { automaticUpdate: true } };
  const newer = Object.assign(solo('192.168.1.98'), { serial: '87654321', discoverSecondaries() {} });   // not the secondary the association names
  const race = ask => { const atLoad = held.length; hold = (b, p) => b === newer.base && p !== 'beolink/self'; Speaker.prototype.load.call(newer); drainMicrotasks();
    const atNext = held.length; ask(); answer(atNext, held.length, after); answer(atLoad, atNext, before); };
  speakers.set(newer.base, newer); race(() => newer.refetch());
  expect('a load that ends after a refetch asked after it keeps the refetch\'s readings', `${newer.d.softwareupdate?.softwareVersion}|${newer.assoc?.type}`, '2.0|standalone');
  newer.assoc = assoc; race(() => { pair.tick = 0; pairTick(); });   // paired again, and found by the window
  expect('nor does one replace the association that a slow update of the window, asked after it, read', newer.assoc?.type, 'standalone');
  race(() => newer.readD('softwareupdate/settings'));
  expect('nor what a write\'s read-back, asked after it, read', newer.d['softwareupdate/settings']?.automaticUpdate, true);
  // An association read-back, as Unpair's or the wizard's, asked before a refetch and answered after it: the card keeps the refetch's.
  newer.assoc = assoc; const atRead = held.length; hold = (b, p) => b === newer.base && p !== 'beolink/self'; let readBack;
  newer.readAssoc().then(x => { readBack = x; }); drainMicrotasks(); const atRefetch1 = held.length; newer.refetch(); drainMicrotasks();
  answer(atRefetch1, held.length, after); answer(atRead, atRefetch1, before);
  expect('nor does an association read-back, answered after a refetch asked after it, bring the older association back',
    `${readBack?.type}|${newer.d['speakerlink/association']?.type}`, 'standalone|standalone');
  speakers.delete(newer.base); pair.primary = pairWas; for (const k of Object.keys(after)) delete replies[k]; replies['speakerlink/association'] = ascWas;
  // A load's read that failed says nothing: a refetch asked before that load and answered after it still brings its reading.
  const lagged = Object.assign(solo('192.168.1.99'), { discoverSecondaries() {} }); speakers.set(lagged.base, lagged);
  hold = (b, p) => b === lagged.base && p !== 'beolink/self'; const atRefetch = held.length; lagged.refetch(); const atLoad2 = held.length;
  Speaker.prototype.load.call(lagged); drainMicrotasks(); hold = () => false; for (const r of held.slice(atLoad2)) r.fail(new Error('refused')); drainMicrotasks();
  replies.softwareupdate = { softwareVersion: '3.0' }; for (const r of held.slice(atRefetch, atLoad2)) r.reply(); drainMicrotasks(); delete replies.softwareupdate;
  expect('a load\'s failed read does not keep out the reading of a refetch asked before that load', lagged.d.softwareupdate?.softwareVersion, '3.0');
  speakers.delete(lagged.base);
  // speaker.js: a card's paint() draws its Beolink peer chips and its Bluetooth list anew when what they list changes. A peer chip
  // pressed with a key keeps the focus when only its joined mark changes, and its next press does what the chip then shows. Its tip is
  // its title, which VoiceOver reads, until the tooltip layer moves it to data-tip on the first hover. A Forget that had the focus
  // gives it to the new Forget of its device, or when that device is gone to the Player tab. Here the boxes and what paint() puts in
  // them are stand-ins: an element takes the focus while it is in the card, and one removed with the focus in it leaves the focus to
  // the page. The card's apply() records what it is asked to send.
  const lists = { activeElement: null, body: { name: 'page' } }, sentTo = [];
  const under = (n, top) => { for (let a = n; a; a = a.up) if (a === top) return true; return false; };
  const node = (tag, more) => { const n = Object.assign({ tag, className: '', textContent: '', dataset: {}, attrs: {}, kids: [], up: null, matches: () => false,
      classList: { toggle: (c, on) => { n.className = [...n.className.split(' ').filter(x => x && x !== c), ...(on ? [c] : [])].join(' '); } },
      setAttribute: (k, v) => { n.attrs[k] = String(v); }, getAttribute: k => n.attrs[k] ?? null, focus: () => { for (let a = n; a; a = a.up) if (a.root) lists.activeElement = n; },
      appendChild: d => { n.kids.push(d); d.up = n; }, append: (...d) => d.forEach(n.appendChild),
      querySelectorAll: sel => { const [t, c] = sel.split('.'), all = x => x.kids.flatMap(k => [k, ...all(k)]); return all(n).filter(k => k.tag === t && (!c || k.className.split(' ').includes(c))); } }, more);
    return n; };
  const box = () => { const b = node('span', { root: true });
    return Object.defineProperties(b, { childElementCount: { get: () => b.kids.length },
      innerHTML: { set: () => { if (under(lists.activeElement, b)) lists.activeElement = lists.body; for (const k of b.kids) k.up = null; b.kids = []; } } }); };
  const peerBox = box(), btBox = box(), modeBox = box(), [playTab, modesTab, beolinkTab] = ['Player', 'Modes', 'Beolink'].map(name => node('button', { root: true, name }));
  const lister = Object.assign(solo('192.168.1.95'), { name: 'Den', paint: Speaker.prototype.paint, apply(o) { sentTo.push(`${o.method} ${o.path}`); return new Promise(() => {}); },
    el: { querySelector: sel => ({ '.peers': peerBox, '.btlist': btBox, '.modes': modeBox, '[data-tab="play"]': playTab, '[data-tab="modes"]': modesTab, '[data-tab="beolink"]': beolinkTab })[sel] ?? inert(), querySelectorAll: () => [] },
    d: { 'beolink/peers': [{ jid: 'p1', friendlyName: 'Kitchen', ipAddress: '192.168.1.96' }, { ipAddress: '192.168.1.97' }], 'beolink/listeners': [] } });
  g.document = new Proxy(Object.assign(lists, { createElement: tag => node(tag), querySelector: sel => sel === '#grid' ? { children: [], contains: () => false, appendChild() {} } : inert(), querySelectorAll: () => [] }),
    { get: (o, k) => k in o ? o[k] : inert() });
  lister.paint(); const kitchen = peerBox.kids[0]; kitchen.focus(); kitchen.onclick();
  lister.d['beolink/listeners'] = [{ jid: 'p1' }]; lister.paint(); kitchen.onclick();
  expect('a peer chip pressed with a key keeps the focus as it shows the speaker joined, its tip changes in its title, and its next press disconnects it',
    [lists.activeElement === kitchen && peerBox.kids[0] === kitchen, kitchen.getAttribute('aria-pressed'), kitchen.textContent, kitchen.title, 'tip' in kitchen.dataset, peerBox.kids[1].textContent, sentTo.join(', ')].join('|'),
    'true|true|● Kitchen|playing together — click to disconnect (192.168.1.96)|false|+ 192.168.1.97|POST beolink/expand/p1, POST beolink/unexpand/p1');
  kitchen.dataset.tip = kitchen.title; delete kitchen.title;   // the pointer hovers the chip: the tooltip layer moves the title to data-tip
  lister.d['beolink/listeners'] = []; lister.paint();   // the speaker has left
  expect('once the pointer has hovered a peer chip, its tip changes in data-tip, which an open tip follows',
    `${kitchen.dataset.tip}|${'title' in kitchen}`, 'add as listener: it will play what this speaker plays (192.168.1.96)|false');
  // A control the card disables while it has the focus keeps it, marked unavailable: Unpair pressed with a key, once the pair is
  // dissolved, Run calibration when the microphone is muted meanwhile, and the room compensation switch when the active mode is not in
  // the list. The paint after the focus has left one disables it. Here a control disabled with the focus on it leaves the focus to the page.
  const offable = name => { const b = node('button', { root: true, name, removeAttribute: k => { delete b.attrs[k]; } }); let off = false;
    Object.defineProperty(b, 'disabled', { get: () => off, set: v => { off = !!v; if (off && lists.activeElement === b) lists.activeElement = lists.body; } }); return b; };
  const cardUnpair = offable('Unpair'), calibrate = offable('Run calibration'), bypass = offable('bypass'), cardEl = lister.el, soloAssoc = lister.assoc;
  bypass.dataset.rcm = 'off'; Object.assign(lister, { modes: [{ id: 1, name: 'Optimal', role: 'standalone', features: {} }], active: 1 });
  lister.el = { ...cardEl, querySelector: sel => ({ '[data-a="unpair"]': cardUnpair, '[data-a="rc-run"]': calibrate })[sel] ?? cardEl.querySelector(sel),
    querySelectorAll: sel => sel === '[data-rcm]' ? [bypass] : cardEl.querySelectorAll(sel) };
  lister.assoc = { type: 'stereo', primary: { channel: 'left' }, secondary: { channel: 'right', serialNumber: '44444444' } }; lister.paint(); cardUnpair.focus();
  lister.assoc = soloAssoc; lister.paint(); const unpairHeld = `${lists.activeElement.name}|${cardUnpair.getAttribute('aria-disabled')}`;   // the pair is dissolved
  calibrate.focus(); lister.d['state/microphones'] = { microphoneState: { value: 'off' } }; lister.paint();   // the microphone is muted
  const calibrateHeld = `${lists.activeElement.name}|${calibrate.getAttribute('aria-disabled')}`;
  bypass.focus(); lister.active = 2; lister.paint(); const bypassHeld = `${lists.activeElement.name}|${bypass.getAttribute('aria-disabled')}`;   // a mode the list lacks
  playTab.focus(); lister.paint();
  expect('a control the card disables while it has the focus keeps it, marked unavailable, and the paint after the focus has left it disables it',
    `${unpairHeld}|${calibrateHeld}|${bypassHeld}|${[cardUnpair, calibrate, bypass].map(b => `${b.disabled}|${b.getAttribute('aria-disabled')}`).join('|')}`,
    'Unpair|true|Run calibration|true|bypass|true|true|null|true|null|true|null');
  Object.assign(lister, { el: cardEl, modes: [], active: undefined }); delete lister.d['state/microphones'];
  // The peer chips and the mode chips are drawn anew when a peer or a mode comes, goes or is renamed. A chip that had the focus gives
  // it to the new chip of its peer or mode; when that one is gone, to the chip now in its place, else the last chip, else the tab
  // that holds them.
  const focusedName = () => { const a = lists.activeElement; return a.up ? a.textContent : a.name; };
  const peer = (jid, friendlyName, n) => ({ jid, friendlyName, ipAddress: '192.168.1.' + n });
  const peersThen = seq => seq.map(l => { lister.d['beolink/peers'] = l; lister.paint(); return focusedName(); });
  lister.d['beolink/peers'] = [peer('p1', 'Kitchen', 96), peer('p2', 'Hall', 97), peer('p3', 'Study', 98)]; lister.paint(); peerBox.kids[1].focus();
  expect('a peer chip that had the focus gives it to the new chip of its peer as peers come, go or change, else to its neighbour or the Beolink tab',
    peersThen([[peer('p0', 'Bath', 95), peer('p1', 'Kitchen', 96), peer('p2', 'Hall', 97), peer('p3', 'Study', 98)],
      [peer('p0', 'Bath', 95), peer('p1', 'Kitchen', 96), peer('p2', 'Hallway', 99), peer('p3', 'Study', 98)],
      [peer('p0', 'Bath', 95), peer('p1', 'Kitchen', 96), peer('p3', 'Study', 98)], [peer('p0', 'Bath', 95), peer('p1', 'Kitchen', 96)], []]).join('|'),
    '+ Hall|+ Hallway|+ Study|+ Kitchen|Beolink');
  const modesThen = seq => seq.map(l => { lister.modes = l; lister.paint(); return focusedName(); });
  lister.modes = [{ id: 1, name: 'Optimal' }, { id: 2, name: 'Social' }, { id: 3, name: 'Speech' }]; lister.paint(); modeBox.kids[1].focus();
  expect('a mode chip that had the focus gives it to the new chip of its mode as modes come, go or are renamed, else to its neighbour or the Modes tab',
    modesThen([[{ id: 1, name: 'Optimal' }, { id: 2, name: 'Party' }, { id: 3, name: 'Speech' }], [{ id: 1, name: 'Optimal' }, { id: 3, name: 'Speech' }], [{ id: 1, name: 'Optimal' }], []]).join('|'),
    'Party (2)|Speech (3)|Optimal (1)|Modes');
  const btDev = (name, n) => ({ name, address: '00:11:22:33:44:0' + n, connected: false }), [laptop, tablet, phone] = [btDev('Laptop', 1), btDev('Tablet', 2), btDev('Phone', 3)];
  const forgetIn = devs => { lister.d['setup/bluetooth/devices'] = { items: devs }; lister.paint(); const a = lists.activeElement; return a.up ? a.up.kids[0].textContent : a.name; };
  forgetIn([laptop, tablet]); btBox.querySelectorAll('button.danger')[0].focus();
  const forgotten = [[phone, laptop, tablet], [phone, tablet]].map(devs => forgetIn(devs)); g.document = realDoc;
  expect('a Forget that had the focus gives it to the new Forget of its device, or when that device is gone to the Player tab',
    forgotten.join('|'), 'Laptop|Player');
  // speaker.js: each load draws a card's presets, scenes and remote menu anew, and its source chips when they change. A chip that had
  // the focus, as after a key press on it, gives it to the new chip of its item, or when that item is gone or disabled now to the tab
  // that holds the list. Focus anywhere else stays where it is. Here the lists and what is drawn in them are stand-ins: an element
  // takes the focus while it is in the card and not disabled, and one removed with the focus in it leaves the focus to the page.
  const chipDoc = { activeElement: null, body: { name: 'page' } };
  const chipEl = (tag, root = false) => { const e = { tag, root, up: null, kids: [], attrs: {}, text: '', className: '', name: '', disabled: false,
      dataset: new Proxy({}, { get: (o, k) => e.attrs[fData(k)], set: (o, k, v) => { e.attrs[fData(k)] = String(v); return true; } }),
      classList: { toggle() {}, contains: () => false }, setAttribute: (k, v) => { e.attrs[k] = String(v); }, getAttribute: k => e.attrs[k] ?? null, hasAttribute: k => k in e.attrs,
      appendChild: d => { e.kids.push(d); d.up = e; return d; }, contains: n => { for (; n; n = n.up) if (n === e) return true; return false; },
      querySelectorAll: sel => { const a = /^\[([\w-]+)\]$/.exec(sel), all = x => x.kids.flatMap(k => [k, ...all(k)]); return sel === '*' ? all(e) : a ? all(e).filter(k => a[1] in k.attrs) : []; },
      focus: () => { let n = e; while (n && !n.root) n = n.up; if (n && !e.disabled) chipDoc.activeElement = e; },
      drop: () => { if (chipDoc.activeElement !== e && e.contains(chipDoc.activeElement)) chipDoc.activeElement = chipDoc.body; for (const k of e.kids) k.up = null; e.kids = []; },
      get childElementCount() { return e.kids.length; }, get textContent() { return e.text; }, set textContent(t) { e.drop(); e.text = String(t); }, set innerHTML(h) { e.drop(); e.text = ''; } };
    return e; };
  const [preBox, sceneBox, menuBox, srcBox] = [0, 1, 2, 3].map(() => chipEl('span', true)), tabOf = { play: Object.assign(chipEl('button', true), { name: 'Player' }), remote: Object.assign(chipEl('button', true), { name: 'Remote' }) };
  const shelf = Object.assign(solo('192.168.1.98'), { name: 'Study', paint: Speaker.prototype.paint,
    el: { querySelector: sel => ({ '.presets': preBox, '.scenes': sceneBox, '.rmenu': menuBox, '.sources': srcBox, '[data-tab="play"]': tabOf.play, '[data-tab="remote"]': tabOf.remote })[sel] ?? inert(), querySelectorAll: () => [] },
    d: { 'setup/presets': { 1: { title: 'Jazz', content: { contentUri: 'radio://jazz' } }, 2: { title: 'News', content: { contentUri: 'radio://news' } } },
      scenes: { s1: { label: 'Morning', actionList: [{ type: 'sourcePreset', presetKey: 'Preset2' }] }, s2: { label: 'Evening', actionList: [] } },
      remote: { r1: { label: 'Radio', actionList: [{ type: 'scene' }] }, r2: { label: 'TV', actionList: [{ type: 'source' }] } },
      'playback/sources': { items: [{ id: 'spotify', name: 'Spotify', isEnabled: true }, { id: 'tidal', name: 'Tidal', isEnabled: true }] } } });
  g.document = new Proxy(Object.assign(chipDoc, { createElement: tag => chipEl(tag), querySelector: sel => sel === '#grid' ? { children: [], contains: () => false, appendChild() {} } : inert(), querySelectorAll: () => [] }),
    { get: (o, k) => k in o ? o[k] : inert() });
  const loaded = () => { shelf.paint(); shelf.paintStatic(); };   // what the end of a load draws
  // The chip drawn with the text given, and where the focus is after a load when it started on from; change() alters what the load read.
  const chip = (box, text) => box.querySelectorAll('*').find(b => b.tag === 'button' && b.textContent === text);
  const afterLoad = (from, change = () => {}) => { chipDoc.activeElement = chipDoc.body; from?.focus(); change(); loaded(); const a = chipDoc.activeElement;
    return a === from && !a.root ? 'the old chip' : a.name || a.textContent; };
  loaded();
  expect('a preset, a scene, a remote menu item and a source chip that had the focus give it to the new chip of their item after a load',
    [afterLoad(chip(preBox, '2 · News')), afterLoad(chip(sceneBox, 'Morning')), afterLoad(chip(menuBox, 'TV')),
      afterLoad(chip(srcBox, 'Tidal'), () => { shelf.d['playback/sources'].items.unshift({ id: 'deezer', name: 'Deezer', isEnabled: true }); })].join('|'), '2 · News|Morning|TV|Tidal');
  expect('or to the tab that holds the list when that item is disabled or gone now, and focus elsewhere stays where it is',
    [afterLoad(chip(preBox, '2 · News'), () => { delete shelf.d['setup/presets'][2].content; }), afterLoad(chip(menuBox, 'TV'), () => { delete shelf.d.remote.r2; }),
      afterLoad(chip(srcBox, 'Tidal'), () => { shelf.d['playback/sources'].items[2].isEnabled = false; }), afterLoad(tabOf.remote)].join('|'), 'Player|Remote|Player|Remote');
  g.document = realDoc;
  // speaker.js, wizard.js and cards.js: Reset is the user's own action. The log has a warning, not an error, for a request of a card's
  // call(), a pairing and a network scan that it cancelled; the test sound of the wizard and the scan say that Reset cancelled them. A
  // stand-in log() keeps each line; a request times out when its controller is aborted with 'timeout', as api()'s own timer does.
  const realLog = g.log, logged = [], asker = solo('192.168.1.90'), playAgain = {}, scanWin = { dataset: {}, querySelector: () => inert(), querySelectorAll: sel => [el(sel)] };
  g.log = (msg, cls = '') => { logged.push(`${cls || '-'} ${msg}`); };
  g.document = new Proxy({ querySelector: sel => sel === '#wagain' ? playAgain : sel === '#w-scan' ? scanWin : sel === '#cidr' ? { value: '' } : sel === '#wsay' || sel === '#scanstat' ? el(sel) : inert() },
    { get: (o, k) => k in o ? o[k] : inert() });
  hold = () => true; asker.call('PUT', 'sound/volume/level', { level: 10 }).catch(() => {}); resetAll(); drainMicrotasks();
  asker.call('GET', 'state').catch(() => {}); for (const c of INFLIGHT) c.abort('timeout'); drainMicrotasks();
  expect('a request that Reset cancelled is a warning in the log, one that timed out an error', logged.filter(l => l.includes(asker.base)).join(' | ').replace(/\d+ s$/, 'N s'),
    'w 192.168.1.90: PUT sound/volume/level cancelled by Reset | e 192.168.1.90: GET state timed out after N s');
  runPairing(solo('192.168.1.91'), solo('192.168.1.92')); resetAll(); drainMicrotasks();
  expect('so is the line of a pairing that Reset stopped', logged.filter(l => l.includes('pairing:')).join(' | '), '- pairing: Checking both speakers… | w pairing: Cancelled. Nothing more is sent.');
  // wizard.js: the test sound of the second step, then the same sent again with Play again, which times out.
  const infoWas = INFO; INFO = { media_base: 'http://192.168.1.2:8790/static' };
  wiz.step = 2; wiz.a = solo('192.168.1.93'); renderWizStep(); resetAll(); drainMicrotasks(); const cancelledSay = shown['#wsay'];
  playAgain.onclick(); for (const c of INFLIGHT) c.abort('timeout'); drainMicrotasks(); INFO = infoWas;
  expect('a test sound that Reset cancelled says so, one that timed out that it failed', `${cancelledSay} | ${shown['#wsay']}`.replace(/\d+ s$/, 'N s'),
    'test sound cancelled by Reset | test sound failed: POST overlay/play timed out after N s');
  // cards.js: a network scan that Reset cancels before the app answers, with the detail of a scan in progress shown, then one that the
  // app answers with an error.
  const apiFetch = g.fetch, scanText = () => ['#scanstat', '[data-f="scan.sum"]', '[data-f="scan.phase"]', '[data-f="scan.detail"]'].map(f => shown[f] || '–').join(' | ');
  g.fetch = (url, o) => url.startsWith('/scan/stream') ? new Promise((_, fail) => { o.signal.onabort = () => fail(o.signal.reason); }) : apiFetch(url, o);
  scanNetwork(); setF(scanWin, 'scan.detail', 'asking 192.168.1.20 who it is'); resetAll(); drainMicrotasks(); const scanSaid = [scanText()];
  g.fetch = () => Promise.resolve({ ok: false, status: 503 }); scanNetwork(); drainMicrotasks(); scanSaid.push(scanText());
  g.fetch = apiFetch; g.document = realDoc; g.log = realLog; hold = () => false;
  expect('a scan that Reset cancelled says so and drops its detail, one that failed says why', scanSaid.join(' / '),
    'scan cancelled by Reset | scan cancelled by Reset | Scan cancelled by Reset | – / scan failed: HTTP 503 | scan failed: HTTP 503 | Scan failed | HTTP 503');
  expect('and the log has a warning for the one, an error for the other', logged.filter(l => l.includes('scan')).join(' | '), 'w scan cancelled by Reset | e scan failed: HTTP 503');
  // cards.js: Scan network pressed with a key keeps the focus while the scan runs, marked unavailable, and takes no second press; Scan
  // again is disabled meanwhile. Both are plain buttons again when the scan ends. A speaker's Add pressed with a key keeps the focus too
  // when it opens no card, as for a speaker added since the scan found it. Here the scan window takes no focus, as when its state is the
  // user's choice and the scan does not reveal it, and a control disabled with the focus on it leaves the focus to the page. The app's
  // stream finds one speaker, then ends when the check says so.
  const scanDoc = { activeElement: null, body: { name: 'page' } }, scansAsked = [], decWas = g.TextDecoder;
  const scanEl = name => { const b = { name, attrs: {}, dataset: {}, style: {}, kids: [], appendChild: d => { b.kids.push(d); }, focus: () => { scanDoc.activeElement = b; },
      getAttribute: k => b.attrs[k] ?? null, setAttribute: (k, v) => { b.attrs[k] = String(v); }, removeAttribute: k => { delete b.attrs[k]; } }; let off = false;
    Object.defineProperty(b, 'disabled', { get: () => off, set: v => { off = !!v; if (off && scanDoc.activeElement === b) scanDoc.activeElement = scanDoc.body; } }); return b; };
  const scanGo = scanEl('Scan network'), scanAgain = scanEl('Scan again'), scanBox = Object.defineProperty(scanEl('results'), 'innerHTML', { set() { scanBox.kids = []; } });
  g.document = new Proxy(Object.assign(scanDoc, { createElement: tag => scanEl(tag),
    querySelector: sel => ({ '#scan': scanGo, '#scanagain': scanAgain, '#scanres': scanBox, '#w-scan': scanWin, '#cidr': { value: '' } })[sel] ?? inert() }), { get: (o, k) => k in o ? o[k] : inert() });
  const found = '192.168.1.110', stream = [JSON.stringify({ ev: 'found', ip: found, name: 'Den', api: 'ok' }) + '\n']; let endStream = null;
  g.fetch = url => { scansAsked.push(url); return Promise.resolve({ ok: true, body: { getReader: () => ({ read: () => stream.length ? Promise.resolve({ value: stream.shift(), done: false }) : new Promise(r => { endStream = r; }) }) } }); };
  g.TextDecoder = function () { this.decode = v => v ?? ''; };
  scanDoc.activeElement = scanGo; scanNetwork(); scanNetwork(); drainMicrotasks();
  const scanBusy = `${scanDoc.activeElement.name}|${scanGo.getAttribute('aria-disabled')}|${scanAgain.disabled}|${scansAsked.length}`;
  const addKey = scanBox.kids[0].kids[0]; speakers.set(found, solo(found)); addKey.focus(); addKey.onclick();
  const addHeld = `${scanDoc.activeElement === addKey}|${addKey.textContent}|${addKey.getAttribute('aria-disabled')}`; speakers.delete(found);
  endStream({ done: true }); drainMicrotasks(); g.fetch = apiFetch; g.document = realDoc; g.TextDecoder = decWas;
  expect('Scan network pressed with a key keeps the focus while the scan runs, marked unavailable, and starts one scan; both buttons are plain again at its end',
    `${scanBusy}|${[scanGo, scanAgain].map(b => `${b.disabled}|${b.getAttribute('aria-disabled')}`).join('|')}`,
    'Scan network|true|true|1|false|null|false|null');
  expect('Add pressed with a key keeps the focus, marked unavailable, when it opens no card', addHeld, 'true|added|true');
  // cards.js: a card removed with the focus in it, as after Forget pressed with a key, gives the focus to the title of the nearest card
  // left that can take it, after it first, or else to Setup's title or its chip. orderCards, which each paint calls, re-appends the
  // cards in a new order where the browser has no moveBefore, and the control that had the focus takes it back. Here the grid, its
  // cards and Setup's title are stand-ins: a control in a card takes the focus while the card is in the grid, and a card removed or
  // re-appended with the focus in it leaves the focus to the page. A card hidden as a twin takes no focus, and one hidden with the focus
  // in it leaves the focus to the page.
  // removeSpeaker draws the pairing notice anew, which asks the control that has the focus for its attributes.
  const gridDoc = { activeElement: null, body: { name: 'page', hasAttribute: () => false } }, setupHead = { name: 'Setup title', hasAttribute: () => false, focus: () => { gridDoc.activeElement = setupHead; } };
  const within = (n, top) => { for (let a = n; a; a = a.up) if (a === top) return true; return false; };
  const gridEl = { children: [], contains: n => within(n, gridEl), appendChild: c => { c.remove(); gridEl.children.push(c); c.up = gridEl; } };
  const cardIn = name => { const c = { name, up: null, twin: false, contains: n => within(n, c), querySelector: sel => sel === '.win-title' ? c.title : null,
      classList: { contains: k => k === 'twin' && c.twin, toggle: (k, on) => { if (k !== 'twin') return; c.twin = on; if (on && within(gridDoc.activeElement, c)) gridDoc.activeElement = gridDoc.body; } },
      remove: () => { if (within(gridDoc.activeElement, c)) gridDoc.activeElement = gridDoc.body; if (c.up) gridEl.children.splice(gridEl.children.indexOf(c), 1); c.up = null; } };
    const part = what => { const p = { name: `${name} ${what}`, up: c, matches: () => false, hasAttribute: () => false, focus: () => { if (within(p, gridEl) && !c.twin) gridDoc.activeElement = p; } }; return p; };
    c.title = part('title'); c.button = part('button'); gridEl.appendChild(c); return c; };
  const gridCard = (ip, name) => { const sp = Object.assign(solo(ip), { name, el: cardIn(name) }); speakers.set(sp.base, sp); return sp; };
  g.document = new Proxy(Object.assign(gridDoc, { querySelector: sel => ({ '#grid': gridEl, '#w-setup .win-title': setupHead })[sel] ?? inert(), querySelectorAll: () => [] }),
    { get: (o, k) => k in o ? o[k] : inert() });
  const [cardA, cardB, cardC, cardD] = ['A', 'B', 'C', 'D'].map((name, k) => gridCard('192.168.1.10' + k, name));
  const forgot = (sp, from) => { from.focus(); removeSpeaker(sp.base); return gridDoc.activeElement.name; };
  expect('a card removed with the focus in it gives the focus to the nearest card left, after it first, or else to Setup\'s title',
    [forgot(cardB, cardB.el.button), forgot(cardD, cardD.el.button), forgot(cardA, setupHead), forgot(cardC, cardC.el.button)].join('|'), 'C title|C title|Setup title|Setup title');
  const kitchenCard = gridCard('192.168.1.104', 'Kitchen'), hallCard = gridCard('192.168.1.105', 'Hall Left');   // a name with its side puts the card first
  hallCard.el.button.focus(); orderCards();
  expect('cards put in a new order by re-appending them give the focus back to the control that had it', `${gridEl.children.map(c => c.name).join(',')}|${gridDoc.activeElement.name}`,
    'Hall Left,Kitchen|Hall Left button');
  // cards.js: a LAN card that no longer answers while its speaker answers as a secondary through a primary is hidden as the twin of that
  // card. Hidden with the focus in it or on its chip in the Hidden strip, it gives the focus to the title of the secondary's card; focus
  // anywhere else stays where it is.
  const lanCard = Object.assign(gridCard('192.168.1.106', 'Bedroom'), { serial: '555', online: false });
  const viaCard = Object.assign(gridCard('192.168.1.107/proxy/555', 'Bedroom via'), { via: '192.168.1.107', serial: '555' });
  const twinIds = { '#grid': gridEl, '#w-setup .win-title': setupHead, '.win[data-win="spk:192.168.1.107/proxy/555"]': viaCard.el };
  g.document = new Proxy(Object.assign(gridDoc, { querySelector: sel => twinIds[sel] ?? inert() }), { get: (o, k) => k in o ? o[k] : inert() }); g.CSS = { escape: String };
  const twinned = from => { lanCard.el.classList.toggle('twin', false); gridDoc.activeElement = from; orderCards(); return `${gridDoc.activeElement.name}|${lanCard.el.classList.contains('twin')}`; };
  expect('a LAN card hidden as a twin with the focus in it or on its chip gives the focus to the title of its speaker\'s card through the primary',
    [twinned(lanCard.el.button), twinned({ name: 'chip', dataset: { dock: 'spk:192.168.1.106' } }), twinned(setupHead)].join(' / '), 'Bedroom via title|true / Bedroom via title|true / Setup title|true');
  // Forgetting the card through the primary shows the direct card again: nothing else would, as an offline card is never painted.
  removeSpeaker(viaCard.base);
  expect('a LAN card hidden as a twin shows again once the card through the primary is forgotten', lanCard.el.classList.contains('twin'), false);
  g.CSS = realCSS; g.document = realDoc; for (const sp of [kitchenCard, hallCard, lanCard]) speakers.delete(sp.base);

  // pair.js: Sync to secondary deletes what the primary's list does not hold, so without that list it plans nothing and asks nothing.
  const refSp = solo('192.168.1.110'), copySp = card('192.168.1.110/proxy/777', { modes: [{ id: 1, name: 'Optimal' }] }), confirmWas = g.confirm, fetchWas = g.fetch;
  let questions = 0; const requests = []; g.confirm = () => { questions++; return true; };
  g.fetch = (url, o) => { requests.push(`${o.method} ${url}`); return fetchWas(url, o); };
  const syncSays = list => { let last = ''; replies['sound/listening-modes'] = list; syncModes(refSp, copySp, (k, cls, text) => { last = `${cls}: ${text}`; }); drainMicrotasks(); return last; };
  expect('a sync without the primary\'s modes changes nothing', [syncSays([]), syncSays({}), questions, requests.filter(r => !r.startsWith('GET')).length].join(' | '),
    'fail: the primary reports no listening modes | fail: the primary returned no mode list | 0 | 0');
  g.confirm = confirmWas; g.fetch = fetchWas; delete replies['sound/listening-modes'];
  expect('nor are the two lists compared then', [modesDiff({ modes: [] }, copySp), modesDiff(copySp, copySp)?.same].join('|'), '|true');
  // speaker.js: a load whose read of the modes fails keeps the list the card holds.
  const keeper = Object.assign(solo('192.168.1.111'), { modes: [{ id: 1, name: 'Optimal' }], discoverSecondaries() {} }); speakers.set(keeper.base, keeper);
  const atKeep = held.length; hold = (b, p) => b === keeper.base && p !== 'beolink/self'; Speaker.prototype.load.call(keeper); drainMicrotasks(); hold = () => false;
  for (const r of held.slice(atKeep)) r.fail(new Error('refused')); drainMicrotasks();
  expect('a load whose read of the listening modes fails keeps the list the card holds', keeper.modes[0]?.name, 'Optimal');
  // The association failed too: the next check asks for it again.
  replies['speakerlink/association'] = { type: 'standalone' }; expect('and has no association', keeper.assoc, null);
  keeper.check(); drainMicrotasks();
  expect('until the next check reads it', keeper.assoc?.type, 'standalone');
  // A load that ends early, as when its first request fails after an outage, is repeated on the next check.
  let loads = 0; const atEarly = held.length; hold = (b, p) => p === 'beolink/self'; Speaker.prototype.load.call(keeper); drainMicrotasks(); hold = () => false;
  held.slice(atEarly).forEach(r => r.fail(new Error('refused'))); drainMicrotasks();
  keeper.load = () => { loads++; keeper.needsLoad = false; }; keeper.check(); drainMicrotasks(); keeper.check(); drainMicrotasks();
  expect('a load that ended early is repeated once', loads, 1);
  // A write that a newer one to the same control supersedes resolves undefined, not false: it did not fail.
  const outcomes = [], atWrite = held.length; hold = b => b === keeper.base; keeper.st = keeper.lastChange = () => {};
  for (const v of [1, 2]) keeper.apply({ key: 'volume', label: 'volume', method: 'PUT', path: 'sound/volume/level', body: { level: v }, expected: v, read: () => v }).then(ok => outcomes.push(String(ok)));
  held.slice(atWrite).forEach(r => r.fail(new Error('refused'))); drainMicrotasks(); hold = () => false;
  expect('a superseded write has no outcome, the newest one has', outcomes.join(), 'undefined,false');
  speakers.delete(keeper.base);

  if (wrong.length) { for (const line of wrong) print('check-web: ' + line); throw new Error(wrong.length + ' of ' + checks + ' checks failed'); }
  print('web/js: ' + checks + ' checks passed');
})();
