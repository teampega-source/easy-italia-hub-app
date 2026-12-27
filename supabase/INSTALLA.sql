-- ═══════════════════════════════════════════════════════════════
-- INSTALLA.sql — installazione completa di Supabase per Easy Italia Hub
--
-- Cosa contiene: schema.sql + tutte le migrazioni 001-016, in ordine.
-- Quando usarlo: su un progetto Supabase NUOVO (o vuoto).
-- Come usarlo: Supabase → SQL Editor → New query → incolla tutto → Run.
-- Crea anche il bucket privato "documents" e le viste statistiche dashboard.
-- È idempotente: si può rieseguire senza errori.
-- ═══════════════════════════════════════════════════════════════


-- ═══════════════════════════════════════════════════════════════
-- PARTE: schema.sql — tabelle, trigger, RLS, storage, contatore visite
-- ═══════════════════════════════════════════════════════════════
-- ============================================================================
-- Easy Italia Hub — Supabase / PostgreSQL schema
-- ----------------------------------------------------------------------------
-- IT: Schema completo del database per "Easy Italia Hub" (piattaforma per la
--     comunità srilankese in Italia). Pensato per Supabase (Postgres + Auth +
--     Row Level Security + Storage). Sicuro da eseguire nell'SQL Editor di
--     Supabase: usa "create table if not exists", "gen_random_uuid()", FK ad
--     "auth.users", trigger e policy RLS idempotenti (drop + create).
--
-- EN: Full database schema for "Easy Italia Hub" (platform for the Sri Lankan
--     community in Italy). Targets Supabase (Postgres + Auth + RLS + Storage).
--     Safe to paste & RUN in the Supabase SQL Editor: uses
--     "create table if not exists", "gen_random_uuid()", FKs to "auth.users",
--     and idempotent triggers / RLS policies (drop-then-create).
--
-- Mapped to PRD point 22 (Schema Database) + existing client demo data:
--   * dashboard      localStorage 'eih-deadlines'  {id,date,title,note}
--   * permesso       localStorage 'eih-permesso'   {tipo,presentazione,questura,
--                                                    ricevuta,scadenza,status,...}
--   * documenti      IndexedDB   'eih-docs'        {name,categoria,size,type,
--                                                    createdAt,expiry,blob}
-- ============================================================================


-- ============================================================================
-- 0. EXTENSIONS / ESTENSIONI
-- ----------------------------------------------------------------------------
-- IT: "pgcrypto" fornisce gen_random_uuid(). Su Supabase è già disponibile,
--     ma la creiamo per sicurezza (no-op se già presente).
-- EN: "pgcrypto" provides gen_random_uuid(). Already available on Supabase;
--     we create it defensively (no-op if present).
-- ============================================================================
create extension if not exists "pgcrypto";


-- ============================================================================
-- 1. UTILITY: updated_at trigger function / funzione trigger updated_at
-- ----------------------------------------------------------------------------
-- IT: Aggiorna automaticamente la colonna updated_at ad ogni UPDATE.
-- EN: Automatically bumps the updated_at column on every UPDATE.
-- ============================================================================
create or replace function public.set_updated_at()
returns trigger
language plpgsql
set search_path = public, pg_catalog
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;


