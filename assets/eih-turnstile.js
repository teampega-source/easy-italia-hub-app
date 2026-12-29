/* Easy Italia Hub — Turnstile per i moduli pubblici (newsletter, contatti, promemoria).
   Intercetta solo le POST verso /api/newsletter e /api/email (tranne type=signup)
   e aggiunge turnstileToken. Il widget compare in basso a destra al primo invio. */
(function () {
  'use strict';
  if (window.EIH_TS_GUARD) return;
  window.EIH_TS_GUARD = true;

  var origFetch = window.fetch ? window.fetch.bind(window) : null;
  if (!origFetch) return;

  var siteKey = null, scriptPromise = null, widget = null, panel = null, box = null, note = null;
  var queue = Promise.resolve();

  function getConfigKey() {
    if (siteKey !== null) return Promise.resolve(siteKey);
    return origFetch('/api/config', { headers: { Accept: 'application/json' }, credentials: 'same-origin' })
      .then(function (r) { return r && r.ok ? r.json() : null; })
      .then(function (cfg) { siteKey = (cfg && cfg.turnstileSiteKey) || ''; return siteKey; })
      .catch(function () { siteKey = ''; return ''; });
  }

  function loadTurnstile() {
    if (window.turnstile) return Promise.resolve();
    if (scriptPromise) return scriptPromise;
    scriptPromise = new Promise(function (resolve) {
      var s = document.createElement('script');
      s.src = 'https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit';
      s.async = true;
      s.defer = true;
      s.onload = function () { resolve(); };
      s.onerror = function () { resolve(); };
      document.head.appendChild(s);
    });
    return scriptPromise;
  }

  function ensurePanel() {
    if (panel) return;
    panel = document.createElement('div');
    panel.id = 'eih-ts-panel';
    panel.setAttribute('role', 'dialog');
    panel.setAttribute('aria-label', 'Verifica anti-bot');
    panel.style.cssText = 'position:fixed;right:14px;bottom:14px;z-index:9999;background:#1a130a;color:#e8dcc8;border:1px solid rgba(200,169,110,.5);border-radius:14px;padding:10px 12px;box-shadow:0 10px 30px rgba(0,0,0,.35);font-family:system-ui,sans-serif;font-size:12px;max-width:calc(100vw - 28px);';
    note = document.createElement('p');
    note.textContent = 'Verifica anti-bot: completa il controllo per inviare.';
    note.style.cssText = 'margin:0 0 8px;line-height:1.4;';
    box = document.createElement('div');
    panel.appendChild(note);
    panel.appendChild(box);
    document.body.appendChild(panel);
  }

  function showPanel(text) {
    ensurePanel();
    panel.style.display = '';
    note.textContent = text || 'Verifica anti-bot: completa il controllo per inviare.';
  }

  function resetWidget() {
    try { if (widget != null && window.turnstile) window.turnstile.reset(widget); } catch (e) {}
  }

  function acquire() {
    var run = function () {
      return getConfigKey().then(function (key) {
        if (!key) return '';
        return loadTurnstile().then(function () {
          if (!window.turnstile) throw new Error('turnstile_unavailable');
          return new Promise(function (resolve, reject) {
            showPanel();
            var done = false;
            var timer = setTimeout(function () {
              if (done) return;
              done = true;
              reject(new Error('turnstile_timeout'));
            }, 60000);
            function ok(tok) {
              if (done) return;
              done = true;
              clearTimeout(timer);
              if (panel) panel.style.display = 'none';
              resolve(tok || '');
            }
            if (widget == null) {
              try {
                widget = window.turnstile.render(box, {
                  sitekey: key,
                  theme: 'auto',
                  callback: ok,
                  'expired-callback': function () {},
                  'error-callback': function () {
                    if (done) return;
                    done = true;
                    clearTimeout(timer);
                    reject(new Error('turnstile_error'));
                  }
                });
              } catch (e) {
                done = true;
                clearTimeout(timer);
                reject(e);
              }
            } else {
              resetWidget();
            }
          });
        });
      });
    };
    var p = queue.then(run, run);
    queue = p.then(function () {}, function () {});
    return p;
  }

  function shouldProtect(url, init) {
    var method = String((init && init.method) || 'GET').toUpperCase();
    if (method !== 'POST') return null;
    if (!init || typeof init.body !== 'string') return null;
    var path = '';
    try {
      if (url.charAt(0) === '/') path = url;
      else if (url.indexOf(location.origin + '/') === 0) path = url.slice(location.origin.length);
      else return null;
    } catch (e) { return null; }
    if (!/^\/api\/(?:newsletter|email)(?:[?#]|$)/.test(path)) return null;
    var payload;
    try { payload = JSON.parse(init.body); } catch (e) { return null; }
    if (!payload || typeof payload !== 'object') return null;
    if (payload.type === 'signup') return null;
    if (payload.turnstileToken || payload['cf-turnstile-response']) return null;
    return payload;
  }

  window.fetch = function (input, init) {
    var url = '';
    try { url = typeof input === 'string' ? input : ((input && input.url) || ''); } catch (e) {}
    var payload = null;
    try { payload = shouldProtect(url, init); } catch (e) {}
    if (!payload) return origFetch(input, init);
    return acquire().then(function (tok) {
      if (tok) payload.turnstileToken = tok;
      var nextInit = {};
      try { for (var k in init) if (Object.prototype.hasOwnProperty.call(init, k)) nextInit[k] = init[k]; } catch (e) {}
      nextInit.body = JSON.stringify(payload);
      return origFetch(input, nextInit);
    }).then(function (res) {
      resetWidget();
      return res;
    }, function (err) {
      resetWidget();
      if (panel) {
        panel.style.display = '';
        if (note) note.textContent = 'Verifica anti-bot non riuscita. Riprova.';
      }
      throw err;
    });
  };
})();
