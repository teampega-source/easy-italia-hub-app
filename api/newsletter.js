'use strict';
const crypto = require('crypto');
const { isRateLimited, clientIp } = require('./_ratelimit');
const {
  isSameOrigin, validEmail, serviceHeaders, text, cleanLang, verifyTurnstile,
  json, redirect, logError,
} = require('./_security');

const SUPABASE_URL = process.env.SUPABASE_URL;
const SUPABASE_KEY = process.env.SUPABASE_SERVICE_ROLE_KEY;
const RESEND_KEY   = process.env.RESEND_API_KEY;
const SITE         = 'https://easyitaliahub.it';
const FROM         = 'Easy Italia Hub <notifiche@easyitaliahub.it>';
const ADMIN        = process.env.CONTACT_TO_EMAIL || 'info@easyitaliahub.it';

module.exports = async function handler(req, res) {
  if (req.method === 'GET') {
    if (String((req.query && req.query.action) || '') === 'unsubscribe') return handleUnsubscribe(req, res);
    return handleConfirm(req, res);
  }
  if (req.method !== 'POST') return json(res, 405, { error: 'Method not allowed' }, { Allow: 'POST' });
  res.setHeader('Cache-Control', 'no-store');

  // Doppia barriera contro form cross-site: origine + rate limit.
  if (!isSameOrigin(req)) return json(res, 403, { error: 'Origine non consentita.' });

  let body;
  try { body = typeof req.body === 'string' ? JSON.parse(req.body) : (req.body || {}); }
  catch { return json(res, 400, { error: 'JSON non valido.' }); }

  if (body.website) return json(res, 200, { ok: true }); // honeypot

  const ip = clientIp(req);
  if (isRateLimited(ip, { name: 'newsletter', max: 3 }))
    return json(res, 429, { error: 'Troppe richieste. Attendi un minuto.' });

  const email = text(body.email, 254).toLowerCase();
  const name  = text(body.name, 120);
  const lang  = cleanLang(body.lang, 'en');

  if (!validEmail(email))
    return json(res, 400, { error: 'Email non valida.' });

  const captchaOk = await verifyTurnstile(req, body.turnstileToken || body['cf-turnstile-response']);
  if (!captchaOk) return json(res, 400, { error: 'Verifica anti-bot non riuscita. Ricarica e riprova.' });

  if (!SUPABASE_URL || !SUPABASE_KEY) {
    if (RESEND_KEY) await sendConfirmEmail(email, name, 'DEMO_TOKEN_NO_DB', lang);
    return json(res, 200, { pending: true, demo: true });
  }

  const token   = crypto.randomBytes(32).toString('hex');
  const expires = new Date(Date.now() + 24 * 3600 * 1000).toISOString();

  const existing = await sbFetch('GET', `newsletter_subscribers?email=eq.${encodeURIComponent(email)}&select=confirmed`);
  if (existing.ok) {
    const rows = await existing.json();
    if (rows.length && rows[0].confirmed) return json(res, 200, { pending: true });
  }

  const base = { email, name: name || null, token, token_expires_at: expires, confirmed: false };
  let upsert = await sbFetch('POST', 'newsletter_subscribers?on_conflict=email',
    { ...base, lang, unsubscribed_at: null }, { 'Prefer': 'resolution=merge-duplicates' });

  /* La colonna lang arriva con migration-012. Se il database non è ancora
     aggiornato, non blocchiamo l'iscrizione: salviamo senza lingua e la
     migrazione la aggiungerà dopo. */
  if (!upsert.ok && upsert.status === 400) {
    const firstError = await upsert.text();
    logError('newsletter/upsert-lang', new Error(firstError));
    upsert = await sbFetch('POST', 'newsletter_subscribers?on_conflict=email',
      base, { 'Prefer': 'resolution=merge-duplicates' });
  }

  if (!upsert.ok) {
    logError('newsletter/upsert', new Error(`supabase ${upsert.status}`));
    return json(res, 500, { error: 'Errore. Riprova.' });
  }

  if (RESEND_KEY) await sendConfirmEmail(email, name, token, lang);

  return json(res, 200, { pending: true });
};

