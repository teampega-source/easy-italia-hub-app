// api/email.js — POST: form contatti / newsletter / promemoria scadenze
// body.type = 'contact' (default) | 'newsletter' | 'remind'
'use strict';

const { isRateLimited, clientIp } = require('./_ratelimit');
const {
  isCron, isSameOrigin, validEmail, text, cleanLang, json, verifyTurnstile,
} = require('./_security');

const MAX_NAME = 120;
const MAX_MSG  = 5000;

module.exports = async function handler(req, res) {
  // Cron (GET + Bearer CRON_SECRET): digest scadenze o newsletter settimanale.
  if (req.method === 'GET') {
    if (!isCron(req)) return json(res, 401, { error: 'unauthorized' });
    const tipo = String((req.query && req.query.tipo) || '');
    if (tipo === 'newsletter') return require('./_newsletter-digest').run(req, res);
    return require('./_digest').run(req, res);
  }
  if (req.method !== 'POST') return json(res, 405, { error: 'Method not allowed' }, { Allow: 'POST' });
  res.setHeader('Cache-Control', 'no-store');

  // Le form pubbliche non devono poter essere inviate da un sito terzo.
  if (!isSameOrigin(req)) return json(res, 403, { error: 'Origine non consentita.' });

  let body;
  try { body = typeof req.body === 'string' ? JSON.parse(req.body) : (req.body || {}); }
  catch (e) { return res.status(400).json({ error: 'JSON non valido.' }); }

  const type = ['newsletter', 'remind', 'signup'].includes(body.type) ? body.type : 'contact';
  /* La registrazione è già protetta da Turnstile su Supabase Auth: qui non
     arriva un secondo token (il primo è monouso). Restano protetti contatti,
     newsletter e promemoria. */
  const captchaOk = type === 'signup'
    ? true
    : await verifyTurnstile(req, body.turnstileToken || body['cf-turnstile-response']);
  if (!captchaOk) return json(res, 400, { error: 'Verifica anti-bot non riuscita. Ricarica e riprova.' });
  const ip = clientIp(req);
  const rlName = type === 'remind' ? 'email-remind' : 'email';
  const rlMax  = type === 'remind' ? 2 : 8;
  if (isRateLimited(ip, { name: rlName, max: rlMax })) {
    return json(res, 429, { error: 'Troppe richieste. Attendi un minuto e riprova.' });
  }

  if (type === 'remind') return handleRemind(req, res, body);
  if (type === 'signup') return handleSignup(req, res, body);
  return handleContact(req, res, body, type);
};

// ── CONTACT / NEWSLETTER ────────────────────────────────────────────────────

async function handleContact(req, res, body, type) {
  const RESEND_KEY = process.env.RESEND_API_KEY;
  const TO         = process.env.CONTACT_TO_EMAIL || 'info@easyitaliahub.it';

  if (body.website) return res.status(200).json({ ok: true }); // honeypot

  const email   = text(body.email, 254).toLowerCase();
  const name    = text(body.name, MAX_NAME);
  const message = text(body.message, MAX_MSG);

  if (!validEmail(email))
    return json(res, 400, { error: 'Email non valida.' });
  if (type === 'contact' && (!name || !message))
    return json(res, 400, { error: 'Nome e messaggio sono obbligatori.' });

  if (!RESEND_KEY) {
    console.error('[email/contact] RESEND_API_KEY mancante — impossibile inviare.');
    return res.status(500).json({ error: 'Servizio email momentaneamente non disponibile. Scrivi a info@easyitaliahub.it.' });
  }

  const safeName = name.replace(/[\r\n]+/g, ' ');
  const subject = type === 'newsletter'
    ? `Nuova iscrizione newsletter — ${safeName ? safeName + ' ' : ''}<${email}>`
    : `Nuovo messaggio dal sito — ${safeName}`;
  const html = type === 'newsletter' ? buildNewsletterHtml(name, email) : buildContactHtml(name, email, message);
  const payload = { from: 'Easy Italia Hub <notifiche@easyitaliahub.it>', to: [TO], subject, html };
  if (type === 'contact') payload.reply_to = email;

  const resp = await fetch('https://api.resend.com/emails', {
    method: 'POST',
    headers: { 'Authorization': `Bearer ${RESEND_KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify(payload),
  });

  if (!resp.ok) {
    const errBody = await resp.text();
    console.error('[email/contact] Resend error', resp.status, errBody);
    let reason = 'unknown';
    try { reason = JSON.parse(errBody).message || errBody.slice(0, 120); } catch {}
    console.error('[email/contact] resend reason:', reason);
    return res.status(500).json({ error: 'Errore invio. Riprova più tardi.' });
  }

  // Conferma automatica al mittente (best-effort: non blocca la risposta).
  if (type === 'contact') {
    try {
      const c = confirmStrings(body.lang);
      await fetch('https://api.resend.com/emails', {
        method: 'POST',
        headers: { 'Authorization': `Bearer ${RESEND_KEY}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({
          from: 'Easy Italia Hub <notifiche@easyitaliahub.it>',
          to: [email],
          reply_to: TO,
          subject: c.subject,
          html: buildConfirmHtml(name, message, c),
        }),
      });
    } catch (e) { console.error('[email/contact] confirm send failed', e); }
  }

  return res.status(200).json({ ok: true });
}

