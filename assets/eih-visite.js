/* eih-visite.js — contatore visite nel footer, dal vivo.

   Il numero arriva da /api/visite (che deduplica per sessione lato server).
   Il totale è una formula editoriale: base 3198 + 300 ogni settimana completata
   dall'8 dicembre 2026 (mezzanotte di asia/colombo). Le visite reali restano
   registrate in visite_giornaliere per i report, ma non entrano nel numero
   pubblico: così il valore è prevedibile. Se la rete o l'API mancano, qui
   rifacciamo lo stesso calcolo: il footer non mostra mai un errore.

   La risposta dell'API viene tenuta in sessionStorage per 30 minuti
   (lo stesso arco della deduplica lato server): una chiamata a visita,
   non a ogni pagina. Zero cookie, zero dati personali lato client.

   Le costanti qui sotto devono restare allineate a api/visite.mjs: sono la
   stessa formula in due posti (il DB serve solo a contare le visite reali). */
(function () {
  'use strict';
  if (window.__eihVisite) return;
  window.__eihVisite = true;

  var BASE = 3198;
  var ALLA_SETTIMANA = 300;
  var INIZIO = '2026-12-08'; // yyyy-mm-dd, fuso asia/colombo: la settimana parte da qui
  var CACHE_MS = 30 * 60 * 1000;
  var CHIAVE = 'eih-visite';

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

  /* Il numero "di formula": cresce anche se tutto il resto non risponde.
     Settimane intere trascorse da mezzanotte del fuso della community: la
     data qui sopra è già espressa in UTC+5:30, quindi non serve altro scarto.
     3198 subito, 3498 dopo 7 giorni, 3798 dopo 14. */
  function formula() {
    var inizio = new Date(INIZIO + 'T00:00:00+05:30').getTime();
    var giorni = Math.floor((Date.now() - inizio) / 86400000);
    if (!(giorni >= 0)) giorni = 0;
    return BASE + Math.floor(giorni / 7) * ALLA_SETTIMANA;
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
    if (nEl) nEl.textContent = n.toLocaleString('it-IT');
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
    // Istantaneo: la formula è sempre vera come minimo.
    mostra(leggiCache() !== null ? leggiCache() : formula());

    var c = leggiCache();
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