async function handleConfirm(req, res) {
  const token = String(req.query?.token || '').replace(/[^a-f0-9]/gi, '').slice(0, 64);
  if (!token) return redirect(res, '/conferma-newsletter?e=invalid');

  if (!SUPABASE_URL || !SUPABASE_KEY)
    return redirect(res, '/conferma-newsletter?ok=1&demo=1');

  // unsub_token e lang arrivano con migration-012; se mancano, la conferma funziona lo stesso.
  let lookup = await sbFetch('GET',
    `newsletter_subscribers?token=eq.${token}&select=id,email,name,confirmed,token_expires_at,unsub_token,lang`);
  if (!lookup.ok) {
    lookup = await sbFetch('GET',
      `newsletter_subscribers?token=eq.${token}&select=id,email,name,confirmed,token_expires_at`);
  }
  if (!lookup.ok) return redirect(res, '/conferma-newsletter?e=server');

  const rows = await lookup.json();
  if (!rows.length) return redirect(res, '/conferma-newsletter?e=invalid');

  const sub = rows[0];
  if (sub.confirmed) return redirect(res, '/conferma-newsletter?ok=1&already=1');

  if (new Date(sub.token_expires_at) < new Date())
    return redirect(res, '/conferma-newsletter?e=expired');

  let update = await sbFetch('PATCH',
    `newsletter_subscribers?id=eq.${sub.id}`,
    { confirmed: true, confirmed_at: new Date().toISOString(), token: null, token_expires_at: null, unsubscribed_at: null });
  if (!update.ok && update.status === 400) {
    // Pre-migration-012: la colonna non esiste ancora, ma la conferma deve funzionare.
    update = await sbFetch('PATCH',
      `newsletter_subscribers?id=eq.${sub.id}`,
      { confirmed: true, confirmed_at: new Date().toISOString(), token: null, token_expires_at: null });
  }

  if (!update.ok) {
    logError('nl-confirm/patch', new Error(`supabase ${update.status}`));
    return redirect(res, '/conferma-newsletter?e=server');
  }

  if (RESEND_KEY) {
    try { await sendWelcome(sub.email, sub.name, sub.unsub_token, sub.lang); }
    catch (e) { logError('nl-welcome', e); }
    try { await notifyAdmin(sub.email, sub.name); }
    catch (e) { logError('nl-admin', e); }
  }

  return redirect(res, '/conferma-newsletter?ok=1');
}

/* Disiscrizione con token non indovinabile. Non usa email o id passati dal
   client: il token è l'unica chiave, e la risposta non conferma se l'indirizzo
   esiste davvero. */
async function handleUnsubscribe(req, res) {
  const token = String((req.query && req.query.token) || '').replace(/[^a-f0-9-]/gi, '').slice(0, 64);
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(token))
    return redirect(res, '/conferma-newsletter?e=invalid');

  if (SUPABASE_URL && SUPABASE_KEY) {
    const lookup = await sbFetch('GET',
      `newsletter_subscribers?unsub_token=eq.${encodeURIComponent(token)}&select=id`);
    if (!lookup.ok) {
      logError('nl-unsub/lookup', new Error(`supabase ${lookup.status}`));
      return redirect(res, '/conferma-newsletter?e=server');
    }
    const rows = await lookup.json();
    if (rows.length) {
      let patch = await sbFetch('PATCH',
        `newsletter_subscribers?id=eq.${rows[0].id}`,
        { confirmed: false, unsubscribed_at: new Date().toISOString() });
      if (!patch.ok) {
        // Se la colonna non è ancora stata aggiunta, almeno fermiamo gli invii.
        patch = await sbFetch('PATCH',
          `newsletter_subscribers?id=eq.${rows[0].id}`, { confirmed: false });
      }
      if (!patch.ok) return redirect(res, '/conferma-newsletter?e=server');
    }
  }

  res.statusCode = 200;
  res.setHeader('Content-Type', 'text/html; charset=utf-8');
  res.setHeader('Cache-Control', 'no-store');
  return res.end(`<!DOCTYPE html><html lang="it"><head><meta charset="UTF-8"/>` +
    `<meta name="viewport" content="width=device-width,initial-scale=1"/>` +
    `<title>Iscrizione rimossa — Easy Italia Hub</title></head>` +
    `<body style="font-family:system-ui,sans-serif;max-width:520px;margin:12vh auto;padding:0 1rem;color:#1c1a17">` +
    `<h1 style="font-size:1.4rem">Iscrizione rimossa</h1>` +
    `<p>Non riceverai più la newsletter di Easy Italia Hub. Se è stato un errore, puoi iscriverti di nuovo dalla home.</p>` +
    `<p><a href="/" style="color:#9a7d45">Torna a Easy Italia Hub →</a></p></body></html>`);
}