// ── SIGNUP ──────────────────────────────────────────────────────────────────
// Supabase invia una propria email di conferma, ma il suo SMTP integrato è
// fortemente limitato e spesso non recapita: benvenuto e avviso all'admin
// passano quindi da Resend, come il resto delle comunicazioni del sito.

async function handleSignup(req, res, body) {
  const RESEND_KEY = process.env.RESEND_API_KEY;
  const ADMIN = process.env.CONTACT_TO_EMAIL || 'info@easyitaliahub.it';

  const email = text(body.email, 254).toLowerCase();
  const name  = text(body.name, MAX_NAME);
  if (!validEmail(email))
    return json(res, 400, { error: 'Email non valida.' });

  if (!RESEND_KEY) {
    console.error('[email/signup] RESEND_API_KEY mancante');
    return res.status(200).json({ ok: false, reason: 'no_key' });
  }

  const S = signupStrings(body.lang);
  const greeting = name ? `${S.hi} ${escHtml(name)},` : `${S.hi},`;
  const userHtml = wrap(S.title, `
    <p style="margin:0 0 16px;font-size:15px;color:#e8dcc8;font-weight:600;">${greeting}</p>
    <p style="margin:0 0 22px;font-size:14px;color:#c9bba0;line-height:1.7;">${escHtml(S.body)}</p>
    <div style="text-align:center;margin:28px 0;">
      <a href="https://easyitaliahub.it/percorso" style="display:inline-block;background:#c8a96e;color:#0e0b06;text-decoration:none;font-weight:700;font-size:14px;padding:13px 30px;border-radius:99px;">${escHtml(S.cta)} &rarr;</a>
    </div>
    <p style="margin:24px 0 0;font-size:12px;color:#7d7058;">${escHtml(S.note)}</p>`);

  const adminHtml = wrap('Nuova iscrizione al sito', `
    <p style="margin:0 0 4px;font-size:13px;color:#a89070;">Email</p>
    <p style="margin:0 0 14px;font-size:15px;color:#e8dcc8;font-weight:600;">${escHtml(email)}</p>
    ${name ? `<p style="margin:0 0 4px;font-size:13px;color:#a89070;">Nome</p><p style="margin:0;font-size:15px;color:#e8dcc8;font-weight:600;">${escHtml(name)}</p>` : ''}
    <p style="margin:16px 0 0;font-size:12px;color:#7d7058;">Registrazione da easyitaliahub.it.</p>`);

  // Le due email sono indipendenti: se una fallisce l'altra deve partire lo stesso.
  const send = (to, subject, html, replyTo) => fetch('https://api.resend.com/emails', {
    method: 'POST',
    headers: { 'Authorization': `Bearer ${RESEND_KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify(Object.assign(
      { from: 'Easy Italia Hub <notifiche@easyitaliahub.it>', to: [to], subject, html },
      replyTo ? { reply_to: replyTo } : {})),
  }).then((r) => r.ok, () => false);

  const [userOk, adminOk] = await Promise.all([
    send(email, S.subject, userHtml, ADMIN),
    send(ADMIN, `Nuova iscrizione — ${email}`, adminHtml, email),
  ]);
  if (!userOk || !adminOk) console.error('[email/signup] invio parziale', { userOk, adminOk });

  return res.status(200).json({ ok: userOk && adminOk, userOk, adminOk });
}

function signupStrings(lang) {
  const S = {
    it: { subject: 'Benvenuto in Easy Italia Hub 🇱🇰🇮🇹', title: 'Benvenuto!', hi: 'Ciao', cta: 'Inizia il tuo percorso',
          body: 'Grazie per esserti iscritto a Easy Italia Hub. Da ora hai accesso ai corsi base, alle guide complete, al Consigliere AI e a tutti gli strumenti per la tua vita in Italia.',
          note: 'Se non ti sei iscritto tu, ignora questa email.' },
    en: { subject: 'Welcome to Easy Italia Hub 🇱🇰🇮🇹', title: 'Welcome!', hi: 'Hi', cta: 'Start your journey',
          body: 'Thanks for joining Easy Italia Hub. You now have access to the base courses, the full guides, the AI Advisor and every tool for your life in Italy.',
          note: 'If you did not sign up, please ignore this email.' },
    si: { subject: 'Easy Italia Hub වෙත සාදරයෙන් පිළිගනිමු 🇱🇰🇮🇹', title: 'සාදරයෙන් පිළිගනිමු!', hi: 'ආයුබෝවන්', cta: 'ඔබේ ගමන අරඹන්න',
          body: 'Easy Italia Hub හා එක්වීම ගැන ස්තූතියි. දැන් ඔබට මූලික පාඨමාලා, සම්පූර්ණ මාර්ගෝපදේශ, AI උපදේශක සහ ඉතාලියේ ජීවිතය සඳහා සියලු මෙවලම් වෙත ප්‍රවේශය ඇත.',
          note: 'ඔබ ලියාපදිංචි නොවූයේ නම්, මෙය නොසලකා හරින්න.' },
    ta: { subject: 'Easy Italia Hub-க்கு வரவேற்கிறோம் 🇱🇰🇮🇹', title: 'வரவேற்கிறோம்!', hi: 'வணக்கம்', cta: 'உங்கள் பயணத்தைத் தொடங்குங்கள்',
          body: 'Easy Italia Hub-இல் இணைந்ததற்கு நன்றி. இப்போது அடிப்படை படிப்புகள், முழு வழிகாட்டிகள், AI ஆலோசகர் மற்றும் இத்தாலியில் உங்கள் வாழ்க்கைக்கான அனைத்து கருவிகளையும் அணுகலாம்.',
          note: 'நீங்கள் பதிவு செய்யவில்லை என்றால், இதைப் புறக்கணிக்கவும்.' },
  };
  return S[['it', 'en', 'si', 'ta'].includes(lang) ? lang : 'en'];
}

// ── REMIND ──────────────────────────────────────────────────────────────────

async function handleRemind(req, res, body) {
  const RESEND_KEY = process.env.RESEND_API_KEY;
  const email = text(body.email, 254).toLowerCase();
  const name = text(body.name, MAX_NAME);
  const deadlines = body.deadlines;

  if (!validEmail(email))
    return json(res, 400, { error: 'Email non valida.' });
  if (!Array.isArray(deadlines) || deadlines.length > 50)
    return json(res, 400, { error: 'deadlines deve essere un array (max 50).' });

  if (!RESEND_KEY)
    return res.status(200).json({ demo: true, message: 'Demo: RESEND_API_KEY non impostato.' });

  const today = new Date(); today.setHours(0, 0, 0, 0);
  const limit = new Date(today); limit.setDate(limit.getDate() + 60);

  const upcoming = deadlines
    .filter(d => {
      if (!d || typeof d.date !== 'string' || !d.title) return false;
      if (!/^\d{4}-\d{2}-\d{2}$/.test(d.date)) return false;
      if (String(d.title).length > 160) return false;
      if (d.note != null && String(d.note).length > 240) return false;
      const dt = parseDate(d.date);
      return dt !== null && dt >= today && dt <= limit;
    })
    .sort((a, b) => (a.date < b.date ? -1 : 1))
    .slice(0, 20);

  const subject = upcoming.length > 0
    ? REMIND[cleanLang(body.lang, 'en')].subjectMany(upcoming.length)
    : REMIND[cleanLang(body.lang, 'en')].subjectNone;

  const resp = await fetch('https://api.resend.com/emails', {
    method: 'POST',
    headers: { 'Authorization': `Bearer ${RESEND_KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({
      from: 'Easy Italia Hub <promemoria@easyitaliahub.it>',
      to: [email],
      subject,
      html: buildRemindHtml(name || null, upcoming, body.lang),
    }),
  });

  if (!resp.ok) {
    const errBody = await resp.text();
    console.error('[email/remind] Resend error', resp.status, errBody);
    return res.status(500).json({ error: 'Errore invio email. Riprova.' });
  }

  return res.status(200).json({ ok: true });
}

// ── HELPERS ─────────────────────────────────────────────────────────────────

function escHtml(s) {
  return String(s).replace(/[&<>"']/g, c =>
    ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);
}

function wrap(title, inner) {
  return `<!DOCTYPE html><html lang="it"><head><meta charset="UTF-8"/></head>
<body style="margin:0;padding:0;background:#080604;font-family:system-ui,-apple-system,sans-serif;">
<table width="100%" cellpadding="0" cellspacing="0" style="background:#080604;">
  <tr><td align="center" style="padding:32px 16px;">
    <table width="600" cellpadding="0" cellspacing="0" style="max-width:600px;width:100%;">
      <tr><td style="background:#1a130a;border-radius:16px;padding:32px 36px;border-top:3px solid #c8a96e;">
        <p style="margin:0 0 6px;font-size:12px;color:#7d7058;letter-spacing:.1em;text-transform:uppercase;">Easy Italia Hub — notifica</p>
        <h1 style="margin:0 0 20px;font-size:21px;font-weight:700;color:#e8dcc8;">${title}</h1>
        ${inner}
      </td></tr>
    </table>
  </td></tr>
</table></body></html>`;
}

function buildContactHtml(name, email, message) {
  return wrap('Nuovo messaggio dal form contatti', `
    <p style="margin:0 0 4px;font-size:13px;color:#a89070;">Da</p>
    <p style="margin:0 0 16px;font-size:15px;color:#e8dcc8;font-weight:600;">${escHtml(name)} &lt;${escHtml(email)}&gt;</p>
    <p style="margin:0 0 4px;font-size:13px;color:#a89070;">Messaggio</p>
    <p style="margin:0;font-size:14px;color:#e8dcc8;line-height:1.7;white-space:pre-wrap;">${escHtml(message)}</p>
    <p style="margin:24px 0 0;font-size:12px;color:#7d7058;">Rispondi a questa email per scrivere direttamente al mittente.</p>`);
}

function confirmStrings(lang) {
  const S = {
    it: { subject: 'Abbiamo ricevuto il tuo messaggio ✓', title: 'Messaggio ricevuto', hi: 'Ciao', body: 'Grazie per averci scritto. Abbiamo ricevuto il tuo messaggio e ti risponderemo al più presto, di solito entro 1–2 giorni lavorativi.', copy: 'La tua copia del messaggio', note: 'Questa è una conferma automatica. Se non hai scritto tu, ignora questa email.' },
    en: { subject: 'We received your message ✓', title: 'Message received', hi: 'Hi', body: 'Thanks for reaching out. We have received your message and will reply as soon as possible, usually within 1–2 business days.', copy: 'Your copy of the message', note: 'This is an automatic confirmation. If you did not contact us, please ignore this email.' },
    si: { subject: 'අපි ඔබගේ පණිවිඩය ලැබුණා ✓', title: 'පණිවිඩය ලැබුණා', hi: 'ආයුබෝවන්', body: 'අප හා සම්බන්ධ වීම ගැන ස්තූතියි. ඔබගේ පණිවිඩය අපට ලැබී ඇති අතර, සාමාන්‍යයෙන් වැඩ කරන දින 1–2ක් ඇතුළත පිළිතුරු දෙන්නෙමු.', copy: 'ඔබගේ පණිවිඩයේ පිටපත', note: 'මෙය ස්වයංක්‍රීය තහවුරු කිරීමකි. ඔබ අප හා සම්බන්ධ නොවූයේ නම්, මෙය නොසලකා හරින්න.' },
    ta: { subject: 'உங்கள் செய்தியை நாங்கள் பெற்றோம் ✓', title: 'செய்தி பெறப்பட்டது', hi: 'வணக்கம்', body: 'எங்களைத் தொடர்பு கொண்டதற்கு நன்றி. உங்கள் செய்தியை நாங்கள் பெற்றுள்ளோம், பொதுவாக 1–2 வேலை நாட்களுக்குள் பதிலளிப்போம்.', copy: 'உங்கள் செய்தியின் நகல்', note: 'இது தானியங்கி உறுதிப்படுத்தல். நீங்கள் தொடர்பு கொள்ளவில்லை என்றால், இதைப் புறக்கணிக்கவும்.' },
  };
  return S[['it', 'en', 'si', 'ta'].includes(lang) ? lang : 'en'];
}

function buildConfirmHtml(name, message, c) {
  const greeting = name ? `${c.hi} ${escHtml(name)},` : `${c.hi},`;
  return wrap(c.title, `
    <p style="margin:0 0 16px;font-size:15px;color:#e8dcc8;font-weight:600;">${greeting}</p>
    <p style="margin:0 0 22px;font-size:14px;color:#c9bba0;line-height:1.7;">${escHtml(c.body)}</p>
    <p style="margin:0 0 6px;font-size:13px;color:#a89070;">${escHtml(c.copy)}</p>
    <p style="margin:0;font-size:14px;color:#e8dcc8;line-height:1.7;white-space:pre-wrap;border-left:2px solid #c8a96e;padding-left:14px;">${escHtml(message)}</p>
    <p style="margin:24px 0 0;font-size:12px;color:#7d7058;">${escHtml(c.note)}</p>`);
}

function buildNewsletterHtml(name, email) {
  const nameRow = name ? `<p style="margin:0 0 4px;font-size:13px;color:#a89070;">Nome</p>
    <p style="margin:0 0 14px;font-size:15px;color:#e8dcc8;font-weight:600;">${escHtml(name)}</p>` : '';
  return wrap('Nuova iscrizione alla newsletter', `
    ${nameRow}
    <p style="margin:0 0 4px;font-size:13px;color:#a89070;">Email</p>
    <p style="margin:0;font-size:15px;color:#e8dcc8;font-weight:600;">${escHtml(email)}</p>
    <p style="margin:16px 0 0;font-size:12px;color:#7d7058;">Iscrizione da easyitaliahub.it.</p>`);
}

function parseDate(s) {
  const p = String(s).split('-');
  if (p.length !== 3) return null;
  const y = +p[0], m = +p[1], day = +p[2];
  if (!y || m < 1 || m > 12 || day < 1 || day > 31) return null;
  const d = new Date(y, m - 1, day, 0, 0, 0, 0);
  if (isNaN(d.getTime())) return null;
  if (d.getFullYear() !== y || d.getMonth() !== m - 1 || d.getDate() !== day) return null;
  return d;
}

function fmtDate(s) {
  const MONTHS = ['gen','feb','mar','apr','mag','giu','lug','ago','set','ott','nov','dic'];
  const dt = parseDate(s);
  if (!dt) return s;
  return `${dt.getDate()} ${MONTHS[dt.getMonth()]} ${dt.getFullYear()}`;
}

const REMIND = {
  en: { subjectMany: n => `Your next ${n} deadline${n > 1 ? 's' : ''} — Easy Italia Hub`, subjectNone: 'Your deadline list — Easy Italia Hub',
        title: "Your deadlines<br/><span style=\"color:#c8a96e;\">at a glance</span>",
        hi: n => n ? `Hi ${escHtml(n)},` : 'Hi,', intro: g => `${g} here are your deadlines for the <strong style=\"color:#e8dcc8;\">next 60 days</strong>.`,
        empty: 'No deadlines in the next 60 days.', overdue: d => `Overdue by ${d} days`, today: 'Today', tomorrow: 'Tomorrow', inDays: d => `In ${d} days`,
        soon: d => `In ${d} days`, btn: 'Open your Dashboard &rarr;', foot: 'You received this email because you requested it from your dashboard on',
        lang: 'en' },
  it: { subjectMany: n => `Le tue prossime ${n} scadenz${n > 1 ? 'e' : 'a'} — Easy Italia Hub`, subjectNone: 'La tua lista scadenze — Easy Italia Hub',
        title: "Le tue scadenze<br/><span style=\"color:#c8a96e;\">in un colpo d'occhio</span>",
        hi: n => n ? `Ciao ${escHtml(n)},` : 'Ciao,', intro: g => `${g} ecco le tue scadenze nei <strong style=\"color:#e8dcc8;\">prossimi 60 giorni</strong>.`,
        empty: 'Nessuna scadenza nei prossimi 60 giorni.', overdue: d => `Scaduta da ${d} gg`, today: 'Oggi', tomorrow: 'Domani', inDays: d => `Tra ${d} giorni`,
        soon: d => d === 0 ? 'Oggi' : d === 1 ? 'Domani' : `Tra ${d} gg`, btn: 'Apri la Dashboard &rarr;', foot: "Hai ricevuto questa email perché l'hai richiesta dalla tua dashboard su",
        lang: 'it' },
  si: { subjectMany: n => `ඔබගේ ඉදිරි කාලසීමා ${n} — Easy Italia Hub`, subjectNone: 'ඔබගේ කාලසීමා ලැයිස්තුව — Easy Italia Hub',
        title: "ඔබගේ කාලසීමා<br/><span style=\"color:#c8a96e;\">එක බැල්මකින්</span>",
        hi: n => n ? `ආයුබෝවන් ${escHtml(n)},` : 'ආයුබෝවන්,', intro: g => `${g} ඉදිරි දින 60 තුළ ඔබගේ කාලසීමා මෙසේය.`,
        empty: 'ඉදිරි දින 60 තුළ කාලසීමා නොමැත.', overdue: d => `දින ${d}කට ඉකුත් වී ඇත`, today: 'අද', tomorrow: 'හෙට', inDays: d => `දින ${d}කින්`,
        soon: d => d === 0 ? 'අද' : d === 1 ? 'හෙට' : `දින ${d}කින්`, btn: 'ඔබගේ Dashboard විවෘත කරන්න &rarr;', foot: 'ඔබගේ dashboard වෙතින් ඉල්ලා සිටි නිසා මෙම ඊමේලය ඔබට ලැබී ඇත:',
        lang: 'si' },
  ta: { subjectMany: n => `உங்கள் அடுத்த ${n} காலக்கெடு${n > 1 ? 'கள்' : ''} — Easy Italia Hub`, subjectNone: 'உங்கள் காலக்கெடு பட்டியல் — Easy Italia Hub',
        title: "உங்கள் காலக்கெடுகள்<br/><span style=\"color:#c8a96e;\">ஒரு பார்வையில்</span>",
        hi: n => n ? `வணக்கம் ${escHtml(n)},` : 'வணக்கம்,', intro: g => `${g} அடுத்த 60 நாட்களுக்கான உங்கள் காலக்கெடுகள் இங்கே.`,
        empty: 'அடுத்த 60 நாட்களில் காலக்கெடு எதுவும் இல்லை.', overdue: d => `${d} நாட்கள் கடந்துவிட்டது`, today: 'இன்று', tomorrow: 'நாளை', inDays: d => `${d} நாட்களில்`,
        soon: d => d === 0 ? 'இன்று' : d === 1 ? 'நாளை' : `${d} நாட்களில்`, btn: 'உங்கள் Dashboard-ஐத் திறக்கவும் &rarr;', foot: 'உங்கள் dashboard-இல் இருந்து கோரியதால் இந்த மின்னஞ்சல் உங்களுக்கு வந்தது:',
        lang: 'ta' },
};

function buildRemindHtml(name, deadlines, userLang) {
  const GOLD = '#c8a96e', BG = '#0e0b06', BG2 = '#1a130a', FG = '#e8dcc8';
  const MID = '#a89070', LOW = '#7d7058', CORAL = '#eb5939', GREEN = '#1f9d55';
  const RL = REMIND[cleanLang(userLang, 'en')];
  const greeting = RL.hi(name || '');

  const rows = deadlines.length > 0
    ? deadlines.map(d => {
        const dt = parseDate(d.date);
        const today = new Date(); today.setHours(0,0,0,0);
        const diff = dt ? Math.round((dt - today) / 86400000) : 0;
        const isPast = diff < 0, isSoon = !isPast && diff <= 7;
        const badge = isPast
          ? `<span style="background:rgba(235,89,57,.15);color:${CORAL};border:1px solid rgba(235,89,57,.3);border-radius:99px;font-size:12px;padding:3px 10px;">${RL.overdue(Math.abs(diff))}</span>`
          : isSoon
            ? `<span style="background:rgba(235,89,57,.15);color:${CORAL};border:1px solid rgba(235,89,57,.3);border-radius:99px;font-size:12px;padding:3px 10px;">${RL.soon(diff)}</span>`
            : `<span style="background:rgba(31,157,85,.12);color:${GREEN};border:1px solid rgba(31,157,85,.28);border-radius:99px;font-size:12px;padding:3px 10px;">${RL.inDays(diff)}</span>`;
        return `<tr><td style="padding:12px 0;border-bottom:1px solid rgba(125,112,88,.12);">
          <table width="100%" cellpadding="0" cellspacing="0">
            <tr><td style="font-size:15px;color:${FG};font-weight:600;">${escHtml(d.title)}</td>
                <td align="right" style="white-space:nowrap;padding-left:12px;">${badge}</td></tr>
            <tr><td colspan="2" style="font-size:12px;color:${LOW};padding-top:3px;">${fmtDate(d.date)}${d.note ? ' · ' + escHtml(d.note) : ''}</td></tr>
          </table></td></tr>`;
      }).join('')
    : `<tr><td style="padding:18px 0;color:${MID};font-size:14px;text-align:center;">${RL.empty}</td></tr>`;

  return `<!DOCTYPE html><html lang="${RL.lang}">
<head><meta charset="UTF-8"/><meta name="viewport" content="width=device-width,initial-scale=1"/></head>
<body style="margin:0;padding:0;background:#080604;font-family:system-ui,-apple-system,sans-serif;">
<table width="100%" cellpadding="0" cellspacing="0" style="background:#080604;">
  <tr><td align="center" style="padding:32px 16px;">
    <table width="600" cellpadding="0" cellspacing="0" style="max-width:600px;width:100%;">
      <tr><td style="background:linear-gradient(135deg,${BG} 0%,#1c150a 100%);border-radius:16px 16px 0 0;padding:36px 40px 28px;border-top:3px solid ${GOLD};">
        <p style="margin:0 0 4px;font-size:12px;color:${LOW};letter-spacing:.1em;text-transform:uppercase;">Easy Italia Hub</p>
        <h1 style="margin:0;font-size:24px;font-weight:700;color:${FG};line-height:1.3;">${RL.title}</h1>
      </td></tr>
      <tr><td style="background:${BG2};padding:28px 40px;border:1px solid rgba(125,112,88,.18);border-top:none;">
        <p style="margin:0 0 20px;font-size:14px;color:${MID};line-height:1.7;">${RL.intro(greeting)}</p>
        <table width="100%" cellpadding="0" cellspacing="0">${rows}</table>
        <div style="margin-top:28px;text-align:center;">
          <a href="https://easyitaliahub.it/dashboard" style="display:inline-block;background:${GOLD};color:#0e0b06;text-decoration:none;font-weight:700;font-size:14px;padding:13px 30px;border-radius:99px;">${RL.btn}</a>
        </div>
      </td></tr>
      <tr><td style="background:${BG};border-radius:0 0 16px 16px;padding:18px 40px;border:1px solid rgba(125,112,88,.12);border-top:none;text-align:center;">
        <p style="margin:0;font-size:11px;color:${LOW};line-height:1.7;">${RL.foot} <a href="https://easyitaliahub.it" style="color:${GOLD};text-decoration:none;">easyitaliahub.it</a>.</p>
      </td></tr>
    </table>
  </td></tr>
</table></body></html>`;
}
