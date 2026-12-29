// ─────────────────────────────────────────────────────────────
// Easy Italia Hub — promemoria email automatici sulle scadenze.
// Cron Vercel (giornaliero): trova le scadenze a 30, 7 e 1 giorni e
// invia una email al proprietario. Vercel autentica con CRON_SECRET.
// Env: SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY, RESEND_API_KEY, CRON_SECRET.
// ─────────────────────────────────────────────────────────────
'use strict';

const { serviceHeaders } = require('./_security');

const SB_URL = process.env.SUPABASE_URL;
const SB_KEY = process.env.SUPABASE_SERVICE_ROLE_KEY;
const RESEND = process.env.RESEND_API_KEY;
const FROM = 'Easy Italia Hub <promemoria@easyitaliahub.it>';
const OFFSETS = [30, 7, 1]; // giorni al termine per cui avvisiamo

const D = {
  en: {
    months: ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'],
    title: '⏰ Deadline reminders', intro: 'These deadlines saved in your Dashboard are coming up:',
    open: 'Open your Dashboard →',
    foot: 'You receive this email because you saved deadlines on Easy Italia Hub with reminders on. Always check dates and requirements on the official source.',
    tomorrow: 'tomorrow', inDays: d => `in ${d} days`,
    subjTomorrow: '⏰ Deadline tomorrow — check your Dashboard', subjSoon: '⏰ Upcoming deadlines on Easy Italia Hub',
    pushTomorrow: '⏰ Deadline tomorrow!', deadline: 'Deadline', deadlines: 'deadlines', coming: 'coming up', pushIn: 'tomorrow',
  },
  it: {
    months: ['gen', 'feb', 'mar', 'apr', 'mag', 'giu', 'lug', 'ago', 'set', 'ott', 'nov', 'dic'],
    title: '⏰ Promemoria scadenze', intro: 'Queste scadenze salvate nella tua Dashboard si stanno avvicinando:',
    open: 'Apri la tua Dashboard →',
    foot: 'Ricevi questa email perché hai salvato scadenze su Easy Italia Hub con promemoria attivi. Verifica sempre date e requisiti sulla fonte ufficiale.',
    tomorrow: 'domani', inDays: d => `tra ${d} giorni`,
    subjTomorrow: '⏰ Scadenza domani — controlla la tua Dashboard', subjSoon: '⏰ Scadenze in arrivo su Easy Italia Hub',
    pushTomorrow: '⏰ Scadenza domani!', deadline: 'Scadenza', deadlines: 'scadenze', coming: 'in arrivo', pushIn: 'domani',
  },
  si: {
    months: ['ජන', 'පෙබ', 'මාර්', 'අප්‍රේ', 'මැයි', 'ජූනි', 'ජූලි', 'අගෝ', 'සැප්', 'ඔක්', 'නොවැ', 'දෙසැ'],
    title: '⏰ කාලසීමා මතක් කිරීම්', intro: 'ඔබගේ Dashboard-හි සුරකින ලද මෙම කාලසීමා ආසන්න වෙමින් පවතී:',
    open: 'ඔබගේ Dashboard විවෘත කරන්න →',
    foot: 'ඔබ Easy Italia Hub-හි මතක් කිරීම් සමඟ කාලසීමා සුරකින ලද නිසා මෙම ඊමේලය ඔබට ලැබේ. සැමවිටම නිල මූලාශ්‍රයේ දින සහ අවශ්‍යතා පරීක්ෂා කරන්න.',
    tomorrow: 'හෙට', inDays: d => `දින ${d}කින්`,
    subjTomorrow: '⏰ කාලසීමාව හෙට — ඔබගේ Dashboard පරීක්ෂා කරන්න', subjSoon: '⏰ Easy Italia Hub-හි ඉදිරි කාලසීමා',
    pushTomorrow: '⏰ කාලසීමාව හෙට!', deadline: 'කාලසීමාව', deadlines: 'කාලසීමා', coming: 'ඉදිරියේ', pushIn: 'හෙට',
  },
  ta: {
    months: ['ஜன', 'பிப்', 'மார்', 'ஏப்', 'மே', 'ஜூன்', 'ஜூலை', 'ஆக', 'செப்', 'அக்', 'நவ', 'டிச'],
    title: '⏰ காலக்கெடு நினைவூட்டல்கள்', intro: 'உங்கள் Dashboard-இல் சேமித்த இந்தக் காலக்கெடுகள் வரவிருக்கின்றன:',
    open: 'உங்கள் Dashboard-ஐத் திறக்கவும் →',
    foot: 'Easy Italia Hub-இல் நினைவூட்டல்களுடன் காலக்கெடுகளைச் சேமித்ததால் இந்த மின்னஞ்சல் உங்களுக்கு வந்தது. எப்போதும் அதிகாரப்பூர்வ ஆதாரத்தில் தேதிகள் மற்றும் தேவைகளைச் சரிபார்க்கவும்.',
    tomorrow: 'நாளை', inDays: d => `${d} நாட்களில்`,
    subjTomorrow: '⏰ காலக்கெடு நாளை — உங்கள் Dashboard-ஐப் பார்க்கவும்', subjSoon: '⏰ Easy Italia Hub-இல் வரவிருக்கும் காலக்கெடுகள்',
    pushTomorrow: '⏰ காலக்கெடு நாளை!', deadline: 'காலக்கெடு', deadlines: 'காலக்கெடுகள்', coming: 'வரவிருக்கின்றன', pushIn: 'நாளை',
  },
};
function langOf(v) { return ['it', 'en', 'si', 'ta'].includes(v) ? v : 'en'; }