const NL = {
  en: {
    cSubject: 'Confirm your subscription — Easy Italia Hub', cTitle: 'Confirm your subscription', hi: 'Hi',
    cBody: 'You asked to join the <strong>Easy Italia Hub</strong> newsletter. Click the button below to confirm.',
    cBtn: 'Confirm subscription →', cNote: 'The link is valid for 24 hours. If you did not request this subscription, ignore this email.', cOr: 'Or copy:',
    wSubject: 'Welcome to Easy Italia Hub 🎉', wTitle: "You're subscribed to the newsletter!",
    wBody: 'Your subscription to <strong>Easy Italia Hub</strong> is confirmed.',
    wInfo: 'You will receive updates on bureaucratic news, selected opportunities and resources for your life in Italy. No spam, promised.',
    wBtn: 'Visit Easy Italia Hub →', wUnsub: u => `To unsubscribe at any time <a href="${u}" style="color:#7d7058">click here</a>.`,
  },
  it: {
    cSubject: 'Conferma la tua iscrizione — Easy Italia Hub', cTitle: 'Conferma la tua iscrizione', hi: 'Ciao',
    cBody: "Hai richiesto di iscriverti alla newsletter di <strong>Easy Italia Hub</strong>. Clicca il tasto qui sotto per confermare.",
    cBtn: 'Conferma iscrizione →', cNote: "Il link è valido per 24 ore. Se non hai richiesto l'iscrizione, ignora questa email.", cOr: 'Oppure copia:',
    wSubject: 'Benvenuto in Easy Italia Hub 🎉', wTitle: 'Sei iscritto alla newsletter!',
    wBody: 'La tua iscrizione a <strong>Easy Italia Hub</strong> è confermata.',
    wInfo: 'Riceverai aggiornamenti su novità burocratiche, opportunità selezionate e risorse per la tua vita in Italia. Nessuno spam, promesso.',
    wBtn: 'Visita Easy Italia Hub →', wUnsub: u => `Per disdire in qualsiasi momento <a href="${u}" style="color:#7d7058">clicca qui</a>.`,
  },
  si: {
    cSubject: 'ඔබගේ දායකත්වය තහවුරු කරන්න — Easy Italia Hub', cTitle: 'ඔබගේ දායකත්වය තහවුරු කරන්න', hi: 'ආයුබෝවන්',
    cBody: 'ඔබ <strong>Easy Italia Hub</strong> ප්‍රවෘත්ති පත්‍රිකාවට ලියාපදිංචි වීමට ඉල්ලා ඇත. තහවුරු කිරීමට පහත බොත්තම ඔබන්න.',
    cBtn: 'දායකත්වය තහවුරු කරන්න →', cNote: 'මෙම සබැඳිය පැය 24ක් සඳහා වලංගුය. ඔබ ලියාපදිංචි වීමට ඉල්ලා නොසිටියේ නම්, මෙම ඊමේලය නොසලකා හරින්න.', cOr: 'හෝ මෙය පිටපත් කරන්න:',
    wSubject: 'Easy Italia Hub වෙත සාදරයෙන් පිළිගනිමු 🎉', wTitle: 'ඔබ ප්‍රවෘත්ති පත්‍රිකාවට දායක වී ඇත!',
    wBody: 'ඔබගේ <strong>Easy Italia Hub</strong> දායකත්වය තහවුරු කර ඇත.',
    wInfo: 'නිල නිවේදන, තෝරාගත් අවස්ථා සහ ඉතාලියේ ඔබේ ජීවිතය සඳහා සම්පත් පිළිබඳ යාවත්කාලීන ඔබට ලැබෙනු ඇත. Spam නැත.',
    wBtn: 'Easy Italia Hub බලන්න →', wUnsub: u => `ඕනෑම වේලාවක දායකත්වය අවසන් කිරීමට <a href="${u}" style="color:#7d7058">මෙතැන ක්ලික් කරන්න</a>.`,
  },
  ta: {
    cSubject: 'உங்கள் சந்தாவை உறுதிப்படுத்தவும் — Easy Italia Hub', cTitle: 'உங்கள் சந்தாவை உறுதிப்படுத்தவும்', hi: 'வணக்கம்',
    cBody: 'நீங்கள் <strong>Easy Italia Hub</strong> செய்திமடலில் சேர கோரியுள்ளீர்கள். உறுதிப்படுத்த கீழே உள்ள பொத்தானை அழுத்தவும்.',
    cBtn: 'சந்தாவை உறுதிப்படுத்தவும் →', cNote: 'இந்த இணைப்பு 24 மணி நேரம் செல்லுபடியாகும். இந்த சந்தாவை நீங்கள் கோரவில்லை என்றால், இந்த மின்னஞ்சலைப் புறக்கணிக்கவும்.', cOr: 'அல்லது நகலெடுக்கவும்:',
    wSubject: 'Easy Italia Hub-க்கு வரவேற்கிறோம் 🎉', wTitle: 'செய்திமடலுக்கு நீங்கள் சந்தா செய்துள்ளீர்கள்!',
    wBody: 'உங்கள் <strong>Easy Italia Hub</strong> சந்தா உறுதிப்படுத்தப்பட்டது.',
    wInfo: 'அதிகாரப்பூர்வ செய்திகள், தேர்ந்தெடுக்கப்பட்ட வாய்ப்புகள் மற்றும் இத்தாலியில் உங்கள் வாழ்க்கைக்கான வளங்கள் பற்றிய புதுப்பிப்புகளைப் பெறுவீர்கள். Spam இல்லை.',
    wBtn: 'Easy Italia Hub-ஐப் பார்க்கவும் →', wUnsub: u => `எப்போது வேண்டுமானாலும் சந்தாவை நிறுத்த <a href="${u}" style="color:#7d7058">இங்கே கிளிக் செய்யவும்</a>.`,
  },
};
const nlFor = lang => NL[['it', 'en', 'si', 'ta'].includes(lang) ? lang : 'en'];