-- ============================================================================
-- 2. PROFILES / PROFILI  (1:1 con auth.users)
-- ----------------------------------------------------------------------------
-- IT: Una riga per ogni utente registrato. La PK "id" punta ad auth.users(id);
--     se l'utente viene eliminato, il profilo cade con lui (on delete cascade).
-- EN: One row per registered user. PK "id" references auth.users(id); profile
--     is removed together with the user (on delete cascade).
-- ============================================================================
create table if not exists public.profiles (
  id          uuid primary key references auth.users(id) on delete cascade,
  full_name   text,
  lang        text not null default 'it' check (lang in ('it', 'en', 'si', 'ta')),
  city        text,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

drop trigger if exists trg_profiles_updated_at on public.profiles;
create trigger trg_profiles_updated_at
  before update on public.profiles
  for each row execute function public.set_updated_at();


-- ----------------------------------------------------------------------------
-- 2b. handle_new_user(): auto-creazione profilo / auto-create profile
-- ----------------------------------------------------------------------------
-- IT: Alla creazione di un utente in auth.users, inserisce automaticamente la
--     riga corrispondente in public.profiles, copiando full_name/lang dai
--     metadati (raw_user_meta_data) se presenti. SECURITY DEFINER perché il
--     trigger gira nel contesto di auth.
-- EN: When a row is inserted into auth.users, automatically inserts the matching
--     row into public.profiles, copying full_name/lang from raw_user_meta_data
--     when available. SECURITY DEFINER because the trigger runs in the auth ctx.
-- ----------------------------------------------------------------------------
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.profiles (id, full_name, lang)
  values (
    new.id,
    coalesce(new.raw_user_meta_data ->> 'full_name', new.raw_user_meta_data ->> 'name'),
    coalesce(new.raw_user_meta_data ->> 'lang', 'it')
  )
  on conflict (id) do nothing;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

revoke execute on function public.handle_new_user() from anon, authenticated;


-- ============================================================================
-- 3. SUBSCRIPTIONS / ABBONAMENTI  (modello freemium — PRD §3)
-- ----------------------------------------------------------------------------
-- IT: Stato del piano dell'utente. Stripe (in futuro) aggiornerà status e
--     current_period_end via webhook (service role).
-- EN: User plan state. Stripe (future) will update status & current_period_end
--     through a webhook (service role).
-- ============================================================================
create table if not exists public.subscriptions (
  id                  uuid primary key default gen_random_uuid(),
  user_id             uuid not null references auth.users(id) on delete cascade,
  plan                text not null default 'free'
                        check (plan in ('free', 'premium', 'premium_plus', 'business')),
  status              text not null default 'active'
                        check (status in ('active', 'trialing', 'past_due', 'canceled', 'incomplete')),
  current_period_end  timestamptz,
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now()
);

create index if not exists idx_subscriptions_user_id on public.subscriptions(user_id);

drop trigger if exists trg_subscriptions_updated_at on public.subscriptions;
create trigger trg_subscriptions_updated_at
  before update on public.subscriptions
  for each row execute function public.set_updated_at();


-- ============================================================================
-- 4. DEADLINES / SCADENZE  (dashboard — 'eih-deadlines')
-- ----------------------------------------------------------------------------
-- IT: Calendario scadenze e promemoria della dashboard. "kind" categorizza la
--     scadenza (documento, appuntamento, pagamento, ...).
-- EN: Dashboard deadlines & reminders. "kind" categorizes the deadline
--     (document, appointment, payment, ...).
-- ============================================================================
create table if not exists public.deadlines (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references auth.users(id) on delete cascade,
  title       text not null,
  note        text,
  date        date not null,
  kind        text,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create index if not exists idx_deadlines_user_id  on public.deadlines(user_id);
create index if not exists idx_deadlines_date on public.deadlines(date);

drop trigger if exists trg_deadlines_updated_at on public.deadlines;
create trigger trg_deadlines_updated_at
  before update on public.deadlines
  for each row execute function public.set_updated_at();


-- ============================================================================
-- 5. PERMESSO_PRACTICES / PRATICHE PERMESSO  (tracker — 'eih-permesso')
-- ----------------------------------------------------------------------------
-- IT: Tracker del Permesso di Soggiorno (PRD §5). status: stato della pratica
--     (presentata / in lavorazione / pronto per il ritiro / ritirato).
-- EN: Residence permit ("Permesso di Soggiorno") tracker. status: practice
--     state (submitted / processing / ready / collected).
-- ============================================================================
create table if not exists public.permesso_practices (
  id                  uuid primary key default gen_random_uuid(),
  user_id             uuid not null default auth.uid() references auth.users(id) on delete cascade,
  tipo                text,
  data_presentazione  date,
  questura            text,
  ricevuta            text,
  scadenza            date,
  status              text not null default 'presentata'
                        check (status in ('presentata', 'in_lavorazione', 'pronto_ritiro', 'ritirato')),
  data                jsonb,
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now()
);

create index if not exists idx_permesso_user_id  on public.permesso_practices(user_id);
create index if not exists idx_permesso_scadenza on public.permesso_practices(scadenza);

drop trigger if exists trg_permesso_updated_at on public.permesso_practices;
create trigger trg_permesso_updated_at
  before update on public.permesso_practices
  for each row execute function public.set_updated_at();


-- ============================================================================
-- 6. DOCUMENTS / DOCUMENTI  (archivio — 'eih-docs')
-- ----------------------------------------------------------------------------
-- IT: SOLO METADATI. I file (Blob) NON stanno nel database: vanno nel bucket
--     privato Supabase Storage "documents" (vedi nota in fondo). "storage_path"
--     è il percorso dell'oggetto nel bucket.
-- EN: METADATA ONLY. Files (Blobs) do NOT live in the database: they go to the
--     private Supabase Storage bucket "documents" (see note at the bottom).
--     "storage_path" is the object path inside the bucket.
-- ============================================================================
create table if not exists public.documents (
  id            uuid primary key default gen_random_uuid(),
  user_id       uuid not null references auth.users(id) on delete cascade,
  name          text not null,
  categoria     text,
  mime          text,
  size_bytes    bigint,
  storage_path  text,
  expiry        date,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);

create index if not exists idx_documents_user_id on public.documents(user_id);
create index if not exists idx_documents_expiry  on public.documents(expiry);

drop trigger if exists trg_documents_updated_at on public.documents;
create trigger trg_documents_updated_at
  before update on public.documents
  for each row execute function public.set_updated_at();


-- ============================================================================
-- 7. AI_CHATS / CHAT AI  (cronologia Easy Italia Advisor — PRD §7)
-- ----------------------------------------------------------------------------
-- IT: Storico dei messaggi con l'assistente AI. role: chi ha scritto il
--     messaggio (utente / assistente / sistema). lang: lingua del messaggio.
-- EN: AI assistant chat history. role: who wrote the message
--     (user / assistant / system). lang: message language.
-- ============================================================================
create table if not exists public.ai_chats (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references auth.users(id) on delete cascade,
  role        text not null default 'user' check (role in ('user', 'assistant', 'system')),
  content     text not null,
  lang        text,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create index if not exists idx_ai_chats_user_id on public.ai_chats(user_id);

drop trigger if exists trg_ai_chats_updated_at on public.ai_chats;
create trigger trg_ai_chats_updated_at
  before update on public.ai_chats
  for each row execute function public.set_updated_at();


-- ============================================================================
-- 8. NOTIFICATIONS / NOTIFICHE  (email/push futuri — PRD §21)
-- ----------------------------------------------------------------------------
-- IT: Notifiche in-app e coda per invii futuri (email via Resend, push mobile).
--     send_at: quando inviare (null = già/da mostrare subito). read: letta?
-- EN: In-app notifications and queue for future delivery (email via Resend,
--     mobile push). send_at: when to send (null = immediate). read: read flag.
-- ============================================================================
create table if not exists public.notifications (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references auth.users(id) on delete cascade,
  title       text not null,
  body        text,
  read        boolean not null default false,
  send_at     timestamptz,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create index if not exists idx_notifications_user_id on public.notifications(user_id);
create index if not exists idx_notifications_send_at on public.notifications(send_at);

drop trigger if exists trg_notifications_updated_at on public.notifications;
create trigger trg_notifications_updated_at
  before update on public.notifications
  for each row execute function public.set_updated_at();


-- ============================================================================
-- 9. COMMUNITY_POSTS / POST COMMUNITY  (forum — PRD §10)
-- ----------------------------------------------------------------------------
-- IT: Post del forum/community. status: 'draft' (privato) o 'published'
--     (visibile a tutti — vedi policy di lettura pubblica).
-- EN: Forum/community posts. status: 'draft' (private) or 'published'
--     (visible to everyone — see the public-read policy).
-- ============================================================================
create table if not exists public.community_posts (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references auth.users(id) on delete cascade,
  title       text not null,
  body        text,
  city        text,
  status      text not null default 'draft' check (status in ('draft', 'published', 'archived')),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create index if not exists idx_community_posts_user_id on public.community_posts(user_id);
create index if not exists idx_community_posts_status  on public.community_posts(status);

drop trigger if exists trg_community_posts_updated_at on public.community_posts;
create trigger trg_community_posts_updated_at
  before update on public.community_posts
  for each row execute function public.set_updated_at();


-- ============================================================================
-- 10. MARKETPLACE_ADS / ANNUNCI MARKETPLACE  (PRD §11)
-- ----------------------------------------------------------------------------
-- IT: Annunci (lavoro, affitto stanze, auto usate, servizi). price_cents: prezzo
--     in centesimi per evitare problemi di arrotondamento. status come sopra.
-- EN: Classified ads (jobs, room rentals, used cars, services). price_cents:
--     price in cents to avoid float rounding. status as above.
-- ============================================================================
create table if not exists public.marketplace_ads (
  id           uuid primary key default gen_random_uuid(),
  user_id      uuid not null references auth.users(id) on delete cascade,
  category     text,
  title        text not null,
  body         text,
  price_cents  bigint,
  city         text,
  status       text not null default 'draft' check (status in ('draft', 'published', 'archived')),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);

create index if not exists idx_marketplace_ads_user_id  on public.marketplace_ads(user_id);
create index if not exists idx_marketplace_ads_status   on public.marketplace_ads(status);
create index if not exists idx_marketplace_ads_category on public.marketplace_ads(category);

drop trigger if exists trg_marketplace_ads_updated_at on public.marketplace_ads;
create trigger trg_marketplace_ads_updated_at
  before update on public.marketplace_ads
  for each row execute function public.set_updated_at();


-- ============================================================================
-- 11. COURSES / CORSI  (Academy — PRD §12)  [contenuto pubblico]
-- ----------------------------------------------------------------------------
-- IT: Catalogo corsi. CONTENUTO gestito dallo staff (service role). "user_id"
--     indica l'autore/owner del contenuto. is_public: visibile a tutti in sola
--     lettura. NB: la lettura pubblica è "select using (true)" più sotto.
-- EN: Course catalog. CONTENT managed by staff (service role). "user_id" marks
--     the content author/owner. is_public: world-readable. NB: public read is a
--     "select using (true)" policy below.
-- ============================================================================
create table if not exists public.courses (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references auth.users(id) on delete cascade,
  title       text not null,
  slug        text unique,
  level       text,
  summary     text,
  is_public   boolean not null default true,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create index if not exists idx_courses_user_id on public.courses(user_id);
create index if not exists idx_courses_slug    on public.courses(slug);

drop trigger if exists trg_courses_updated_at on public.courses;
create trigger trg_courses_updated_at
  before update on public.courses
  for each row execute function public.set_updated_at();


-- ============================================================================
-- 12. JOBS / OFFERTE DI LAVORO  (PRD §14)  [contenuto pubblico]
-- ----------------------------------------------------------------------------
-- IT: Offerte di lavoro aggregate/curate. Lettura pubblica, scrittura riservata
--     allo staff (service role). "source" = provenienza dell'annuncio.
-- EN: Curated/aggregated job listings. Public read, staff-only writes
--     (service role). "source" = listing origin.
-- ============================================================================
create table if not exists public.jobs (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references auth.users(id) on delete cascade,
  title       text not null,
  company     text,
  city        text,
  url         text,
  source      text,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create index if not exists idx_jobs_user_id on public.jobs(user_id);
create index if not exists idx_jobs_city    on public.jobs(city);

drop trigger if exists trg_jobs_updated_at on public.jobs;
create trigger trg_jobs_updated_at
  before update on public.jobs
  for each row execute function public.set_updated_at();


-- ============================================================================
-- 13. CERTIFICATES / CERTIFICATI  (PDF a fine corso — PRD §18)
-- ----------------------------------------------------------------------------
-- IT: Certificati digitali emessi al completamento di un corso. course_id punta
--     a courses(id); se il corso viene eliminato, course_id diventa null
--     (on delete set null) ma il certificato resta valido per l'utente.
--     pdf_path: percorso del PDF in Storage.
-- EN: Digital certificates issued on course completion. course_id references
--     courses(id); if the course is deleted, course_id becomes null
--     (on delete set null) but the certificate stays valid for the user.
--     pdf_path: certificate PDF path in Storage.
-- ============================================================================
create table if not exists public.certificates (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references auth.users(id) on delete cascade,
  course_id   uuid references public.courses(id) on delete set null,
  title       text not null,
  issued_at   timestamptz not null default now(),
  pdf_path    text,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create index if not exists idx_certificates_user_id   on public.certificates(user_id);
create index if not exists idx_certificates_course_id on public.certificates(course_id);

drop trigger if exists trg_certificates_updated_at on public.certificates;
create trigger trg_certificates_updated_at
  before update on public.certificates
  for each row execute function public.set_updated_at();


-- ============================================================================
-- ============================================================================
-- ROW LEVEL SECURITY / SICUREZZA A LIVELLO DI RIGA
-- ----------------------------------------------------------------------------
-- IT: Abilitiamo RLS su OGNI tabella. Senza policy, RLS abilitata = nessun
--     accesso (deny-all) per i client anon/authenticated; il service role
--     bypassa SEMPRE la RLS (usato solo dal backend, mai dal frontend).
--     Regola generale tabelle "user-owned": l'utente vede/modifica SOLO le
--     proprie righe (user_id = (select auth.uid())); per profiles è id = (select auth.uid()).
--     Lettura pubblica SOLO dove ha senso (post/annunci pubblicati; corsi/jobs).
-- EN: We enable RLS on EVERY table. With RLS on and no policy, anon/authenticated
--     clients get deny-all; the service role ALWAYS bypasses RLS (backend only,
--     never the frontend). General rule for user-owned tables: a user can
--     read/write ONLY their own rows (user_id = (select auth.uid())); for profiles it is
--     id = (select auth.uid()). Public read ONLY where it makes sense (published
--     posts/ads; courses/jobs).
-- ============================================================================
-- ============================================================================

alter table public.profiles           enable row level security;
alter table public.subscriptions      enable row level security;
alter table public.deadlines          enable row level security;
alter table public.permesso_practices enable row level security;
alter table public.documents          enable row level security;
alter table public.ai_chats           enable row level security;
alter table public.notifications      enable row level security;
alter table public.community_posts    enable row level security;
alter table public.marketplace_ads    enable row level security;
alter table public.courses            enable row level security;
alter table public.jobs               enable row level security;
alter table public.certificates       enable row level security;


-- ----------------------------------------------------------------------------
-- 14a. PROFILES — owner-only (chiave: id = (select auth.uid()))
-- ----------------------------------------------------------------------------
-- IT: Nessuna policy DELETE: il profilo si elimina solo via cascade da
--     auth.users (cancellazione account). Ogni utente legge/aggiorna SOLO il
--     proprio profilo; INSERT consentito per sé (di norma lo crea il trigger).
-- EN: No DELETE policy: the profile is removed only via cascade from auth.users
--     (account deletion). Each user reads/updates ONLY their own profile;
--     INSERT allowed for self (normally created by the trigger).
-- ----------------------------------------------------------------------------
drop policy if exists "profiles_select_own" on public.profiles;
create policy "profiles_select_own" on public.profiles
  for select using (id = (select auth.uid()));

drop policy if exists "profiles_insert_own" on public.profiles;
create policy "profiles_insert_own" on public.profiles
  for insert with check (id = (select auth.uid()));

drop policy if exists "profiles_update_own" on public.profiles;
create policy "profiles_update_own" on public.profiles
  for update using (id = (select auth.uid())) with check (id = (select auth.uid()));


-- ----------------------------------------------------------------------------
-- 14b. SUBSCRIPTIONS — owner-only
-- ----------------------------------------------------------------------------
drop policy if exists "subscriptions_select_own" on public.subscriptions;
create policy "subscriptions_select_own" on public.subscriptions
  for select using (user_id = (select auth.uid()));

-- NOTA (hardening, migration-010): le policy di scrittura client su
-- subscriptions sono state RIMOSE — il piano è gestito solo dal webhook Stripe
-- via service role (che bypassa la RLS). Lasciarle permetteva a un utente di
-- auto-promuoversi a premium con la sola anon key. migration-010 le droppa;
-- qui restano solo come blocco commentato per riferimento storico.
/*
drop policy if exists "subscriptions_insert_own" on public.subscriptions;
create policy "subscriptions_insert_own" on public.subscriptions
  for insert with check (user_id = (select auth.uid()));

drop policy if exists "subscriptions_update_own" on public.subscriptions;
create policy "subscriptions_update_own" on public.subscriptions
  for update using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

drop policy if exists "subscriptions_delete_own" on public.subscriptions;
create policy "subscriptions_delete_own" on public.subscriptions
  for delete using (user_id = (select auth.uid()));
*/


-- ----------------------------------------------------------------------------
-- 14c. DEADLINES — owner-only
-- ----------------------------------------------------------------------------
drop policy if exists "deadlines_select_own" on public.deadlines;
create policy "deadlines_select_own" on public.deadlines
  for select using (user_id = (select auth.uid()));

drop policy if exists "deadlines_insert_own" on public.deadlines;
create policy "deadlines_insert_own" on public.deadlines
  for insert with check (user_id = (select auth.uid()));

drop policy if exists "deadlines_update_own" on public.deadlines;
create policy "deadlines_update_own" on public.deadlines
  for update using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

drop policy if exists "deadlines_delete_own" on public.deadlines;
create policy "deadlines_delete_own" on public.deadlines
  for delete using (user_id = (select auth.uid()));


-- ----------------------------------------------------------------------------
-- 14d. PERMESSO_PRACTICES — owner-only
-- ----------------------------------------------------------------------------
drop policy if exists "permesso_select_own" on public.permesso_practices;
create policy "permesso_select_own" on public.permesso_practices
  for select using (user_id = (select auth.uid()));

drop policy if exists "permesso_insert_own" on public.permesso_practices;
create policy "permesso_insert_own" on public.permesso_practices
  for insert with check (user_id = (select auth.uid()));

drop policy if exists "permesso_update_own" on public.permesso_practices;
create policy "permesso_update_own" on public.permesso_practices
  for update using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

drop policy if exists "permesso_delete_own" on public.permesso_practices;
create policy "permesso_delete_own" on public.permesso_practices
  for delete using (user_id = (select auth.uid()));


-- ----------------------------------------------------------------------------
-- 14e. DOCUMENTS — owner-only (i FILE sono protetti separatamente in Storage)
-- ----------------------------------------------------------------------------
drop policy if exists "documents_select_own" on public.documents;
create policy "documents_select_own" on public.documents
  for select using (user_id = (select auth.uid()));

drop policy if exists "documents_insert_own" on public.documents;
create policy "documents_insert_own" on public.documents
  for insert with check (user_id = (select auth.uid()));

drop policy if exists "documents_update_own" on public.documents;
create policy "documents_update_own" on public.documents
  for update using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

drop policy if exists "documents_delete_own" on public.documents;
create policy "documents_delete_own" on public.documents
  for delete using (user_id = (select auth.uid()));


-- ----------------------------------------------------------------------------
-- 14f. AI_CHATS — owner-only
-- ----------------------------------------------------------------------------
drop policy if exists "ai_chats_select_own" on public.ai_chats;
create policy "ai_chats_select_own" on public.ai_chats
  for select using (user_id = (select auth.uid()));

drop policy if exists "ai_chats_insert_own" on public.ai_chats;
create policy "ai_chats_insert_own" on public.ai_chats
  for insert with check (user_id = (select auth.uid()));

drop policy if exists "ai_chats_update_own" on public.ai_chats;
create policy "ai_chats_update_own" on public.ai_chats
  for update using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

drop policy if exists "ai_chats_delete_own" on public.ai_chats;
create policy "ai_chats_delete_own" on public.ai_chats
  for delete using (user_id = (select auth.uid()));


-- ----------------------------------------------------------------------------
-- 14g. NOTIFICATIONS — owner-only
-- ----------------------------------------------------------------------------
drop policy if exists "notifications_select_own" on public.notifications;
create policy "notifications_select_own" on public.notifications
  for select using (user_id = (select auth.uid()));

drop policy if exists "notifications_insert_own" on public.notifications;
create policy "notifications_insert_own" on public.notifications
  for insert with check (user_id = (select auth.uid()));

drop policy if exists "notifications_update_own" on public.notifications;
create policy "notifications_update_own" on public.notifications
  for update using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

drop policy if exists "notifications_delete_own" on public.notifications;
create policy "notifications_delete_own" on public.notifications
  for delete using (user_id = (select auth.uid()));


-- ----------------------------------------------------------------------------
-- 14h. COMMUNITY_POSTS — owner-only + lettura pubblica dei post pubblicati
-- ----------------------------------------------------------------------------
-- IT: Due policy di SELECT: l'autore vede sempre i propri post (qualsiasi
--     status); chiunque (anche anon) vede i post con status = 'published'.
-- EN: Two SELECT policies: the author always sees their own posts (any status);
--     anyone (incl. anon) sees posts with status = 'published'.
-- ----------------------------------------------------------------------------
drop policy if exists "community_posts_select_own" on public.community_posts;
drop policy if exists "community_posts_select_published" on public.community_posts;
drop policy if exists "community_posts_select" on public.community_posts;
create policy "community_posts_select" on public.community_posts
  for select using (status = 'published' or user_id = (select auth.uid()));

drop policy if exists "community_posts_insert_own" on public.community_posts;
create policy "community_posts_insert_own" on public.community_posts
  for insert with check (user_id = (select auth.uid()));

drop policy if exists "community_posts_update_own" on public.community_posts;
create policy "community_posts_update_own" on public.community_posts
  for update using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

drop policy if exists "community_posts_delete_own" on public.community_posts;
create policy "community_posts_delete_own" on public.community_posts
  for delete using (user_id = (select auth.uid()));


-- ----------------------------------------------------------------------------
-- 14i. MARKETPLACE_ADS — owner-only + lettura pubblica degli annunci pubblicati
-- ----------------------------------------------------------------------------
drop policy if exists "marketplace_ads_select_own" on public.marketplace_ads;
drop policy if exists "marketplace_ads_select_published" on public.marketplace_ads;
drop policy if exists "marketplace_ads_select" on public.marketplace_ads;
create policy "marketplace_ads_select" on public.marketplace_ads
  for select using (status = 'published' or user_id = (select auth.uid()));

drop policy if exists "marketplace_ads_insert_own" on public.marketplace_ads;
create policy "marketplace_ads_insert_own" on public.marketplace_ads
  for insert with check (user_id = (select auth.uid()));

drop policy if exists "marketplace_ads_update_own" on public.marketplace_ads;
create policy "marketplace_ads_update_own" on public.marketplace_ads
  for update using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

drop policy if exists "marketplace_ads_delete_own" on public.marketplace_ads;
create policy "marketplace_ads_delete_own" on public.marketplace_ads
  for delete using (user_id = (select auth.uid()));


-- ----------------------------------------------------------------------------
-- 14j. CERTIFICATES — owner-only (sola lettura per l'utente; emessi dal backend)
-- ----------------------------------------------------------------------------
-- IT: L'utente legge i propri certificati. Niente INSERT/UPDATE/DELETE dal
--     client: i certificati vengono emessi dal backend (service role), che
--     bypassa la RLS. Aggiungiamo comunque una policy DELETE owner-only nel caso
--     l'utente voglia rimuovere un proprio certificato dall'archivio personale.
-- EN: The user reads their own certificates. No client INSERT/UPDATE: issued by
--     the backend (service role), which bypasses RLS. We still add an owner-only
--     DELETE policy in case the user wants to remove their own certificate from
--     their personal archive.
-- ----------------------------------------------------------------------------
drop policy if exists "certificates_select_own" on public.certificates;
create policy "certificates_select_own" on public.certificates
  for select using (user_id = (select auth.uid()));

drop policy if exists "certificates_delete_own" on public.certificates;
create policy "certificates_delete_own" on public.certificates
  for delete using (user_id = (select auth.uid()));


-- ----------------------------------------------------------------------------
-- 14k. COURSES — lettura pubblica, scrittura riservata (service role)
-- ----------------------------------------------------------------------------
-- IT: Chiunque può leggere i corsi (select using true). Nessuna policy di
--     scrittura: INSERT/UPDATE/DELETE sono possibili SOLO dal service role
--     (backend/staff), che bypassa la RLS.
-- EN: Anyone can read courses (select using true). No write policy: INSERT/
--     UPDATE/DELETE are possible ONLY from the service role (backend/staff),
--     which bypasses RLS.
-- ----------------------------------------------------------------------------
drop policy if exists "courses_select_public" on public.courses;
create policy "courses_select_public" on public.courses
  for select using (true);


-- ----------------------------------------------------------------------------
-- 14l. JOBS — lettura pubblica, scrittura riservata (service role)
-- ----------------------------------------------------------------------------
drop policy if exists "jobs_select_public" on public.jobs;
create policy "jobs_select_public" on public.jobs
  for select using (true);


-- ============================================================================
-- FLIGHT SUBSCRIBERS — iscrizioni avvisi volo settimanali
-- Nessuna RLS pubblica: accesso esclusivo tramite service role.
-- unsubscribe_token è un UUID separato dall'id primario, incluso
-- nel link di disiscrizione nelle email. Rotazione possibile senza
-- esporre l'id del record.
-- ============================================================================
create table if not exists public.flight_subscribers (
  id                uuid primary key default gen_random_uuid(),
  email             text not null,
  origin            text not null check (origin in ('MXP','FCO','TRN','VCE','NAP','BGY','LIN','PMO')),
  destination       text not null default 'CMB',
  max_price         integer check (max_price between 50 and 5000),
  active            boolean not null default true,
  unsubscribe_token uuid not null default gen_random_uuid(),
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  unique (email, origin, destination)
);
alter table public.flight_subscribers enable row level security;
drop trigger if exists set_flight_subscribers_updated_at on public.flight_subscribers;
create trigger set_flight_subscribers_updated_at
  before update on public.flight_subscribers
  for each row execute function public.set_updated_at();


-- ============================================================================
-- ============================================================================
-- STORAGE / ARCHIVIAZIONE FILE  —  bucket privato "documents"
-- ----------------------------------------------------------------------------
-- IT: I file caricati (PDF/immagini) NON vanno nel database, ma in un bucket
--     privato di Supabase Storage chiamato "documents". Crea il bucket
--     dall'interfaccia (Storage -> New bucket -> Name: documents, Public: OFF)
--     OPPURE de-commenta lo snippet qui sotto ed eseguilo.
--
--     Convenzione percorso file CONSIGLIATA:  <auth.uid()>/<nome-file>
--     così la prima cartella coincide con l'ID utente e le policy RLS sotto
--     garantiscono accesso SOLO al proprietario (owner-only). Salva lo stesso
--     percorso anche in documents.storage_path.
--
-- EN: Uploaded files (PDFs/images) do NOT go to the database, but to a PRIVATE
--     Supabase Storage bucket named "documents". Create it from the dashboard
--     (Storage -> New bucket -> Name: documents, Public: OFF) OR uncomment the
--     snippet below and run it.
--
--     RECOMMENDED file path convention:  <auth.uid()>/<file-name>
--     so the first folder equals the user ID and the RLS policies below grant
--     access ONLY to the owner. Store the same path in documents.storage_path.
--
-- ----------------------------------------------------------------------------
-- IT/EN: De-commenta TUTTO il blocco seguente per creare bucket + policy via SQL.
--        Uncomment the WHOLE block below to create the bucket + policies via SQL.
-- ----------------------------------------------------------------------------
--
-- Crea il bucket privato / Create the private bucket
insert into storage.buckets (id, name, public)
values ('documents', 'documents', false)
on conflict (id) do nothing;

-- RLS owner-only su storage.objects per il bucket 'documents'.
-- La RLS su storage.objects è già abilitata da Supabase.
-- Owner = prima cartella del percorso == (select auth.uid())
-- (storage.foldername(name))[1] è il primo segmento del path.

drop policy if exists "documents_storage_select_own" on storage.objects;
create policy "documents_storage_select_own" on storage.objects
  for select to authenticated
  using (
    bucket_id = 'documents'
    and (storage.foldername(name))[1] = (select auth.uid())::text
  );

drop policy if exists "documents_storage_insert_own" on storage.objects;
create policy "documents_storage_insert_own" on storage.objects
  for insert to authenticated
  with check (
    bucket_id = 'documents'
    and (storage.foldername(name))[1] = (select auth.uid())::text
  );

drop policy if exists "documents_storage_update_own" on storage.objects;
create policy "documents_storage_update_own" on storage.objects
  for update to authenticated
  using (
    bucket_id = 'documents'
    and (storage.foldername(name))[1] = (select auth.uid())::text
  )
  with check (
    bucket_id = 'documents'
    and (storage.foldername(name))[1] = (select auth.uid())::text
  );

drop policy if exists "documents_storage_delete_own" on storage.objects;
create policy "documents_storage_delete_own" on storage.objects
  for delete to authenticated
  using (
    bucket_id = 'documents'
    and (storage.foldername(name))[1] = (select auth.uid())::text
  );
--
-- 15. CONTATORE VISITE (migration-011)
--     Una riga al giorno con le visite reali, deduplicate per sessione
--     dall'API serverless (cookie tecnico di 30 minuti). Nessun dato
--     personale nel DB. Il client non accede mai: riceve il totale gia'
--     sommato da /api/visite.
--
create table if not exists public.visite_giornaliere (
  giorno     date primary key,
  reali      integer    not null default 0 check (reali >= 0),
  updated_at timestamptz not null default now()
);

alter table public.visite_giornaliere enable row level security;

create or replace function public.visite_registra(conta boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  g      date := (now() at time zone 'asia/colombo')::date;
  tot    integer;
begin
  if conta then
    insert into visite_giornaliere (giorno, reali)
    values (g, 1)
    on conflict (giorno) do update
      set reali      = visite_giornaliere.reali + 1,
          updated_at = now();
  end if;

  select coalesce(sum(reali), 0) into tot from visite_giornaliere;

  return jsonb_build_object(
    'base',   824,
    'giorni', greatest(0, g - date '2026-09-26'),
    'reali',  tot
  );
end;
$$;

revoke all on function public.visite_registra(boolean) from public, anon, authenticated;
grant execute on function public.visite_registra(boolean) to service_role;

--
-- ============================================================================
-- FINE / END — Easy Italia Hub schema
-- ============================================================================


-- ═══════════════════════════════════════════════════════════════
-- PARTE: migration-001 — correzioni schema/codice
-- ═══════════════════════════════════════════════════════════════
-- ============================================================================
-- Migration 001 — fix schema/code mismatches found during code audit
-- Run ONCE in the Supabase SQL Editor.
-- ============================================================================

-- 1. deadlines: rename due_date → date (matches eih-auth.js and localStorage shape)
do $$
begin
  if exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'deadlines' and column_name = 'due_date') and not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'deadlines' and column_name = 'date') then
    alter table public.deadlines rename column due_date to date;
  end if;
end $$;

drop index if exists idx_deadlines_due_date;
create index if not exists idx_deadlines_date on public.deadlines(date);


-- 2. permesso_practices:
--    a) add "data" JSONB column so eih-auth.js savePermesso can store the full object
--    b) add UNIQUE(user_id) so upsert onConflict:"user_id" works
alter table public.permesso_practices add column if not exists data jsonb;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.permesso_practices'::regclass
      and contype = 'u'
      and conname = 'permesso_practices_user_id_key'
  ) then
    alter table public.permesso_practices add constraint permesso_practices_user_id_key unique (user_id);
  end if;
end $$;


-- 3. subscriptions:
--    a) add Stripe tracking columns used by stripe-webhook.js
--    b) add UNIQUE(user_id) so webhook POST upsert on_conflict=user_id works
alter table public.subscriptions add column if not exists stripe_subscription_id text;
alter table public.subscriptions add column if not exists stripe_customer_id text;

create index if not exists idx_subscriptions_stripe_sub  on public.subscriptions(stripe_subscription_id);
create index if not exists idx_subscriptions_stripe_cust on public.subscriptions(stripe_customer_id);

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.subscriptions'::regclass
      and contype = 'u'
      and conname = 'subscriptions_user_id_key'
  ) then
    alter table public.subscriptions add constraint subscriptions_user_id_key unique (user_id);
  end if;
end $$;

-- profiles: allow Tamil language (schema CHECK was missing 'ta')
alter table public.profiles drop constraint if exists profiles_lang_check;
alter table public.profiles add constraint profiles_lang_check
  check (lang in ('it', 'en', 'si', 'ta'));


-- ═══════════════════════════════════════════════════════════════
-- PARTE: migration-002 — flight_subscribers
-- ═══════════════════════════════════════════════════════════════
-- ============================================================================
-- Migration 002 — tabella flight_subscribers per avvisi volo settimanali
-- Run ONCE in the Supabase SQL Editor.
-- ============================================================================

create table if not exists public.flight_subscribers (
  id          uuid        primary key default gen_random_uuid(),
  email       text        not null,
  origin      text        not null default 'MXP',
  destination text        not null default 'CMB',
  max_price   integer,
  active      boolean     not null default true,
  created_at  timestamptz not null default now()
);

create unique index if not exists flight_subscribers_route_key
  on public.flight_subscribers(email, origin, destination);

create index if not exists idx_flight_subscribers_active
  on public.flight_subscribers(active) where active = true;

-- Nessun accesso pubblico: solo il service role (webhook cron) può leggere/scrivere.
alter table public.flight_subscribers enable row level security;


-- ═══════════════════════════════════════════════════════════════
-- PARTE: migration-003 — permesso_practices.data
-- ═══════════════════════════════════════════════════════════════
-- ============================================================================
-- Migration 003 — permesso_practices: colonna data jsonb + DEFAULT user_id
-- ----------------------------------------------------------------------------
-- Problema: eih-auth.js:savePermesso usava upsert({ data: practice }) ma la
-- colonna 'data' non esisteva nel DDL originale (schema.sql aveva colonne
-- discrete). Aggiungiamo la colonna jsonb che preserva il payload completo
-- (inclusi campi come 'history'/'updatedAt' non mappati su colonne discrete).
--
-- Aggiungiamo anche DEFAULT auth.uid() su user_id così il client non deve
-- mandarlo esplicitamente (anche se eih-auth.js ora lo invia sempre).
-- ============================================================================

alter table public.permesso_practices
  add column if not exists data jsonb;

alter table public.permesso_practices
  alter column user_id set default auth.uid();


-- ═══════════════════════════════════════════════════════════════
-- PARTE: migration-004 — newsletter_subscribers
-- ═══════════════════════════════════════════════════════════════
-- migration-004: newsletter subscribers (double opt-in)

create table if not exists public.newsletter_subscribers (
  id                uuid        primary key default gen_random_uuid(),
  email             text        not null unique,
  name              text,
  confirmed         boolean     not null default false,
  confirmed_at      timestamptz,
  token             text        unique,
  token_expires_at  timestamptz,
  created_at        timestamptz not null default now()
);

alter table public.newsletter_subscribers enable row level security;

-- Solo service role può leggere/scrivere (nessun accesso client-side diretto)
drop policy if exists "service only" on public.newsletter_subscribers;
create policy "service only" on public.newsletter_subscribers
  using (false) with check (false);


-- ═══════════════════════════════════════════════════════════════
-- PARTE: migration-005 — revoca EXECUTE funzioni trigger
-- ═══════════════════════════════════════════════════════════════
-- migration-005: revoca EXECUTE a PUBLIC sulle funzioni trigger
-- Fix definitivo advisor: la revoca su anon/authenticated era inefficace
-- perché EXECUTE restava concesso a PUBLIC (ereditato da tutti i ruoli).
-- I trigger continuano a funzionare: non richiedono EXECUTE al ruolo chiamante.
-- Applicata il 2026-07-02 come "revoke_public_execute_trigger_functions".

revoke execute on function public.handle_new_user() from public, anon, authenticated;
revoke execute on function public.set_updated_at() from public, anon, authenticated;


-- ═══════════════════════════════════════════════════════════════
-- PARTE: migration-006 — mercatino: campi annuncio
-- ═══════════════════════════════════════════════════════════════
-- Migration 006 — Mercatino community: campi annuncio + protezione contatto.
-- Applicata su Supabase il 2026-07-13. Idempotente.

alter table public.marketplace_ads
  add column if not exists price_text     text,
  add column if not exists contact        text,
  add column if not exists expires_at     timestamptz,
  add column if not exists featured_until timestamptz;

create index if not exists idx_marketplace_ads_expires  on public.marketplace_ads(expires_at);
create index if not exists idx_marketplace_ads_featured on public.marketplace_ads(featured_until);

-- Contatto = dato personale: MAI leggibile dai visitatori anonimi.
-- anon riceve il select su tutte le colonne TRANNE "contact"; authenticated
-- mantiene il select pieno (RLS limita comunque le righe a published-o-proprie).
revoke select on public.marketplace_ads from anon;
grant select (id, user_id, category, title, body, price_cents, price_text,
              city, status, created_at, updated_at, expires_at, featured_until)
  on public.marketplace_ads to anon;


-- ═══════════════════════════════════════════════════════════════
-- PARTE: migration-007 — push_subscriptions
-- ═══════════════════════════════════════════════════════════════
-- Migration 007 — push_subscriptions (notifiche Web Push).
-- Applicata su Supabase il 2026-07-14. Idempotente.
create table if not exists public.push_subscriptions (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references auth.users(id) on delete cascade,
  endpoint   text not null unique,
  p256dh     text not null,
  auth       text not null,
  created_at timestamptz not null default now()
);
create index if not exists idx_push_subs_user on public.push_subscriptions(user_id);
alter table public.push_subscriptions enable row level security;
drop policy if exists "push_select_own" on public.push_subscriptions;
create policy "push_select_own" on public.push_subscriptions for select using (user_id = (select auth.uid()));
drop policy if exists "push_insert_own" on public.push_subscriptions;
create policy "push_insert_own" on public.push_subscriptions for insert with check (user_id = (select auth.uid()));
drop policy if exists "push_delete_own" on public.push_subscriptions;
create policy "push_delete_own" on public.push_subscriptions for delete using (user_id = (select auth.uid()));
revoke all on public.push_subscriptions from anon;


-- ═══════════════════════════════════════════════════════════════
-- PARTE: migration-008 — app_secrets
-- ═══════════════════════════════════════════════════════════════
-- Migration 008 — app_secrets: segreti applicativi letti solo dal backend.
-- RLS attiva senza policy = accesso solo via service role.
-- I VALORI (vapid_public, vapid_private) sono inseriti direttamente sul
-- database e NON sono in questo repository.
create table if not exists public.app_secrets (
  key   text primary key,
  value text not null
);
alter table public.app_secrets enable row level security;
revoke all on public.app_secrets from anon, authenticated;


-- ═══════════════════════════════════════════════════════════════
-- PARTE: migration-009 — badge esami e progressi corsi
-- ═══════════════════════════════════════════════════════════════
-- migration-009: Badge (esami) e progressi corsi. RLS owner-only.
-- Applicata al progetto lmbkskjezffizvivnqyc.

-- Badge ottenuti dagli esami (un record per tentativo; l'app legge il migliore).
create table if not exists public.user_badges (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  level text not null,
  score integer not null check (score >= 0 and score <= 100),
  created_at timestamptz not null default now()
);
alter table public.user_badges enable row level security;
drop policy if exists user_badges_sel on public.user_badges;
create policy user_badges_sel on public.user_badges for select to authenticated using (user_id = auth.uid());
drop policy if exists user_badges_ins on public.user_badges;
create policy user_badges_ins on public.user_badges for insert to authenticated with check (user_id = auth.uid());
drop policy if exists user_badges_del on public.user_badges;
create policy user_badges_del on public.user_badges for delete to authenticated using (user_id = auth.uid());
create index if not exists user_badges_user_idx on public.user_badges(user_id);

-- Progressi corsi (lezioni completate) usati da corsi.html via EIH_DB.table('course-progress').
create table if not exists public."course-progress" (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  lesson text not null,
  course text not null,
  created_at timestamptz not null default now()
);
alter table public."course-progress" enable row level security;
drop policy if exists cp_sel on public."course-progress";
create policy cp_sel on public."course-progress" for select to authenticated using (user_id = auth.uid());
drop policy if exists cp_ins on public."course-progress";
create policy cp_ins on public."course-progress" for insert to authenticated with check (user_id = auth.uid());
drop policy if exists cp_del on public."course-progress";
create policy cp_del on public."course-progress" for delete to authenticated using (user_id = auth.uid());
create index if not exists course_progress_user_idx on public."course-progress"(user_id);


-- ═══════════════════════════════════════════════════════════════
-- PARTE: migration-010 — subscriptions in sola lettura
-- ═══════════════════════════════════════════════════════════════
-- migration-010: hardening tabella "subscriptions" — sola lettura per il client.
-- Scopo: il piano (plan/status) deve essere gestito ESCLUSIVAMENTE dal webhook
-- Stripe (api/stripe-webhook.js) tramite la service role, che bypassa la RLS.
-- Le precedenti policy owner-only di INSERT/UPDATE/DELETE permettevano invece
-- a un utente autenticato di auto-promuoversi a "premium"/"premium_plus" con
-- la sola anon key (escalation di privilegio, latente finché il frontend non
-- legge la tabella). La SELECT owner-only resta: l'utente può vedere il proprio
-- piano; non può crearlo, modificarlo né cancellarlo.
--
-- Da applicare nel SQL Editor del progetto lmbkskjezffizvivnqyc.
-- Idempotente: sicuro da rieseguire.

drop policy if exists "subscriptions_insert_own" on public.subscriptions;
drop policy if exists "subscriptions_update_own" on public.subscriptions;
drop policy if exists "subscriptions_delete_own" on public.subscriptions;


-- ═══════════════════════════════════════════════════════════════
-- PARTE: migration-011 — contatore visite
-- ═══════════════════════════════════════════════════════════════
-- ═══════════════════════════════════════════════════════════════
-- migration-011.sql — Contatore visite del footer
--
-- Cosa fa:
--   • `visite_giornaliere`: una riga al giorno con le visite reali.
--     Le visite sono deduplicate per sessione dall'API serverless
--     (cookie tecnico di 30 minuti): nessun dato personale tocca il DB.
--   • `visite_registra(conta)`: RPC chiamata SOLO dall'API serverless
--     con la service key. Incrementa (se `conta`) e restituisce
--     { base, giorni, reali } — il totale mostrato all'utente è:
--         824 (base) + giorni×5 (crescita dal lancio) + reali (somma).
--
-- Sicurezza:
--   • RLS attivo, NESSUNA policy: anon/authenticated non vedono nulla.
--   • EXECUTE revocato a public/anon/authenticated, concesso a service_role.
--   • Il client non parla mai con questa tabella: riceve solo il numero
--     già sommato da /api/visite.
--
-- Nota: la base (824) e il ritmo (+5/giorno dal 26/09/2026) sono deliberatamente
-- nella funzione, unici punto di verità condivisi da API e fallback client.
-- ═══════════════════════════════════════════════════════════════

create table if not exists public.visite_giornaliere (
  giorno     date primary key,
  reali      integer    not null default 0 check (reali >= 0),
  updated_at timestamptz not null default now()
);

alter table public.visite_giornaliere enable row level security;

-- Nessuna policy creata di proposito: deny-all per i ruoli client.
-- service_role bypassa RLS e ha il grant sulla funzione qui sotto.

create or replace function public.visite_registra(conta boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  g      date := (now() at time zone 'asia/colombo')::date;  -- fuso della community
  tot    integer;
begin
  if conta then
    insert into visite_giornaliere (giorno, reali)
    values (g, 1)
    on conflict (giorno) do update
      set reali      = visite_giornaliere.reali + 1,
          updated_at = now();
  end if;

  select coalesce(sum(reali), 0) into tot from visite_giornaliere;

  return jsonb_build_object(
    'base',   824,
    'giorni', greatest(0, g - date '2026-09-26'),
    'reali',  tot
  );
end;
$$;

revoke all on function public.visite_registra(boolean) from public, anon, authenticated;
grant execute on function public.visite_registra(boolean) to service_role;


-- ═══════════════════════════════════════════════════════════════
-- PARTE: migration-012 — hardening, newsletter, tables n8n
-- ═══════════════════════════════════════════════════════════════
-- migration-012 — hardening + tabelle per newsletter/n8n.
-- Idempotente per quanto possibile. Da applicare nel SQL Editor del progetto
-- lmbkskjezffizvivnqyc PRIMA di attivare il digest e i workflow n8n 05/07.
--
-- Perché serve:
--   • newsletter: lingua, token di disiscrizione e data di disiscrizione;
--   • permesso_practices: upsert per user_id richiede UNIQUE(user_id);
--   • subscriptions: upsert Stripe per user_id richiede UNIQUE(user_id);
--   • content_calendar e news_items: tabelle usate dai workflow n8n;
--   • storage: limite di 10 MB e MIME consentiti per il bucket documents.
--
-- Le tabelle nuove sono service-only: RLS attiva senza policy e revoca dei
-- grant ad anon/authenticated. Il browser non le legge e non le scrive.

-- ── 1. Newsletter ──────────────────────────────────────────────────────────
alter table public.newsletter_subscribers
  add column if not exists lang text not null default 'it'
    check (lang in ('it', 'en', 'si', 'ta'));
alter table public.newsletter_subscribers
  add column if not exists unsubscribed_at timestamptz;
alter table public.newsletter_subscribers
  add column if not exists unsub_token uuid not null default gen_random_uuid();

create unique index if not exists idx_newsletter_unsub_token
  on public.newsletter_subscribers(unsub_token);
create index if not exists idx_newsletter_confirmed_lang
  on public.newsletter_subscribers(confirmed, lang);

-- Nessun accesso diretto dal browser: solo service role.
revoke all on public.newsletter_subscribers from anon, authenticated;

-- ── 2. Unicità per gli upsert ──────────────────────────────────────────────
-- Se una migrazione fallisce qui, ci sono righe doppie da riconciliare a mano:
-- non cancelliamo dati automaticamente.
create unique index if not exists uq_permesso_practices_user
  on public.permesso_practices(user_id);
create unique index if not exists uq_subscriptions_user
  on public.subscriptions(user_id);

-- Il piano non si tocca dal client: lo aggiorna solo il webhook Stripe con la
-- service role. La RLS di migration-010 già toglie le policy; qui togliamo
-- anche i grant, così non resta una via alternativa.
revoke insert, update, delete on public.subscriptions from anon, authenticated;

-- ── 3. Tabelle operative n8n ───────────────────────────────────────────────
create table if not exists public.content_calendar (
  id          uuid primary key default gen_random_uuid(),
  week_of     date not null,
  giorno      text,
  tipo        text,
  tema        text,
  caption_it  text,
  caption_si  text,
  hook        text,
  cta         text,
  status      text not null default 'draft'
                check (status in ('draft', 'approved', 'published', 'rejected')),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create index if not exists idx_content_calendar_week on public.content_calendar(week_of);
create index if not exists idx_content_calendar_status on public.content_calendar(status);

create table if not exists public.news_items (
  id           uuid primary key default gen_random_uuid(),
  title        text not null,
  link         text not null unique,
  description  text,
  source       text,
  title_si     text,
  published_at date,
  created_at   timestamptz not null default now()
);

create index if not exists idx_news_items_created on public.news_items(created_at desc);

alter table public.content_calendar enable row level security;
alter table public.news_items enable row level security;
-- Nessuna policy = solo service role (n8n e backend).
revoke all on public.content_calendar from anon, authenticated;
revoke all on public.news_items from anon, authenticated;

-- ── 4. Limiti upload documenti ─────────────────────────────────────────────
-- 10 MB, solo formati che l'archivio documenti può mostrare in sicurezza.
update storage.buckets
set file_size_limit = 10485760,
    allowed_mime_types = array['application/pdf', 'image/jpeg', 'image/png', 'image/webp']
where id = 'documents';

-- ── 5. Promemoria: stato di invio ──────────────────────────────────────────
-- Il cron Vercel (_digest.js) resta la fonte di verità per le email; questa
-- colonna serve solo se in futuro si attiva anche il workflow n8n 02.
alter table public.permesso_practices
  add column if not exists reminder_sent boolean not null default false;

-- ── Verifica rapida (facoltativa) ──────────────────────────────────────────
-- select tablename, rowsecurity from pg_tables
--   where schemaname = 'public' order by tablename;
-- select id, file_size_limit, allowed_mime_types from storage.buckets where id = 'documents';


-- ═══════════════════════════════════════════════════════════════
-- PARTE: migration-013 — viste statistiche dashboard
-- ═══════════════════════════════════════════════════════════════
-- ═══════════════════════════════════════════════════════════════
-- migration-013-statistiche.sql — Viste per la dashboard statistiche
--
-- Cosa fa:
--   • `v_stat_visite_giorno`      — visite reali per giorno (visite_giornaliere)
--   • `v_stat_iscrizioni_giorno`  — nuove iscrizioni account per giorno (auth.users)
--   • `v_stat_profili_giorno`     — profili creati per giorno, divisi per lingua
--   • `v_stat_newsletter_giorno`  — iscrizioni newsletter per giorno (confermate / in attesa)
--   • `v_stat_totali`             — totali complessivi in una sola riga
--
-- Sicurezza:
--   • Le viste leggono tabelle con RLS. Senza `security_invoker` girano come
--     owner (bypass RLS): per questo EXECUTE/SELECT è revocato a anon e
--     authenticated e concesso solo a service_role.
--   • Nessun dato personale (email, nomi): solo conteggi per giorno.
--
-- Nota: i click non sono registrati in Supabase. La dashboard mostra solo
-- visite, iscrizioni, profili e newsletter.
-- ═══════════════════════════════════════════════════════════════

-- 1) Visite reali per giorno (fuso della community: asia/colombo)
create or replace view public.v_stat_visite_giorno as
select
  giorno,
  reali,
  updated_at
from public.visite_giornaliere
order by giorno desc;

-- 2) Nuove iscrizioni account per giorno (UTC)
create or replace view public.v_stat_iscrizioni_giorno as
select
  (created_at at time zone 'UTC')::date as giorno,
  count(*)::integer as iscritti
from auth.users
group by 1
order by 1 desc;

-- 3) Profili creati per giorno e lingua
create or replace view public.v_stat_profili_giorno as
select
  (created_at at time zone 'UTC')::date as giorno,
  count(*)::integer as profili,
  count(*) filter (where lang = 'en')::integer as en,
  count(*) filter (where lang = 'it')::integer as it,
  count(*) filter (where lang = 'si')::integer as si,
  count(*) filter (where lang = 'ta')::integer as ta
from public.profiles
group by 1
order by 1 desc;

-- 4) Newsletter per giorno (confermate / in attesa)
create or replace view public.v_stat_newsletter_giorno as
select
  (created_at at time zone 'UTC')::date as giorno,
  count(*)::integer as iscritti,
  count(*) filter (where confirmed)::integer as confermati,
  count(*) filter (where not confirmed)::integer as in_attesa
