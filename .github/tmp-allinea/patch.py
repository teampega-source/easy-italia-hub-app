#!/usr/bin/env python3
# Aggiorna INSTALLA.sql (aggiunge migration-015) e la documentazione.
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

SETUP_BLOCK = '''## 0) STATO ATTUALE — progetto nuovo collegato

Il vecchio progetto `lmbkskjezffizvivnqyc` e stato cancellato. Il sito ora usa il progetto **`zgreknijkisqfrfattgn`** (regione `eu-central-1`), gia configurato:

- `supabase/INSTALLA.sql` (001-015) eseguito: tabelle, RLS, viste statistiche e bucket `documents`.
- Variabili Vercel aggiornate: `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY` (piu `CRON_SECRET`, `VAPID_PUBLIC_KEY`, `VAPID_PRIVATE_KEY`).
- Auth: Site URL `https://easyitaliahub.it`, Redirect URLs `https://easyitaliahub.it/**`.

Se un giorno serve un progetto nuovo, segui i passi qui sotto.

1. **Crea un nuovo progetto** su <https://supabase.com/dashboard> -> **New project**. Regione **Frankfurt (eu-central-1)**, piano **Free**. Salva la password del database.
2. **Installa tutto il database**: **SQL Editor** -> **New query** -> incolla tutto [`supabase/INSTALLA.sql`](supabase/INSTALLA.sql) -> **Run**. Un solo file: schema + migrazioni 001-015 + viste statistiche + bucket `documents`. Attendi `Success`.
3. **Copia le chiavi** da **Settings -> API Keys** (o **Settings -> API**): **Project URL**, chiave **pubblica** (`anon` / `publishable`) e chiave **segreta** (`service_role` / `secret`, in **Secret keys**).
4. **Aggiorna Vercel**: Project -> **Settings -> Environment Variables**, tutti gli ambienti:

   | Nome | Valore |
   |---|---|
   | `SUPABASE_URL` | Project URL |
   | `SUPABASE_ANON_KEY` | chiave pubblica (`anon` / `publishable`) |
   | `SUPABASE_SERVICE_ROLE_KEY` | chiave segreta (`service_role` / `secret`) |

   Poi **Deployments -> ultimo deployment -> ... -> Redeploy**.

5. **Controlla**: <https://easyitaliahub.it/api/salute> deve rispondere `"ok":true` con `"supabase":"ok"`; <https://easyitaliahub.it/api/config> deve mostrare il nuovo `"url"`.

Nel nuovo progetto, in **Authentication -> URL Configuration**: Site URL `https://easyitaliahub.it`, Redirect URLs `https://easyitaliahub.it/**`. Per le email di registrazione configura anche l'SMTP di Resend (host `smtp.resend.com`, porta 465, utente `resend`) e, se vuoi, Cloudflare Turnstile.

> Non incollare le chiavi in chat o nel repository: inseriscile solo su Vercel.
> La chiave segreta vale solo lato server (funzioni `api/`), mai nel browser.
> Le chiavi VAPID per le notifiche push stanno nelle variabili Vercel `VAPID_PUBLIC_KEY` / `VAPID_PRIVATE_KEY` (usate da `api/`).

'''

def rw(rel, fn):
    p = ROOT / rel
    s = p.read_text(encoding="utf-8")
    s2 = fn(s)
    if s2 is not None and s2 != s:
        p.write_text(s2, encoding="utf-8")
        print("aggiornato", rel)

mig = (ROOT / "supabase/migration-015-allineamento-bacheche.sql").read_text(encoding="utf-8")

def installa(s):
    old = "schema.sql + tutte le migrazioni 001-014, in ordine."
    if old in s:
        s = s.replace(old, "schema.sql + tutte le migrazioni 001-015, in ordine.", 1)
    if "migration-015" not in s:
        if not s.endswith("\n"):
            s += "\n"
        s += ("\n\n-- ═══════════════════════════════════════════════════════════════\n"
              "-- PARTE: migration-015 - allineamento bacheche (lavoro, forum, risposte)\n"
              "-- ═══════════════════════════════════════════════════════════════\n") + mig
    return s
rw("supabase/INSTALLA.sql", installa)

def setup(s):
    a = s.find("## 0) RIPRISTINO RAPIDO")
    b = s.find("---\n\n> **Stato attuale:**")
    if a > 0 and b > a:
        s = s[:a] + SETUP_BLOCK + s[b:]
    return s.replace("001-014", "001-015")
rw("SUPABASE-SETUP.md", setup)

def resume(s):
    old = "- **Supabase** — progetto `lmbkskjezffizvivnqyc` ACTIVE_HEALTHY (Postgres 17, eu-west-1): 12 tabelle tutte con RLS, bucket `documents` privato, advisor security a zero. **Tabelle a 0 righe: nessun utente reale ancora.**"
    new = "- **Supabase** — progetto `zgreknijkisqfrfattgn` ACTIVE_HEALTHY (Postgres 17, eu-central-1) dal 27/12/2026: 22 tabelle tutte con RLS, bucket `documents` privato, migrazioni 001-015 (allineamento bacheca lavoro, forum e risposte). Chiavi nelle variabili Vercel. **Tabelle a 0 righe: nessun utente reale ancora.**"
    if old in s:
        s = s.replace(old, new, 1)
    old2 = "- **Stripe** — `abbonamenti.html` è vetrina; flusso reale richiede `STRIPE_SECRET_KEY` + `STRIPE_WEBHOOK_SECRET`."
    new2 = old2 + "\n- **Supabase, da completare (dati dell'utente):** `TURNSTILE_SECRET_KEY` (captcha Auth), SMTP Resend in Supabase (email di registrazione), Google OAuth (client id/secret), secret GitHub Actions `CRON_SECRET` per la newsletter del lunedì, credenziali n8n aggiornate al nuovo progetto."
    if old2 in s and "da completare (dati dell'utente)" not in s:
        s = s.replace(old2, new2, 1)
    return s
rw("RESUME.md", resume)

def security(s):
    old = "- **Da fare:** eseguire `migration-012-hardening.sql` nel SQL Editor del progetto\n  `lmbkskjezffizvivnqyc`. Verifica:"
    new = "- **Fatto** nel nuovo progetto `zgreknijkisqfrfattgn` (27/12/2026):\n  `INSTALLA.sql` 001-015 applicato, `migration-012-hardening.sql` compresa. Verifica:"
    if old in s:
        s = s.replace(old, new, 1)
    return s
rw("SECURITY.md", security)

def n8n(s):
    old = "1. Applica `supabase/migration-012-hardening.sql` nel SQL Editor del progetto\n   `lmbkskjezffizvivnqyc`. Crea `content_calendar`, `news_items`, le colonne\n   newsletter e i vincoli UNIQUE per gli upsert."
    new = "1. Sul nuovo progetto `zgreknijkisqfrfattgn` le tabelle `content_calendar` e\n   `news_items` esistono gia (create da `supabase/INSTALLA.sql`, 001-015).\n   Se importi i workflow su un altro progetto, applica prima `INSTALLA.sql`\n   (oppure `migration-012-hardening.sql`)."
    if old in s:
        s = s.replace(old, new, 1)
    old2 = "supabase-creds        → Supabase URL + Service Role Key (solo server)"
    new2 = "supabase-creds        → Supabase URL (nuovo progetto zgreknijkisqfrfattgn) + Service Role Key (solo server)"
    if old2 in s:
        s = s.replace(old2, new2, 1)
    return s
rw("scripts/n8n/README.md", n8n)
print("fatto")
