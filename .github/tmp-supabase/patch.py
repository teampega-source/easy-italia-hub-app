import pathlib

def patch(path, pairs):
    p = pathlib.Path(path)
    t = p.read_text(encoding='utf-8')
    for old, new in pairs:
        assert old in t, (path, old[:70])
        if isinstance(new, list):
            t = t.replace(old, new[0])
        else:
            t = t.replace(old, new, 1)
    p.write_text(t, encoding='utf-8')

patch('api/_security.js', [
("function validEmail(value) {", """/* Header per le chiamate server -> Supabase con la chiave di servizio.
   Le chiavi nuove (sb_secret_...) non sono JWT: Supabase le vuole SOLO su
   `apikey`. Le vecchie chiavi service_role (eyJ...) vogliono anche
   Authorization: Bearer. */
function serviceHeaders(key) {
  const h = { apikey: key };
  if (!String(key || '').startsWith('sb_')) h.Authorization = `Bearer ${key}`;
  return h;
}

function validEmail(value) {"""),
("module.exports = {\n  SITE,", "module.exports = {\n  SITE,\n  serviceHeaders,"),
])

patch('api/newsletter.js', [
("isSameOrigin, validEmail, text,", "isSameOrigin, validEmail, serviceHeaders, text,"),
("'apikey': SUPABASE_KEY, 'Authorization': `Bearer ${SUPABASE_KEY}`,", "...serviceHeaders(SUPABASE_KEY),"),
])

patch('api/stripe-webhook.js', [
("const crypto = require('crypto');\n", "const crypto = require('crypto');\nconst { serviceHeaders } = require('./_security');\n"),
("'apikey': SUPABASE_SERVICE_KEY,\n    'Authorization': `Bearer ${SUPABASE_SERVICE_KEY}`,", "...serviceHeaders(SUPABASE_SERVICE_KEY),"),
])

patch('api/flights.js', [
("const { isRateLimited, clientIp } = require('./_ratelimit');\n", "const { isRateLimited, clientIp } = require('./_ratelimit');\nconst { serviceHeaders } = require('./_security');\n"),
("'apikey': SUPABASE_SERVICE_KEY,\n        'Authorization': `Bearer ${SUPABASE_SERVICE_KEY}`,", ["...serviceHeaders(SUPABASE_SERVICE_KEY),"]),
])

patch('api/flight-digest.js', [
("'use strict';\n", "'use strict';\n\nconst { serviceHeaders } = require('./_security');\n"),
("'apikey': SUPABASE_SERVICE_KEY,\n        'Authorization': `Bearer ${SUPABASE_SERVICE_KEY}`,", "...serviceHeaders(SUPABASE_SERVICE_KEY),"),
])

patch('api/fx.js', [
("const { isRateLimited, clientIp } = require('./_ratelimit');", "const { isRateLimited, clientIp } = require('./_ratelimit');\nconst { serviceHeaders } = require('./_security');"),
("'apikey': key,\n          'Authorization': 'Bearer ' + key,", "...serviceHeaders(key),"),
])

patch('api/_digest.js', [
("'use strict';\n", "'use strict';\n\nconst { serviceHeaders } = require('./_security');\n"),
("{ apikey: SB_KEY, Authorization: `Bearer ${SB_KEY}` }", ["serviceHeaders(SB_KEY)"]),
])

patch('api/_newsletter-digest.js', [
("logError } = require('./_security');", "logError, serviceHeaders } = require('./_security');"),
("{ apikey: SB_KEY, Authorization: `Bearer ${SB_KEY}` }", ["serviceHeaders(SB_KEY)"]),
])

patch('api/visite.mjs', [
("function limitato(ip, now) {", """/* Chiave nuova (sb_secret_...) = solo header apikey; vecchia service_role (eyJ...)
   = apikey + Authorization: Bearer. */
function serviceHeaders(key) {
  const h = { apikey: key };
  if (!String(key || '').startsWith('sb_')) h.Authorization = `Bearer ${key}`;
  return h;
}

function limitato(ip, now) {"""),
("        apikey: SERVICE_KEY,\n        Authorization: `Bearer ${SERVICE_KEY}`,", "        ...serviceHeaders(SERVICE_KEY),"),
])

patch('supabase/schema.sql', [
("  due_date    date not null,", "  date        date not null,"),
("create index if not exists idx_deadlines_due_date on public.deadlines(due_date);", "create index if not exists idx_deadlines_date on public.deadlines(date);"),
("alter table public.flight_subscribers enable row level security;\ncreate trigger set_flight_subscribers_updated_at", "alter table public.flight_subscribers enable row level security;\ndrop trigger if exists set_flight_subscribers_updated_at on public.flight_subscribers;\ncreate trigger set_flight_subscribers_updated_at"),
])

