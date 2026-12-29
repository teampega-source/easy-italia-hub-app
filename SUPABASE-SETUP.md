# Easy Italia Hub — Setup Supabase

Guida passo-passo per attivare il database **Supabase** (account reali: autenticazione + dati utente) per Easy Italia Hub.

---

## 0) STATO ATTUALE — progetto nuovo collegato

Il vecchio progetto `lmbkskjezffizvivnqyc` e stato cancellato. Il sito ora usa il progetto **`zgreknijkisqfrfattgn`** (regione `eu-central-1`), gia configurato:

- `supabase/INSTALLA.sql` (001-016) eseguito: tabelle, RLS, viste statistiche e bucket `documents`.
- Variabili Vercel aggiornate: `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY` (piu `CRON_SECRET`, `VAPID_PUBLIC_KEY`, `VAPID_PRIVATE_KEY`).
- Auth: Site URL `https://easyitaliahub.it`, Redirect URLs solo le pagine reali del sito, senza `**` (vedi punto 9).
- Ambiente di gestione: `https://easyitaliahub.it/gestione` (solo titolare e collaboratori in `admin_emails`).
- Recupero password: pagina `https://easyitaliahub.it/reimposta-password` (link “Password dimenticata” in tutti i moduli di accesso).
- Accesso con Google: Supabase → Authentication → Providers → Google, con Client ID e Client Secret di Google Cloud; redirect URI `https://zgreknijkisqfrfattgn.supabase.co/auth/v1/callback`.
- Verifica anti-bot (Cloudflare Turnstile): widget montato su registrazione, accesso, link via email, recupero password e `/gestione`; il browser invia il token a Supabase Auth. Attiva in Supabase dal 28/12/2026: **Authentication → Attack Protection → CAPTCHA**, provider **Turnstile**, Secret key = `TURNSTILE_SECRET_KEY` (secret del progetto, mai nel repository). Vedi punto 10.

Se un giorno serve un progetto nuovo, segui i passi qui sotto.

1. **Crea un nuovo progetto** su <https://supabase.com/dashboard> -> **New project**. Regione **Frankfurt (eu-central-1)**, piano **Free**. Salva la password del database.
2. **Installa tutto il database**: **SQL Editor** -> **New query** -> incolla tutto [`supabase/INSTALLA.sql`](supabase/INSTALLA.sql) -> **Run**. Un solo file: schema + migrazioni 001-016 + viste statistiche + bucket `documents`. Attendi `Success`.
3. **Copia le chiavi** da **Settings -> API Keys** (o **Settings -> API**): **Project URL**, chiave **pubblica** (`anon` / `publishable`) e chiave **segreta** (`service_role` / `secret`, in **Secret keys**).
4. **Aggiorna Vercel**: Project -> **Settings -> Environment Variables**, tutti gli ambienti:

   | Nome | Valore |
   |---|---|
   | `SUPABASE_URL` | Project URL |
   | `SUPABASE_ANON_KEY` | chiave pubblica (`anon` / `publishable`) |
   | `SUPABASE_SERVICE_ROLE_KEY` | chiave segreta (`service_role` / `secret`) |

   Poi **Deployments -> ultimo deployment -> ... -> Redeploy**.

5. **Controlla**: <https://easyitaliahub.it/api/salute> deve rispondere `"ok":true` con `"supabase":"ok"`; <https://easyitaliahub.it/api/config> deve mostrare il nuovo `"url"`.

Nel nuovo progetto, in **Authentication -> URL Configuration**: Site URL `https://easyitaliahub.it`, Redirect URLs solo quelle elencate al punto 9 (senza `**` e senza `www`). Per le email di registrazione configura anche l'SMTP di Resend (host `smtp.resend.com`, porta 587, utente `resend`) e la verifica Cloudflare Turnstile (vedi punto 10).

> Non incollare le chiavi in chat o nel repository: inseriscile solo su Vercel.
> La chiave segreta vale solo lato server (funzioni `api/`), mai nel browser.
> Le chiavi VAPID per le notifiche push stanno nelle variabili Vercel `VAPID_PUBLIC_KEY` / `VAPID_PRIVATE_KEY` (usate da `api/`).

---

