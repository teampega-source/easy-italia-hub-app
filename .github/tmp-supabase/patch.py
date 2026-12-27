#!/usr/bin/env python3
# Patch temporaneo: migration-014 + INSTALLA.sql + SUPABASE-SETUP.md (idempotente)
import os
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
MIG = '-- ═══════════════════════════════════════════════════════════════\n-- Easy Italia Hub — migration-014: permessi tabelle per i ruoli API\n--\n-- Perché serve: i progetti Supabase creati oggi NON concedono più\n-- SELECT/INSERT/UPDATE/DELETE ad anon, authenticated e service_role sulle\n-- tabelle create in public (restano solo TRUNCATE/REFERENCES/TRIGGER).\n-- Il progetto originale era stato creato con i vecchi permessi di default,\n-- quindi lo schema e le migrazioni 001-013 non contengono GRANT di tabella:\n-- su un progetto nuovo ogni query falliva con 42501 "permission denied".\n--\n-- Cosa fa: ripristina lo stesso modello di permessi del progetto originale:\n--   1) grant ampio ai ruoli API (la sicurezza vera resta nelle policy RLS,\n--      attive su tutte le 21 tabelle);\n--   2) riapplica le revoche di sicurezza già previste dalle migrazioni\n--      005-013 (funzioni trigger, contatti del mercatino, segreti, newsletter,\n--      push, tabelle interne, viste statistiche).\n--\n-- È idempotente: si può rieseguire senza errori.\n-- ═══════════════════════════════════════════════════════════════\n\ngrant all on all tables in schema public to anon, authenticated, service_role;\ngrant all on all sequences in schema public to anon, authenticated, service_role;\ngrant execute on all functions in schema public to anon, authenticated, service_role;\n\n-- Funzioni dei trigger e RPC: esecuzione solo dove serve.\nrevoke execute on function public.handle_new_user() from public, anon, authenticated;\nrevoke execute on function public.set_updated_at() from public, anon, authenticated;\nrevoke all on function public.visite_registra(boolean) from public, anon, authenticated;\ngrant execute on function public.visite_registra(boolean) to service_role;\n\n-- Mercatino: anon legge tutte le colonne TRANNE "contact".\nrevoke select on public.marketplace_ads from anon;\ngrant select (id, user_id, category, title, body, price_cents, price_text,\n              city, status, created_at, updated_at, expires_at, featured_until)\n  on public.marketplace_ads to anon;\n\n-- Tabelle riservate (lettura/scrittura solo lato server o solo owner).\nrevoke all on public.push_subscriptions from anon;\nrevoke all on public.app_secrets from anon, authenticated;\nrevoke all on public.newsletter_subscribers from anon, authenticated;\nrevoke insert, update, delete on public.subscriptions from anon, authenticated;\nrevoke all on public.content_calendar from anon, authenticated;\nrevoke all on public.news_items from anon, authenticated;\n\n-- Viste statistiche: solo service_role.\nrevoke all on public.v_stat_visite_giorno     from public, anon, authenticated;\nrevoke all on public.v_stat_iscrizioni_giorno from public, anon, authenticated;\nrevoke all on public.v_stat_profili_giorno    from public, anon, authenticated;\nrevoke all on public.v_stat_newsletter_giorno from public, anon, authenticated;\nrevoke all on public.v_stat_totali            from public, anon, authenticated;\ngrant select on public.v_stat_visite_giorno     to service_role;\ngrant select on public.v_stat_iscrizioni_giorno to service_role;\ngrant select on public.v_stat_profili_giorno    to service_role;\ngrant select on public.v_stat_newsletter_giorno to service_role;\ngrant select on public.v_stat_totali            to service_role;\n'

def main():
    p = os.path.join(ROOT, "supabase", "migration-014-permessi-ruoli-api.sql")
    if not os.path.exists(p):
        open(p, "w", encoding="utf-8").write(MIG)
        print("creata migration-014")
    ins = os.path.join(ROOT, "supabase", "INSTALLA.sql")
    s = open(ins, encoding="utf-8").read()
    if "migration-014" not in s:
        s = s.replace("-- Cosa contiene: schema.sql + tutte le migrazioni 001-013, in ordine.",
                      "-- Cosa contiene: schema.sql + tutte le migrazioni 001-014, in ordine.", 1)
        tail = "grant select on public.v_stat_totali            to service_role;"
        assert s.rstrip().endswith(tail), "tail inatteso"
        sep = MIG.splitlines()[0]
        body = MIG.split(sep, 2)[2].lstrip("\n")
        section = "\n\n" + sep + "\n-- PARTE: migration-014 - permessi ruoli API (nuovi progetti Supabase)\n" + sep + "\n" + body
        s = s.rstrip() + "\n" + section
        open(ins, "w", encoding="utf-8").write(s)
        print("INSTALLA.sql aggiornato")
    md = os.path.join(ROOT, "SUPABASE-SETUP.md")
    t = open(md, encoding="utf-8").read()
    t = t.replace("schema + migrazioni 001-013 + viste statistiche", "schema + migrazioni 001-014 + viste statistiche")
    t = t.replace("schema + migrazioni 001-013 (per un progetto nuovo)", "schema + migrazioni 001-014 (per un progetto nuovo)")
    t = t.replace("`schema.sql` + migrazioni 001-013 in ordine", "`schema.sql` + migrazioni 001-014 in ordine")
    open(md, "w", encoding="utf-8").write(t)
    inst = open(ins, encoding="utf-8").read()
    assert "migration-014" in inst and "001-014" in inst
    assert "001-014" in open(md, encoding="utf-8").read()
    print("OK")

if __name__ == "__main__":
    main()