function ymd(daysFromNow) {
  const d = new Date(Date.now() + daysFromNow * 86400000);
  return d.toISOString().slice(0, 10);
}

async function sb(path) {
  const r = await fetch(`${SB_URL}/rest/v1/${path}`, {
    headers: serviceHeaders(SB_KEY),
  });
  if (!r.ok) throw new Error(`supabase ${r.status}`);
  return r.json();
}

async function userInfo(id) {
  const r = await fetch(`${SB_URL}/auth/v1/admin/users/${id}`, {
    headers: serviceHeaders(SB_KEY),
  });
  if (!r.ok) return null;
  const u = await r.json();
  return u && u.email ? { email: u.email, lang: langOf(u.user_metadata && u.user_metadata.lang) } : null;
}

function fmtDate(iso, T) {
  const [y, m, d] = iso.split('-');
  return `${+d} ${T.months[+m - 1]} ${y}`;
}

function buildHtml(rows, T) {
  const items = rows.map((r) =>
    `<tr><td style="padding:8px 12px;border-bottom:1px solid #eee"><strong>${r.title}</strong>${r.note ? `<br/><span style="color:#777;font-size:13px">${r.note}</span>` : ''}</td>` +
    `<td style="padding:8px 12px;border-bottom:1px solid #eee;white-space:nowrap">${fmtDate(r.date, T)}</td>` +
    `<td style="padding:8px 12px;border-bottom:1px solid #eee;white-space:nowrap;color:${r.days <= 1 ? '#c0392b' : r.days <= 7 ? '#b9772a' : '#555'}">${r.days === 1 ? T.tomorrow : T.inDays(r.days)}</td></tr>`
  ).join('');
  return `<div style="font-family:sans-serif;max-width:560px;margin:0 auto;color:#1c1a17">` +
    `<h2 style="color:#9a7d45">${T.title}</h2>` +
    `<p>${T.intro}</p>` +
    `<table style="border-collapse:collapse;width:100%">${items}</table>` +
    `<p style="margin-top:18px"><a href="https://easyitaliahub.it/dashboard" style="color:#9a7d45">${T.open}</a></p>` +
    `<p style="color:#999;font-size:12px;margin-top:24px">${T.foot}</p></div>`;
}

// Eseguito dal cron via api/email.js (GET autenticato). Vedi vercel.json.
const { battito } = require('./_battito');