> **Stato attuale:** questa e una fase **preparatoria**. Lo schema SQL e questa guida esistono gia; tu creerai il progetto Supabase e aggiungerai le chiavi **quando vuoi**. Finche le variabili d'ambiente non sono configurate su Vercel, **l'app continua a funzionare in "modalita demo"** (dati salvati solo nel browser). Vedi il punto **8**.

File coinvolti:
- `supabase/schema.sql` — lo schema completo del database (tabelle, trigger, sicurezza RLS).
- `supabase/INSTALLA.sql` — tutto in un file: schema + migrazioni 001-016 (per un progetto nuovo).
- `SUPABASE-SETUP.md` — questa guida.

---

## 1) Crea un progetto su Supabase (piano gratuito)

1. Vai su **https://supabase.com** e accedi (puoi usare GitHub).
2. Clicca **New project**.
3. Compila:
   - **Name:** `easy-italia-hub` (o quello che preferisci)
   - **Database Password:** scegline una **robusta** e **salvala** in un posto sicuro (serve per la connessione diretta al DB; non e la stessa cosa delle chiavi API).
   - **Region:** scegli l'area piu vicina agli utenti (es. **Frankfurt (eu-central-1)** o **Milan**, se disponibile).
   - **Plan:** **Free**.
4. Clicca **Create new project** e attendi 1-2 minuti che il database venga provisionato.

---

## 2) Esegui lo schema SQL

1. Nel progetto Supabase, apri **SQL Editor** (menu a sinistra).
2. Clicca **New query**.
3. Apri il file `supabase/schema.sql` di questo repository, **copia tutto il contenuto** e **incollalo** nell'editor.
4. Clicca **Run** (in alto a destra) — oppure premi `Ctrl/Cmd + Invio`.
5. Dovresti vedere **Success. No rows returned**. Lo script:
   - crea la tabella `profiles` (1:1 con gli utenti) + un trigger che **crea il profilo automaticamente** ad ogni nuova registrazione;
   - crea tutte le tabelle applicative (vedi elenco sotto);
   - **abilita la Row Level Security (RLS) su ogni tabella** e definisce le policy di accesso.

> Lo script e **idempotente**: e sicuro **rieseguirlo** (usa `create table if not exists` e ricrea trigger/policy con `drop ... if exists` + `create`).

**Tabelle create:** `profiles`, `subscriptions`, `deadlines`, `permesso_practices`, `documents`, `ai_chats`, `notifications`, `community_posts`, `marketplace_ads`, `courses`, `jobs`, `certificates`.

---

## 3) Crea il bucket privato `documents` (archivio file)

I metadati dei documenti stanno nella tabella `documents`, ma **i file veri** (PDF/immagini) vanno nello **Storage**.

1. Apri **Storage** (menu a sinistra) -> **New bucket**.
2. **Name:** `documents`
3. **Public bucket:** lascialo **DISATTIVATO** (deve essere **privato**).
4. Clicca **Create bucket**.

**Sicurezza del bucket (owner-only):** in fondo a `supabase/schema.sql` c'e un blocco **commentato** con le policy RLS per lo Storage (accesso ai file consentito **solo al proprietario**). Quando vorrai attivare i caricamenti reali:
- **Opzione A (SQL):** de-commenta quel blocco ed eseguilo nel **SQL Editor**.
- **Opzione B (UI):** crea le stesse policy da **Storage -> Policies**.

> **Convenzione percorso file consigliata:** `<user_id>/<nome-file>`. Cosi la prima cartella coincide con l'ID dell'utente e le policy garantiscono che ognuno veda **solo** i propri file. Salva lo stesso percorso anche in `documents.storage_path`.

---

## 4) Copia le chiavi API (Project URL + anon key)

1. Apri **Settings** (icona ingranaggio in basso) -> **API**.
2. Copia questi due valori:
   - **Project URL** — qualcosa tipo `https://xxxxxxxxxxxx.supabase.co`
   - **Project API keys -> `anon` `public`** — una chiave lunga che inizia con `eyJ...`

> Ti serviranno al passo **5**. **Non** copiare la chiave `service_role` per il frontend (vedi punto **6**).

---

## 5) Aggiungi le variabili d'ambiente su Vercel e ridistribuisci

Il sito e gia collegato a Vercel (ogni push su `main` ridistribuisce). Aggiungi le chiavi cosi:

