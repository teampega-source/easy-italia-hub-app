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
