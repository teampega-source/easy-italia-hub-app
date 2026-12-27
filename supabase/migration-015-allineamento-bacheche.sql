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