async function sendConfirmEmail(email, name, token, lang) {
  const T = nlFor(lang);
  const link = `${SITE}/api/newsletter?token=${token}`;
  const greeting = name ? `${T.hi} ${escHtml(name)},` : `${T.hi},`;
  const html = wrap(T.cTitle, `
    <p style="margin:0 0 18px;font-size:15px;color:#e8dcc8;line-height:1.7;">${greeting}<br>
    ${T.cBody}</p>
    <div style="text-align:center;margin:28px 0;">
      <a href="${link}" style="display:inline-block;background:#c8a96e;color:#0e0b06;text-decoration:none;font-weight:700;font-size:15px;padding:14px 36px;border-radius:99px;">${T.cBtn}</a>
    </div>
    <p style="margin:0;font-size:12px;color:#7d7058;line-height:1.7;">${T.cNote}</p>
    <p style="margin:12px 0 0;font-size:11px;color:#7d7058;word-break:break-all;">${T.cOr} ${escHtml(link)}</p>`, nlFor(lang) === NL.it ? 'it' : (NL.si === T ? 'si' : (NL.ta === T ? 'ta' : 'en')));

  await resendSend({ to: [email], subject: T.cSubject, html });
}

async function sendWelcome(email, name, unsubToken, lang) {
  const T = nlFor(lang);
  const unlocked = name ? `${T.hi} ${escHtml(name)},` : `${T.hi},`;
  const unsub = unsubToken
    ? `${SITE}/api/newsletter?action=unsubscribe&token=${encodeURIComponent(unsubToken)}`
    : `${SITE}/contatti`;
  const htmlLang = NL.it === T ? 'it' : (NL.si === T ? 'si' : (NL.ta === T ? 'ta' : 'en'));
  const html = wrap(T.wTitle, `
    <p style="margin:0 0 18px;font-size:15px;color:#e8dcc8;line-height:1.7;">${unlocked}<br>
    ${T.wBody}</p>
    <p style="margin:0 0 18px;font-size:14px;color:#a89070;line-height:1.7;">${T.wInfo}</p>
    <div style="text-align:center;margin:28px 0;">
      <a href="${SITE}" style="display:inline-block;background:#c8a96e;color:#0e0b06;text-decoration:none;font-weight:700;font-size:14px;padding:13px 30px;border-radius:99px;">${T.wBtn}</a>
    </div>
    <p style="margin:0;font-size:11px;color:#7d7058;">${T.wUnsub(unsub)}</p>`, htmlLang);

  await resendSend({
    to: [email], subject: T.wSubject, html,
    headers: unsubToken ? { 'List-Unsubscribe': `<${unsub}>` } : undefined,
  });
}