from public.newsletter_subscribers
group by 1
order by 1 desc;

-- 5) Totali complessivi
create or replace view public.v_stat_totali as
select
  (select coalesce(sum(reali), 0) from public.visite_giornaliere)::integer as visite_reali,
  (select count(*) from auth.users)::integer as iscritti_totali,
  (select count(*) from public.profiles)::integer as profili_totali,
  (select count(*) from public.newsletter_subscribers)::integer as newsletter_totali,
  (select count(*) from public.newsletter_subscribers where confirmed)::integer as newsletter_confermati;

-- Permessi: solo service_role (nessun accesso da anon o utenti loggati)
revoke all on public.v_stat_visite_giorno     from public, anon, authenticated;
revoke all on public.v_stat_iscrizioni_giorno from public, anon, authenticated;
revoke all on public.v_stat_profili_giorno    from public, anon, authenticated;
revoke all on public.v_stat_newsletter_giorno from public, anon, authenticated;
revoke all on public.v_stat_totali            from public, anon, authenticated;

grant select on public.v_stat_visite_giorno     to service_role;
grant select on public.v_stat_iscrizioni_giorno to service_role;
grant select on public.v_stat_profili_giorno    to service_role;
grant select on public.v_stat_newsletter_giorno to service_role;
grant select on public.v_stat_totali            to service_role;