1. Vai su **https://vercel.com** -> apri il **Project** di Easy Italia Hub.
2. **Settings** -> **Environment Variables**.
3. Aggiungi **tre** variabili e seleziona **tutti gli ambienti** (**Production**, **Preview**, **Development**):

   | Name (nome esatto) | Value (valore) |
   |---|---|
   | `SUPABASE_URL` | il **Project URL** del passo 4 |
   | `SUPABASE_ANON_KEY` | la chiave **`anon` `public`** del passo 4 |
| `SUPABASE_SERVICE_ROLE_KEY` | la chiave **`service_role`** (solo server) del passo 4 |

4. Clicca **Save**.
5. Vai su **Deployments** -> apri l'ultimo deployment -> menu **...** -> **Redeploy** (le nuove variabili vengono applicate **solo** dopo un nuovo deploy).

> **Nomi esatti da impostare:** `SUPABASE_URL`, `SUPABASE_ANON_KEY` e `SUPABASE_SERVICE_ROLE_KEY`.
> Nota: se in futuro userai il client Supabase **direttamente nel browser** con un bundler che espone solo variabili con prefisso (es. Vite -> `VITE_`, Next.js -> `NEXT_PUBLIC_`), dovrai aggiungere anche le versioni con prefisso (es. `NEXT_PUBLIC_SUPABASE_URL`, `NEXT_PUBLIC_SUPABASE_ANON_KEY`) con gli **stessi valori**. Per l'uso lato server / funzioni `api/` bastano i due nomi della tabella qui sopra.

---

## 6) Perche la `anon key` e pubblica (e la `service_role` NO)

- La chiave **`anon` `public`** e **pubblica per design**: e pensata per stare nel frontend. Da sola **non da accesso ai dati**, perche ogni tabella e protetta dalla **Row Level Security (RLS)**: un utente puo leggere/scrivere **solo le proprie righe** (`user_id = auth.uid()`), tranne i contenuti pensati per la lettura pubblica (corsi, offerte di lavoro, post/annunci con `status = 'published'`).
- La chiave **`service_role`** **NON** va **mai** messa nel frontend ne in variabili esposte al browser (niente prefissi `NEXT_PUBLIC_` / `VITE_` / `PUBLIC_`). Questa chiave **bypassa la RLS** e ha accesso completo al database: usala **solo** lato server (funzioni serverless / backend), come **secret**, mai nel codice client e mai committata nel repository.

---

## 7) Note per dopo (NON ora) — Email e Pagamenti

Da configurare in una fase successiva. Sono solo **promemoria/placeholder**: **non** servono adesso e **non** vanno aggiunti ora.