async function notifyAdmin(email, name) {
  const html = wrap('Nuova iscrizione confermata', `
    <p style="margin:0 0 4px;font-size:13px;color:#a89070;">Email</p>
    <p style="margin:0 0 14px;font-size:15px;color:#e8dcc8;font-weight:600;">${escHtml(email)}</p>
    ${name ? `<p style="margin:0 0 4px;font-size:13px;color:#a89070;">Nome</p><p style="margin:0;font-size:15px;color:#e8dcc8;font-weight:600;">${escHtml(name)}</p>` : ''}
    <p style="margin:16px 0 0;font-size:12px;color:#7d7058;">Double opt-in completato.</p>`);

  await resendSend({ to: [ADMIN], subject: `Nuova iscrizione newsletter — ${escHtml(email)}`, html });
}

async function resendSend(payload) {
  return fetch('https://api.resend.com/emails', {
    method: 'POST',
    headers: { 'Authorization': `Bearer ${RESEND_KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ from: FROM, ...payload }),
  });
}

function sbFetch(method, path, body, extraHeaders = {}) {
  const opts = {
    method,
    headers: {
      ...serviceHeaders(SUPABASE_KEY),
      'Content-Type': 'application/json', 'Prefer': 'return=minimal', ...extraHeaders,
    },
  };
  if (body) opts.body = JSON.stringify(body);
  return fetch(`${SUPABASE_URL}/rest/v1/${path}`, opts);
}

function escHtml(s) {
  return String(s).replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'})[c]);
}

function wrap(title, inner, htmlLang) {
  return `<!DOCTYPE html><html lang="${htmlLang || 'it'}"><head><meta charset="UTF-8"/></head>
<body style="margin:0;padding:0;background:#080604;font-family:system-ui,-apple-system,sans-serif;">
<table width="100%" cellpadding="0" cellspacing="0" style="background:#080604;">
<tr><td align="center" style="padding:32px 16px;">
  <table width="600" cellpadding="0" cellspacing="0" style="max-width:600px;width:100%;">
  <tr><td style="background:#1a130a;border-radius:16px;padding:32px 36px;border-top:3px solid #c8a96e;">
    <p style="margin:0 0 6px;font-size:12px;color:#7d7058;letter-spacing:.1em;text-transform:uppercase;">Easy Italia Hub — newsletter</p>
    <h1 style="margin:0 0 20px;font-size:21px;font-weight:700;color:#e8dcc8;">${title}</h1>
    ${inner}
  </td></tr></table>
</td></tr></table></body></html>`;
}