-- ═══════════════════════════════════════════════════════════════
-- PARTE: migration-014 - permessi ruoli API (nuovi progetti Supabase)
-- ═══════════════════════════════════════════════════════════════
grant all on all tables in schema public to anon, authenticated, service_role;
grant all on all sequences in schema public to anon, authenticated, service_role;
grant execute on all functions in schema public to anon, authenticated, service_role;

-- Funzioni dei trigger e RPC: esecuzione solo dove serve.
revoke execute on function public.handle_new_user() from public, anon, authenticated;
revoke execute on function public.set_updated_at() from public, anon, authenticated;
revoke all on function public.visite_registra(boolean) from public, anon, authenticated;
grant execute on function public.visite_registra(boolean) to service_role;

-- Mercatino: anon legge tutte le colonne TRANNE "contact".
revoke select on public.marketplace_ads from anon;
grant select (id, user_id, category, title, body, price_cents, price_text,
              city, status, created_at, updated_at, expires_at, featured_until)
  on public.marketplace_ads to anon;

-- Tabelle riservate (lettura/scrittura solo lato server o solo owner).
revoke all on public.push_subscriptions from anon;
revoke all on public.app_secrets from anon, authenticated;
revoke all on public.newsletter_subscribers from anon, authenticated;
revoke insert, update, delete on public.subscriptions from anon, authenticated;
revoke all on public.content_calendar from anon, authenticated;
revoke all on public.news_items from anon, authenticated;