- **Email transazionali — Resend** (https://resend.com)
  - Variabile d'ambiente: `RESEND_API_KEY` (secret, **solo lato server**) — già attiva su Vercel e nei secret del progetto.
  - Uso previsto: promemoria scadenze documenti/permesso (tabelle `deadlines`, `notifications`).

- **Pagamenti — Stripe** (https://stripe.com)
  - Variabili d'ambiente (futura): `STRIPE_SECRET_KEY` (secret, **solo lato server**) + un **webhook** Stripe con il suo `STRIPE_WEBHOOK_SECRET`.
  - Uso previsto: gestione abbonamenti freemium (`free` / `premium` / `premium_plus` / `business`) -> il webhook aggiorna la tabella `subscriptions` tramite la chiave `service_role`.

> Questi valori **non** esistono ancora: lasciali per quando attiverai email e pagamenti reali.

---

## 8) Modalita demo automatica (finche le env non ci sono)

Finche `SUPABASE_URL` e `SUPABASE_ANON_KEY` **non** sono presenti nell'ambiente, **l'app resta automaticamente in "modalita demo"**:

- I dati restano **locali nel browser** dell'utente:
  - **Dashboard** -> scadenze in `localStorage` (chiave `eih-deadlines`).
  - **Tracker Permesso** -> pratica in `localStorage` (chiave `eih-permesso`).
  - **Archivio Documenti** -> file e metadati in **IndexedDB** (database `eih-docs`).
- **Nessuna** registrazione/login reale, **nessuna** chiamata di rete verso Supabase.

Quando aggiungerai le due variabili e farai il **Redeploy** (passi 4-5), l'app potra passare ad **account reali** (autenticazione + dati salvati su Supabase) **senza perdere** la modalita demo come fallback. Lo schema e progettato apposta per **rispecchiare** le strutture dati gia usate in locale (vedi mappatura in cima a `supabase/schema.sql`), così la migrazione e diretta.

---

## 9) Indirizzi di ritorno (Redirect URLs) e parametro `next` — REGOLA

**Non allargare questa lista per comodità.** Accesso, link via email e recupero password funzionano con questi indirizzi esatti.

In **Authentication -> URL Configuration**:

- **Site URL:** `https://easyitaliahub.it`
- **Redirect URLs** (una per riga):
  - `https://easyitaliahub.it`
  - `https://easyitaliahub.it/`
  - `https://easyitaliahub.it/dashboard`
  - `https://easyitaliahub.it/percorso`
  - `https://easyitaliahub.it/lavoro`
  - `https://easyitaliahub.it/mercatino`
  - `https://easyitaliahub.it/corsi`
  - `https://easyitaliahub.it/reimposta-password`

Perché:
- `https://www.easyitaliahub.it` reindirizza sempre a `https://easyitaliahub.it`, quindi non serve in lista.
- Niente `https://easyitaliahub.it/**`: apre tutto il sito.
- Niente altri domini, sottodomini o `http://`.

**Regola sul parametro `next`** (pagina che riceve l'accesso):
- `registrati.html` (Google e link via email) accetta solo: `/dashboard`, `/percorso`, `/lavoro`, `/mercatino`, `/corsi`, `/#newsletter`. Ogni altro valore diventa `/dashboard`. Il pulsante Google delle altre pagine manda sempre a `/dashboard`.
- `reimposta-password.html` (recupero password) accetta solo `next=/gestione` (e `/dashboard`). Ogni altro valore viene ignorato.

**Attenzione:** Supabase accetta comunque qualsiasi indirizzo dello stesso dominio del Site URL (`https://easyitaliahub.it/...`). Il limite sulle pagine si applica anche nel codice:
- `registrati.html`: elenco `DEST_OK`.
- `reimposta-password.html`: controllo su `next`.

**Se serve una nuova pagina di ritorno:**
1. Aggiungi la pagina a `DEST_OK` in `registrati.html` (o al controllo in `reimposta-password.html`).
2. Aggiungi il suo indirizzo esatto nella lista Redirect URLs di Supabase.
3. Non usare `*` o `**`, non aggiungere `www`.

---

## 10) Verifica anti-bot (Cloudflare Turnstile)

Stato al 28/12/2026:

- **Widget:** site key pubblica `0x4AAAAAADz2RbKrK1DRV2NK` (già in `api/config.js`; override possibile con `TURNSTILE_SITE_KEY`). La Secret key si salva solo nei secret del progetto col nome `TURNSTILE_SECRET_KEY` (fatto). Mai nel repository o in chat.
- **Dove è montato e obbligatorio:**
  - registrazione e accesso con password: `/registrati`, finestra della home, finestre delle altre pagine;
  - link di accesso via email (stessa pagina e finestre);
  - recupero password: `/reimposta-password` e finestra del sito;
  - area riservata `/gestione`;
  - newsletter, contatti e promemoria: widget in basso a destra al primo invio (`assets/eih-turnstile.js`), obbligatorio lato server (`TURNSTILE_REQUIRED=1`).
- **Token:** il browser invia il token (`captchaToken`) a Supabase Auth a ogni richiesta. Se manca, il modulo chiede di completare la verifica. Dopo un errore il widget si azzera.
- La CSP permette già `challenges.cloudflare.com` (script, connect e frame).

**Attivazione in Supabase (fatta il 28/12/2026):**
1. Secret key di Cloudflare salvata nei secret del progetto Freebuff col nome `TURNSTILE_SECRET_KEY` (fatto).
2. In Supabase: **Authentication → Attack Protection → CAPTCHA**.
3. Protezione attiva, provider **Turnstile**, Secret key salvata. Configurazione verificata: `security_captcha_enabled: true` e `security_captcha_provider: "turnstile"`.
4. Prova fatta: senza token o con token finto Supabase risponde 400 (`captcha protection: request disallowed`); con un token vero la richiesta passa. L'accesso con password funziona con Turnstile attivo.

Se un giorno ruoti la Secret key in Cloudflare, aggiorna il valore anche in Supabase.

**Email (SMTP Resend attivo dal 28/12/2026):** in Supabase, host `smtp.resend.com`, porta 587, utente `resend`, password = `RESEND_API_KEY` (secret del progetto), mittente `Easy Italia Hub <info@easyitaliahub.it>`, limite 30 email/ora. Prove fatte con Turnstile attivo: registrazione con email di conferma consegnata e link valido; link di accesso via email consegnato e accesso riuscito; recupero password con email consegnata, nuova password salvata e accesso riuscito; accesso con password riuscito. Nota: Resend rifiuta i domini finti come `example.com`; per i test usare un indirizzo reale o `delivered@resend.dev`. Se un giorno ruoti `RESEND_API_KEY`, aggiorna anche la password SMTP in Supabase.

**Turnstile su newsletter, contatti e promemoria (attivo dal 29/12/2026):** su Vercel `TURNSTILE_REQUIRED=1` e `TURNSTILE_SECRET_KEY` (secret). Il widget è caricato da `assets/eih-turnstile.js` su home, news, calendario, contatti, professionisti, dashboard, mercatino, forum e lavoro. Senza token le API rispondono 400; l'iscrizione newsletter dal browser con token vero risponde 200. `type=signup` su `/api/email` non chiede un secondo token: la registrazione è già protetta da Turnstile su Supabase Auth.

**Template email multilingua (dal 29/12/2026):** oggetti e contenuti dei 13 template Supabase Auth in inglese, italiano, singalese e tamil, con lo stile del sito. Il default è l'inglese. Ogni template usa condizionali Go su `.Data.lang` (`{{ if eq .Data.lang "it" }}...{{ else if eq .Data.lang "si" }}...{{ else if eq .Data.lang "ta" }}...{{ else }}English{{ end }}`). La lingua arriva da `user_metadata.lang`: `eih-auth.js` la salva in registrazione e magic link, e la aggiorna con `updateUser` dopo accesso, sessione o OAuth se la lingua del sito è cambiata. Limite noto: il recupero password per un utente non loggato usa l'ultima lingua salvata nel profilo (default inglese). I sorgenti modificabili dei 13 template (4 lingue) e lo script di build/verifica sono in `supabase/email-templates/` (vedi il suo `README.md`).

**Email del sito multilingua (dal 29/12/2026):** conferma contatti, benvenuto registrazione, conferma e benvenuto newsletter (lingua salvata sull'iscritto), promemoria scadenze (lingua inviata dalla dashboard). Default inglese quando la lingua manca o non è valida. Anche il digest settimanale della newsletter, i promemoria automatici delle scadenze e gli avvisi volo usano l'inglese come default.

---

## Riepilogo rapido (checklist)

- [ ] **1.** Progetto Supabase creato (Free) + password DB salvata
- [ ] **2.** `supabase/INSTALLA.sql` eseguito nel SQL Editor -> *Success* (oppure `schema.sql` + migrazioni 001-016 in ordine)
- [ ] **3.** Bucket **privato** `documents` creato (policy RLS de-commentate quando servira)
- [ ] **4.** Copiati **Project URL** + **anon public key** (Settings -> API)
- [ ] **5.** Su Vercel: aggiunte `SUPABASE_URL`, `SUPABASE_ANON_KEY` e `SUPABASE_SERVICE_ROLE_KEY` (tutti gli ambienti) + **Redeploy**
- [ ] **6.** Confermato: `anon` pubblica OK (protetta da RLS), `service_role` **mai** nel frontend
- [x] **7.** Resend `RESEND_API_KEY` attiva (Vercel + secret progetto); Stripe `STRIPE_SECRET_KEY` + webhook ancora placeholder
- [ ] **8.** Verificato che senza env l'app resta in **modalita demo** (dati locali)
- [ ] **9.** Redirect URLs solo le pagine elencate al punto 9 (niente `**`, niente `www`)
- [x] **10.** Turnstile attivo in Supabase con provider `turnstile` e `TURNSTILE_SECRET_KEY` (28/12/2026); SMTP Resend attivo e flussi email verificati (28/12/2026)
- [x] **11.** Template Supabase Auth e email del sito in 4 lingue, default inglese (29/12/2026)

**Variabili d'ambiente da impostare ORA:** `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY`.
**Da impostare DOPO (placeholder):** `STRIPE_SECRET_KEY`, `STRIPE_WEBHOOK_SECRET`.
