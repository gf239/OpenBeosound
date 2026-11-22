// Start-up. Loaded last, after every other script.
'use strict';

$('#pairbtn').onclick = () => openWizard();
$('#wiz').addEventListener('click', e => { if(e.target===$('#wiz')) wizClose(); }); $('#wizclose').onclick = wizClose;
winInit();
store.get().forEach(b => addSpeaker(b));
fetch('/info').then(r => r.json()).then(i => { INFO = i; TIME_UTC = !!i.utc; tickClock();
  // A panel with no speakers of its own starts from the ones the app has saved (secondaries are found through their primary).
  const fromApp = speakers.size? [] : (i.speakers||[]).filter(b => typeof b==='string' && !b.includes('/proxy/'));
  if(fromApp.length){ fromApp.forEach(b => addSpeaker(b)); log(`added ${fromApp.length} speaker${fromApp.length>1?'s':''} saved in the app: ${fromApp.join(', ')}`); } for(const sp of speakers.values()) fillMediaSelects(sp.el);
  log(`app build ${i.build}; test sounds ${i.media_base? 'served from '+i.media_base : 'unavailable: the test-sound listener is off'}`); }).catch(()=>{});