-- Viste statistiche: solo service_role.
revoke all on public.v_stat_visite_giorno     from public, anon, authenticated;
revoke all on public.v_stat_iscrizioni_giorno from public, anon, authenticated;
revoke all on public.v_stat_profili_giorno    from public, anon, authenticated;
revoke all on public.v_stat_newsletter_giorno from public, anon, authenticated;
revoke all on public.v_stat_totali            from public, anon, authenticated;
grant select on public.v_stat_visite_giorno     to service_role;
grant select on public.v_stat_iscrizioni_giorno to service_role;
grant select on public.v_stat_profili_giorno    to service_role;
grant select on public.v_stat_newsletter_giorno to service_role;
grant select on public.v_stat_totali            to service_role;


-- ═══════════════════════════════════════════════════════════════
-- PARTE: migration-015 - allineamento bacheche (lavoro, forum, risposte)
-- ═══════════════════════════════════════════════════════════════
-- ═══════════════════════════════════════════════════════════════
-- Easy Italia Hub — migration-015: allineamento database alle pagine
--
-- Perché serve: bacheca Lavoro (lavoro.html), Forum (forum.html) e
-- Mercatino (mercatino.html) leggono/scrivono colonne e una tabella che
-- nel progetto originale erano state aggiunte a mano e non erano mai
-- finite in schema.sql / INSTALLA.sql. Sul nuovo progetto, con lo schema
-- del repository:
--   - jobs non aveva status, body, contract, schedule, housing,
--     no_experience, contact, expires_at → la query della bacheca dava
--     errore (colonna inesistente) e la bacheca restava vuota;
--   - community_posts non aveva category e author → il forum perdeva
--     categoria e autore dei post;
--   - community_replies non esisteva → le risposte del forum non si
--     potevano salvare né leggere.
--
-- Cosa fa: aggiunge le colonne mancanti, crea community_replies con
-- RLS e permessi corretti, allinea le policy di jobs a quelle di
-- community_posts/marketplace_ads.
--
-- È idempotente: si può rieseguire senza errori.
-- ═══════════════════════════════════════════════════════════════