p = pathlib.Path('SUPABASE-SETUP.md')
t = p.read_text(encoding='utf-8')
pairs = [
("> **Stato attuale:** questa è una fase **preparatoria**.", """---

## 0) RIPRISTINO RAPIDO — il progetto Supabase non esiste piu

Il progetto `lmbkskjezffizvivnqyc` e stato cancellato: il suo indirizzo non esiste piu in DNS. Per questo login, registrazione, newsletter, contatore visite e `/api/salute` non funzionano. Solo il proprietario dell'account Supabase puo creare il nuovo progetto.

1. **Crea un nuovo progetto** su <https://supabase.com/dashboard> -> **New project**. Nome `easy-italia-hub`, Region **Frankfurt (eu-central-1)**, piano **Free**. Salva la password del database.
2. **Installa tutto il database**: **SQL Editor** -> **New query** -> incolla tutto [`supabase/INSTALLA.sql`](supabase/INSTALLA.sql) -> **Run**. Un solo file: schema + migrazioni 001-013 + viste statistiche + bucket `documents`. Attendi `Success`.
3. **Copia le chiavi** da **Settings -> API Keys** (o **Settings -> API**): **Project URL**, chiave **pubblica** (`anon` / `publishable`) e chiave **segreta** (`service_role` / `secret`, in **Secret keys**).
4. **Aggiorna Vercel**: Project -> **Settings -> Environment Variables**, tutti gli ambienti:

   | Nome | Valore |
   |---|---|
   | `SUPABASE_URL` | Project URL |
   | `SUPABASE_ANON_KEY` | chiave pubblica (`anon` / `publishable`) |
   | `SUPABASE_SERVICE_ROLE_KEY` | chiave segreta (`service_role` / `secret`) |

   Poi **Deployments -> ultimo deployment -> ... -> Redeploy**.

5. **Controlla**: <https://easyitaliahub.it/api/salute> deve rispondere `"ok":true` con `"supabase":"ok"`; <https://easyitaliahub.it/api/config> deve mostrare il nuovo `"url"`.

Nel nuovo progetto, in **Authentication -> URL Configuration**: Site URL `https://easyitaliahub.it`, Redirect URLs `https://easyitaliahub.it/**`.

> Non incollare le chiavi in chat o nel repository: inseriscile solo su Vercel.
> La chiave segreta vale solo lato server (funzioni `api/`), mai nel browser.
> Se usi le notifiche push, reinserisci le righe `vapid_public` e `vapid_private` nella tabella `app_secrets` del nuovo progetto.

---

> **Stato attuale:** questa e una fase **preparatoria**."""),
("3. Aggiungi **due** variabili", "3. Aggiungi **tre** variabili"),
("| `SUPABASE_ANON_KEY` | la chiave **`anon` `public`** del passo 4 |\n\n4. Clicca **Save**.", "| `SUPABASE_ANON_KEY` | la chiave **`anon` `public`** del passo 4 |\n| `SUPABASE_SERVICE_ROLE_KEY` | la chiave **`service_role`** (solo server) del passo 4 |\n\n4. Clicca **Save**."),
("> **Nomi esatti da impostare:** `SUPABASE_URL` e `SUPABASE_ANON_KEY`.", "> **Nomi esatti da impostare:** `SUPABASE_URL`, `SUPABASE_ANON_KEY` e `SUPABASE_SERVICE_ROLE_KEY`."),
("- [ ] **2.** `supabase/schema.sql` eseguito nel SQL Editor -> *Success*", "- [ ] **2.** `supabase/INSTALLA.sql` eseguito nel SQL Editor -> *Success* (oppure `schema.sql` + migrazioni 001-013 in ordine)"),
("- [ ] **5.** Su Vercel: aggiunte `SUPABASE_URL` e `SUPABASE_ANON_KEY` (tutti gli ambienti) + **Redeploy**", "- [ ] **5.** Su Vercel: aggiunte `SUPABASE_URL`, `SUPABASE_ANON_KEY` e `SUPABASE_SERVICE_ROLE_KEY` (tutti gli ambienti) + **Redeploy**"),
("**Variabili d'ambiente da impostare ORA:** `SUPABASE_URL`, `SUPABASE_ANON_KEY`.", "**Variabili d'ambiente da impostare ORA:** `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY`."),
("- `supabase/schema.sql` — lo schema completo del database (tabelle, trigger, sicurezza RLS).\n- `SUPABASE-SETUP.md` — questa guida.", "- `supabase/schema.sql` — lo schema completo del database (tabelle, trigger, sicurezza RLS).\n- `supabase/INSTALLA.sql` — tutto in un file: schema + migrazioni 001-013 (per un progetto nuovo).\n- `SUPABASE-SETUP.md` — questa guida."),
]
for old, new in pairs:
    assert old in t, old[:70]
    t = t.replace(old, new, 1)
p.write_text(t, encoding='utf-8')
print('patch ok')
