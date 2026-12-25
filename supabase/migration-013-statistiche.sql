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
