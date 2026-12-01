// Start-up. Loaded last, after every other script.
'use strict';

$('#pairbtn').onclick = () => openWizard();
// The backdrop and every button marked data-wiz-close (Cancel, Close, Done) close the wizard. The page runs under a
// Content-Security-Policy that ignores handlers written into the markup, so they are set here.
$('#wiz').addEventListener('click', e => { if(e.target===$('#wiz') || e.target.closest('[data-wiz-close]')) wizClose(); }); $('#wizclose').onclick = wizClose;
winInit();
store.get().forEach(b => addSpeaker(b));
// What the app reports about itself. Read again every 5 s: the test-sound address, the clips, the test volume and the
// UTC switch can change in the app's Settings while this page is open.
function loadInfo(first){
  return fetch('/info').then(r => r.json()).then(i => { const was = INFO.media_base; INFO = i; TIME_UTC = !!i.utc; tickClock();
    for(const sp of speakers.values()) fillMediaSelects(sp.el);
    if(first || (i.media_base||null)!==(was||null)) log(`${first? `app build ${i.build}; ` : ''}test sounds ${i.media_base? 'served from '+i.media_base : 'unavailable: check the port and the LAN address in the app’s Settings › Sound tests'}`, i.media_base? '' : 'w');
    return i; }).catch(() => null).then(takeAppSpeakers);
}
// At every read, not only the first (fromApp).
function takeAppSpeakers(i){ const add = fromApp(i?.speakers, speakers.size, cardRemoved);
  if(add.length){ add.forEach(b => addSpeaker(b)); log(`added ${add.length} speaker${add.length>1?'s':''} saved in the app: ${add.join(', ')}`); }
  return i; }
loadInfo(true);
setInterval(loadInfo, 5000);
