/* eih-visite.js — contatore visite nel footer, dal vivo.

   Il numero arriva da /api/visite (deduplica per sessione lato server).
   Dal 29/12/2026 somma una base storica congelata (3962) alle visite reali
   registrate in visite_giornaliere: nessun incremento automatico settimanale.
   Se la rete o l'API mancano, mostra l'ultimo valore in cache o la base
   storica, così il footer non mostra mai un errore.

   La risposta dell'API viene tenuta in sessionStorage per 30 minuti
   (lo stesso arco della deduplica lato server): una chiamata a visita,
   non a ogni pagina. Zero cookie, zero dati personali lato client.

   BASE_STORICA deve restare allineata a api/visite.mjs. */
(function () {
  'use strict';
  if (window.__eihVisite) return;
  window.__eihVisite = true;

  var BASE_STORICA = 3962;
  var CACHE_MS = 30 * 60 * 1000;
  var CHIAVE = 'eih-visite';

  var LOCALE = { it: 'it-IT', en: 'en-GB', si: 'si-LK', ta: 'ta-IN' };

  var ETICHETTA = {
    it: 'visite dal lancio',
    en: 'visits since launch',
    si: 'සංචාරය ගණන',
    ta: 'வருகை எண்ணிக்கை',
  };

  function lingua() {
    var l = '';
    try { l = localStorage.getItem('eih-lang') || ''; } catch (e) {}
    l = l || window.EIH_LANG || (document.documentElement.lang || 'en').slice(0, 2);
    return ETICHETTA[l] ? l : 'en';
  }

  function fallback() {
    return BASE_STORICA;
  }

  function leggiCache() {
    try {
      var c = JSON.parse(sessionStorage.getItem(CHIAVE) || 'null');
      if (c && typeof c.n === 'number' && Date.now() - c.t < CACHE_MS) return c.n;
    } catch (e) {}
    return null;
  }

  function scriviCache(n) {
    try { sessionStorage.setItem(CHIAVE, JSON.stringify({ n: n, t: Date.now() })); } catch (e) {}
  }

  function mostra(n) {
    var host = document.querySelector('.footer-bottom, .pf-bottom');
    if (!host) return null;

    var box = document.getElementById('eih-visite');
    if (!box) {
      box = document.createElement('p');
      box.id = 'eih-visite';
      box.className = 'eih-visite';
      var numero = document.createElement('span');
      numero.className = 'eih-visite-n';
      box.appendChild(numero);
      box.appendChild(document.createTextNode(' ' + ETICHETTA[lingua()]));
      host.appendChild(box);
    }
    var nEl = box.querySelector('.eih-visite-n');
    if (nEl) nEl.textContent = n.toLocaleString(LOCALE[lingua()] || 'en-GB');
    return box;
  }

  // Cambio lingua a footer già montato: l'etichetta segue.
  window.addEventListener('eihLangChanged', function () {
    var box = document.getElementById('eih-visite');
    if (!box) return;
    var n = box.querySelector('.eih-visite-n');
    box.textContent = '';
    if (n) box.appendChild(n);
    box.appendChild(document.createTextNode(' ' + ETICHETTA[lingua()]));
  });

  function avvia() {
    var c = leggiCache();
    mostra(c !== null ? c : fallback());

    if (c !== null) return; // risposta fresca in sessione: niente richiesta

    fetch('/api/visite')
      .then(function (r) { return r.ok ? r.json() : null; })
      .then(function (d) {
        if (!d || typeof d.totale !== 'number') return;
        scriviCache(d.totale);
        mostra(d.totale);
      })
      .catch(function () { /* la formula in pagina basta */ });
  }

  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', avvia, { once: true });
  else avvia();
})();