-- ── 1. JOBS: campi della bacheca Lavoro ─────────────────────────
alter table public.jobs
  add column if not exists body          text,
  add column if not exists contract      text,
  add column if not exists schedule      text,
  add column if not exists housing       boolean not null default false,
  add column if not exists no_experience boolean not null default false,
  add column if not exists contact       text,
  add column if not exists status        text not null default 'published'
    check (status in ('draft', 'published', 'archived')),
  add column if not exists expires_at    timestamptz;

create index if not exists idx_jobs_status  on public.jobs(status);
create index if not exists idx_jobs_expires on public.jobs(expires_at);

drop policy if exists "jobs_select_public" on public.jobs;
create policy "jobs_select_public" on public.jobs
  for select using (status = 'published' or user_id = (select auth.uid()));

drop policy if exists "jobs_insert_own" on public.jobs;
create policy "jobs_insert_own" on public.jobs
  for insert with check (user_id = (select auth.uid()));

drop policy if exists "jobs_update_own" on public.jobs;
create policy "jobs_update_own" on public.jobs
  for update using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

drop policy if exists "jobs_delete_own" on public.jobs;
create policy "jobs_delete_own" on public.jobs
  for delete using (user_id = (select auth.uid()));

-- ── 2. COMMUNITY_POSTS: categoria e autore del forum ────────────
alter table public.community_posts
  add column if not exists category text,
  add column if not exists author   text;

