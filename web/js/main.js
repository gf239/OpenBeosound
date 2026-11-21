// Start-up. Loaded last, after every other script.
'use strict';

$('#pairbtn').onclick = () => openWizard();
$('#wiz').addEventListener('click', e => { if(e.target===$('#wiz')) wizClose(); }); $('#wizclose').onclick = wizClose;
winInit();
store.get().forEach(b => addSpeaker(b));