module.exports.run = async (req, res) => {
  if (!SB_URL || !SB_KEY || !RESEND) return res.status(200).json({ demo: true });

  try {
    const dates = OFFSETS.map(ymd);
    // La colonna si chiama `date`. Cercava `due_date`, che nella tabella non
    // esiste: PostgREST rispondeva 400, l'errore finiva nel catch qui sotto e
    // il promemoria falliva ogni giorno senza che nessuno se ne accorgesse.
    // Nessun avviso e' mai partito.
    const rows = await sb(`deadlines?select=user_id,title,note,date&date=in.(${dates.join(',')})&order=date`);

    // La scadenza del permesso non sta fra le scadenze: sta nella sua tabella,
    // e in dashboard l'abbiamo appena unita alle altre. Se non entrasse anche
    // qui, l'unica scadenza che se scade non si recupera sarebbe l'unica per
    // cui non arriva l'avviso.
    let perm = [];
    try {
      perm = await sb(`permesso_practices?select=user_id,tipo,scadenza&scadenza=in.(${dates.join(',')})`);
    } catch (e) { perm = []; }
    for (const p of perm) {
      rows.push({ user_id: p.user_id, title: 'Permesso di soggiorno' + (p.tipo ? ' — ' + p.tipo : ''),
                  note: '', date: p.scadenza });
    }
    if (!rows.length) { await battito('scadenze'); return res.status(200).json({ ok: true, sent: 0 }); }

    const today = ymd(0);
    rows.sort((a, b) => (a.date < b.date ? -1 : a.date > b.date ? 1 : 0));
    const byUser = new Map();
    for (const r of rows) {
      r.days = Math.round((new Date(r.date) - new Date(today)) / 86400000);
      if (!byUser.has(r.user_id)) byUser.set(r.user_id, []);
      byUser.get(r.user_id).push(r);
    }

    // web-push: chiavi da env oppure da app_secrets (tabella leggibile solo
    // dal service role — RLS senza policy). Senza chiavi: solo email.
    let webpush = null;
    try {
      let pub = process.env.VAPID_PUBLIC_KEY, priv = process.env.VAPID_PRIVATE_KEY;
      if (!pub || !priv) {
        const rows = await sb('app_secrets?select=key,value&key=in.(vapid_public,vapid_private)');
        for (const r of rows) { if (r.key === 'vapid_public') pub = r.value; if (r.key === 'vapid_private') priv = r.value; }
      }
      if (pub && priv) {
        webpush = require('web-push');
        webpush.setVapidDetails('mailto:info@easyitaliahub.it', pub, priv);
      }
    } catch (e) { webpush = null; }

    let sent = 0, pushed = 0;
    for (const [uid, list] of byUser) {
      const info = await userInfo(uid);
      if (!info) continue;
      const T = D[info.lang];
      if (webpush) {
        try {
          const subs = await sb(`push_subscriptions?select=endpoint,p256dh,auth&user_id=eq.${uid}`);
          const next = list[0];
          const payload = JSON.stringify({
            title: next.days <= 1 ? T.pushTomorrow : `⏰ ${list.length > 1 ? list.length + ' ' + T.deadlines : T.deadline} ${T.coming}`,
            body: `${next.title} — ${next.days === 1 ? T.pushIn : T.inDays(next.days)}${list.length > 1 ? ` (+${list.length - 1})` : ''}`,
            url: '/dashboard', tag: 'eih-deadline',
          });
          for (const su of subs) {
            try {
              await webpush.sendNotification({ endpoint: su.endpoint, keys: { p256dh: su.p256dh, auth: su.auth } }, payload);
              pushed++;
            } catch (err) {
              // 404/410 = abbonamento morto: pulizia
              if (err.statusCode === 404 || err.statusCode === 410) {
                await fetch(`${SB_URL}/rest/v1/push_subscriptions?endpoint=eq.${encodeURIComponent(su.endpoint)}`, {
                  method: 'DELETE', headers: serviceHeaders(SB_KEY),
                });
              }
            }
          }
        } catch (e) { /* le push non devono mai bloccare le email */ }
      }
      const email = info.email;
      const r = await fetch('https://api.resend.com/emails', {
        method: 'POST',
        headers: { Authorization: `Bearer ${RESEND}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({
          from: FROM, to: [email],
          subject: list.some((x) => x.days <= 1) ? T.subjTomorrow : T.subjSoon,
          html: buildHtml(list, T),
        }),
      });
      if (r.ok) sent++;
    }
    // Il lavoro e' arrivato in fondo: lo si dice a chi sorveglia. Se il ping
    // non arriva all'ora prevista, l'avviso parte da solo.
    await battito('scadenze');
    return res.status(200).json({ ok: true, users: byUser.size, sent, pushed });
  } catch (e) {
    // Fallire in silenzio con un 200 e' esattamente com'era prima: chi
    // sorveglia deve saperlo subito, non fra tre giorni.
    await battito('scadenze', 'fail');
    return res.status(200).json({ ok: false, error: String(e.message || e) });
  }
};