-- ── 3. COMMUNITY_REPLIES: risposte del forum ────────────────────
create table if not exists public.community_replies (
  id         uuid primary key default gen_random_uuid(),
  post_id    uuid not null references public.community_posts(id) on delete cascade,
  user_id    uuid references auth.users(id) on delete set null,
  author     text,
  body       text not null,
  is_ai      boolean not null default false,
  created_at timestamptz not null default now()
);

create index if not exists idx_community_replies_post_id on public.community_replies(post_id);
create index if not exists idx_community_replies_user_id on public.community_replies(user_id);

alter table public.community_replies enable row level security;

-- Permessi tabella (migration-014 valeva solo per le tabelle già esistenti).
grant select on public.community_replies to anon, authenticated, service_role;
grant insert, update, delete on public.community_replies to authenticated;
grant all on public.community_replies to service_role;

drop policy if exists "community_replies_select" on public.community_replies;
create policy "community_replies_select" on public.community_replies
  for select to anon, authenticated
  using (
    exists (
      select 1 from public.community_posts p
      where p.id = community_replies.post_id and p.status = 'published'
    )
    or user_id = (select auth.uid())
  );

drop policy if exists "community_replies_insert_own" on public.community_replies;
create policy "community_replies_insert_own" on public.community_replies
  for insert to authenticated
  with check (user_id = (select auth.uid()));

