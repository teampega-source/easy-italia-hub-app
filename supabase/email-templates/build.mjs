/* Ricompone i template email di Supabase Auth dalle quattro lingue.
   Uso:
     node supabase/email-templates/build.mjs            # crea dist/
     node supabase/email-templates/build.mjs --check    # confronta con Supabase
     SUPABASE_ACCESS_TOKEN=... node supabase/email-templates/build.mjs --apply

   SUPABASE_PROJECT_REF e' facoltativo (default zgreknijkisqfrfattgn).
   Il token resta in una variabile d'ambiente o nei secret del progetto:
   non va mai scritto in un file. */
import { readdir, readFile, writeFile, mkdir, rm } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.dirname(fileURLToPath(import.meta.url));
const SRC = path.join(ROOT, 'templates');
const DIST = path.join(ROOT, 'dist');
const LINGUE = ['it', 'si', 'ta', 'en']; // l'inglese resta nel ramo {{ else }}
const REF = process.env.SUPABASE_PROJECT_REF || 'zgreknijkisqfrfattgn';
const TOKEN = process.env.SUPABASE_ACCESS_TOKEN || '';
const args = new Set(process.argv.slice(2));

async function leggi(file) {
  const t = await readFile(file, 'utf8');
  return t.replace(/\r\n/g, '\n').replace(/\s+$/, '');
}

function unisci(parti) {
  return `{{ if eq .Data.lang "it" }}${parti.it}{{ else if eq .Data.lang "si" }}${parti.si}{{ else if eq .Data.lang "ta" }}${parti.ta}{{ else }}${parti.en}{{ end }}`;
}

async function genera() {
  const nomi = (await readdir(SRC, { withFileTypes: true }))
    .filter(d => d.isDirectory())
    .map(d => d.name)
    .sort();
  if (!nomi.length) throw new Error('Nessun template in ' + SRC);
  const config = {};
  await rm(DIST, { recursive: true, force: true });
  await mkdir(DIST, { recursive: true });
  for (const nome of nomi) {
    const out = {};
    for (const tipo of ['subject', 'body']) {
      const parti = {};
      for (const lang of LINGUE) {
        const file = path.join(SRC, nome, lang, tipo === 'subject' ? 'subject.txt' : 'body.html');
        const testo = await leggi(file);
        if (!testo.trim()) throw new Error(`File vuoto: ${file}`);
        if (testo.includes('{{ if eq .Data.lang')) throw new Error(`File gia' condizionale: ${file}`);
        parti[lang] = testo;
      }
      out[tipo] = unisci(parti);
    }
    config['mailer_subjects_' + nome] = out.subject;
    config['mailer_templates_' + nome + '_content'] = out.body;
    await writeFile(path.join(DIST, nome + '.subject.txt'), out.subject, 'utf8');
    await writeFile(path.join(DIST, nome + '.content.html'), out.body, 'utf8');
  }
  await writeFile(path.join(DIST, 'auth-config.json'), JSON.stringify(config, null, 2) + '\n', 'utf8');
  return config;
}

async function remoto(metodo, corpo) {
  if (!TOKEN) throw new Error('Serve SUPABASE_ACCESS_TOKEN (secret del progetto, mai nel repository).');
  const r = await fetch(`https://api.supabase.com/v1/projects/${REF}/config/auth`, {
    method: metodo,
    headers: {
      Authorization: 'Bearer ' + TOKEN,
      'Content-Type': 'application/json',
      'User-Agent': 'curl/8.5.0'
    },
    body: corpo ? JSON.stringify(corpo) : undefined
  });
  if (!r.ok) throw new Error(`Supabase ${metodo} ${r.status}: ${(await r.text()).slice(0, 300)}`);
  return r.json();
}

const config = await genera();
const chiavi = Object.keys(config);
if (args.has('--check')) {
  const live = await remoto('GET');
  let diverse = 0;
  for (const k of chiavi) {
    if ((live[k] || '').trimEnd() !== config[k]) {
      console.log('DIVERSO', k);
      diverse++;
    }
  }
  console.log(diverse ? `${diverse} campi diversi da Supabase.` : `OK: ${chiavi.length} campi uguali a Supabase.`);
  if (diverse) process.exitCode = 1;
} else if (args.has('--apply')) {
  await remoto('PATCH', config);
  console.log(`Aggiornati ${chiavi.length} campi in Supabase (${REF}).`);
} else {
  console.log(`Creati ${chiavi.length} campi in ${path.relative(process.cwd(), DIST) || DIST}.`);
}
