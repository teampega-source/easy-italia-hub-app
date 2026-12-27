-- ═══════════════════════════════════════════════════════════════
-- Easy Italia Hub — migration-014: permessi tabelle per i ruoli API
--
-- Perché serve: i progetti Supabase creati oggi NON concedono più
-- SELECT/INSERT/UPDATE/DELETE ad anon, authenticated e service_role sulle
-- tabelle create in public (restano solo TRUNCATE/REFERENCES/TRIGGER).
-- Il progetto originale era stato creato con i vecchi permessi di default,
-- quindi lo schema e le migrazioni 001-013 non contengono GRANT di tabella:
-- su un progetto nuovo ogni query falliva con 42501 "permission denied".
--
-- Cosa fa: ripristina lo stesso modello di permessi del progetto originale:
--   1) grant ampio ai ruoli API (la sicurezza vera resta nelle policy RLS,
--      attive su tutte le 21 tabelle);
--   2) riapplica le revoche di sicurezza già previste dalle migrazioni
--      005-013 (funzioni trigger, contatti del mercatino, segreti, newsletter,
--      push, tabelle interne, viste statistiche).
--
-- È idempotente: si può rieseguire senza errori.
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