drop policy if exists "community_replies_delete_own" on public.community_replies;
create policy "community_replies_delete_own" on public.community_replies
  for delete to authenticated
  using (user_id = (select auth.uid()));


-- ═══════════════════════════════════════════════════════════════
-- PARTE: migration-016 - ambiente di gestione (/gestione)
-- ═══════════════════════════════════════════════════════════════
-- ═══════════════════════════════════════════════════════════════
-- Easy Italia Hub — migration-016: ambiente di gestione (/gestione)
--
-- Cosa fa:
--   1) tabella admin_emails: elenco di chi può entrare in /gestione
--      (titolare e collaboratori, riconosciuti dall'email di Supabase Auth);
--   2) funzioni is_admin() e is_owner() (security definer);
--   3) policy RLS per leggere e moderare da /gestione: lavori, annunci,
--      forum e risposte, iscritti newsletter/voli, profili, visite, notizie;
--   4) primo titolare: wasapeiris@gmail.com (altri si aggiungono dalla
--      scheda "Collaboratori" dentro /gestione).
--
-- Nessuna nuova funzione serverless: /gestione è una pagina statica
-- (gestione.html) che parla direttamente con Supabase; la sicurezza sta
-- tutta nelle policy RLS qui sotto.
-- È idempotente: si può rieseguire senza errori.
-- ═══════════════════════════════════════════════════════════════

-- ── 1. ADMIN_EMAILS: chi può entrare in /gestione ───────────────
create table if not exists public.admin_emails (
  email      text primary key,
  role       text not null default 'collaboratore' check (role in ('titolare', 'collaboratore')),
  note       text,
  created_at timestamptz not null default now()
);

alter table public.admin_emails enable row level security;

revoke all on public.admin_emails from anon;
grant select, insert, update, delete on public.admin_emails to authenticated;
grant all on public.admin_emails to service_role;

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.admin_emails a
    where lower(a.email) = lower(coalesce(auth.jwt() ->> 'email', ''))
  );
$$;

create or replace function public.is_owner() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.admin_emails a
    where lower(a.email) = lower(coalesce(auth.jwt() ->> 'email', ''))
      and a.role = 'titolare'
  );
$$;

revoke all on function public.is_admin() from public;
revoke all on function public.is_owner() from public;
grant execute on function public.is_admin() to anon, authenticated, service_role;
grant execute on function public.is_owner() to authenticated, service_role;

-- admin_emails: leggono tutti gli admin, modificano solo i titolari.
-- Il titolare non può cancellare se stesso (evita di restare chiusi fuori).
drop policy if exists "admin_emails_select" on public.admin_emails;
create policy "admin_emails_select" on public.admin_emails
  for select to authenticated using (public.is_admin());

drop policy if exists "admin_emails_insert" on public.admin_emails;
create policy "admin_emails_insert" on public.admin_emails
  for insert to authenticated with check (public.is_owner());

drop policy if exists "admin_emails_update" on public.admin_emails;
create policy "admin_emails_update" on public.admin_emails
  for update to authenticated using (public.is_owner()) with check (public.is_owner());

drop policy if exists "admin_emails_delete" on public.admin_emails;
create policy "admin_emails_delete" on public.admin_emails
  for delete to authenticated
  using (public.is_owner() and lower(email) <> lower(coalesce(auth.jwt() ->> 'email', '')));

-- ── 2. CONTENUTI PUBBLICI: gli admin possono leggere e moderare ──
drop policy if exists "jobs_admin_all" on public.jobs;
create policy "jobs_admin_all" on public.jobs
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

drop policy if exists "community_posts_admin_all" on public.community_posts;
create policy "community_posts_admin_all" on public.community_posts
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

drop policy if exists "community_replies_admin_all" on public.community_replies;
create policy "community_replies_admin_all" on public.community_replies
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

drop policy if exists "marketplace_ads_admin_all" on public.marketplace_ads;
create policy "marketplace_ads_admin_all" on public.marketplace_ads
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

drop policy if exists "profiles_admin_select" on public.profiles;
create policy "profiles_admin_select" on public.profiles
  for select to authenticated using (public.is_admin());

-- ── 3. TABELLE RISERVATE: solo lettura per gli admin ────────────
-- Newsletter: gli admin leggono e possono cancellare un'iscrizione.
grant select, delete on public.newsletter_subscribers to authenticated;

drop policy if exists "newsletter_admin_select" on public.newsletter_subscribers;
create policy "newsletter_admin_select" on public.newsletter_subscribers
  for select to authenticated using (public.is_admin());

drop policy if exists "newsletter_admin_delete" on public.newsletter_subscribers;
create policy "newsletter_admin_delete" on public.newsletter_subscribers
  for delete to authenticated using (public.is_admin());

-- Avvisi voli: solo lettura.
drop policy if exists "flight_admin_select" on public.flight_subscribers;
create policy "flight_admin_select" on public.flight_subscribers
  for select to authenticated using (public.is_admin());

-- Visite giornaliere: solo lettura (per i numeri in Panoramica).
drop policy if exists "visite_admin_select" on public.visite_giornaliere;
create policy "visite_admin_select" on public.visite_giornaliere
  for select to authenticated using (public.is_admin());

-- Notizie (news_items): lettura e scrittura.
grant select, insert, update, delete on public.news_items to authenticated;

drop policy if exists "news_admin_all" on public.news_items;
create policy "news_admin_all" on public.news_items
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- ── 4. Primo titolare ────────────────────────────────────────────
insert into public.admin_emails (email, role, note)
values ('wasapeiris@gmail.com', 'titolare', 'titolare del progetto')
on conflict (email) do nothing;
