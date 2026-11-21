// Run by scripts/test.sh under JavaScriptCore's `jsc`: loads the panel's scripts in the order
// web/index.html lists them, against an inert stand-in for the browser. The scripts share one global
// scope, so a top-level statement that uses a name declared only in a later script fails here, as
// does any syntax error. Event handlers and network replies never run; this checks loading only.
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
})();
