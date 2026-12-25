import pathlib
b = pathlib.Path('supabase')
s = (b / 'schema.sql').read_text(encoding='utf-8')
assert 'due_date' not in s.split('-- 5. PERMESSO_PRACTICES')[0].split('create table if not exists public.deadlines')[1]
assert 'drop trigger if exists set_flight_subscribers_updated_at' in s
def r(n):
    return (b / n).read_text(encoding='utf-8')
m1 = r('migration-001.sql').replace(
    "alter table public.deadlines rename column due_date to date;",
    "do $$\nbegin\n  if exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'deadlines' and column_name = 'due_date') and not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'deadlines' and column_name = 'date') then\n    alter table public.deadlines rename column due_date to date;\n  end if;\nend $$;", 1)
m4 = r('migration-004.sql').replace('create policy "service only" on public.newsletter_subscribers', 'drop policy if exists "service only" on public.newsletter_subscribers;\ncreate policy "service only" on public.newsletter_subscribers', 1)
m9 = r('migration-009.sql')
for pol, tbl in [('user_badges_sel', 'public.user_badges'), ('user_badges_ins', 'public.user_badges'), ('user_badges_del', 'public.user_badges'), ('cp_sel', 'public."course-progress"'), ('cp_ins', 'public."course-progress"'), ('cp_del', 'public."course-progress"')]:
    m9 = m9.replace(f'create policy {pol} on {tbl}', f'drop policy if exists {pol} on {tbl};\ncreate policy {pol} on {tbl}', 1)
parts = [
    ('schema.sql — tabelle, trigger, RLS, storage, contatore visite', s),
    ('migration-001 — correzioni schema/codice', m1),
    ('migration-002 — flight_subscribers', r('migration-002.sql')),
    ('migration-003 — permesso_practices.data', r('migration-003.sql')),
    ('migration-004 — newsletter_subscribers', m4),
    ('migration-005 — revoca EXECUTE funzioni trigger', r('migration-005.sql')),
    ('migration-006 — mercatino: campi annuncio', r('migration-006.sql')),
    ('migration-007 — push_subscriptions', r('migration-007.sql')),
    ('migration-008 — app_secrets', r('migration-008.sql')),
    ('migration-009 — badge esami e progressi corsi', m9),
    ('migration-010 — subscriptions in sola lettura', r('migration-010.sql')),
    ('migration-011 — contatore visite', r('migration-011.sql')),
    ('migration-012 — hardening, newsletter, tables n8n', r('migration-012-hardening.sql')),
    ('migration-013 — viste statistiche dashboard', r('migration-013-statistiche.sql')),
]
head = "-- ═══════════════════════════════════════════════════════════════\n-- INSTALLA.sql — installazione completa di Supabase per Easy Italia Hub\n--\n-- Cosa contiene: schema.sql + tutte le migrazioni 001-013, in ordine.\n-- Quando usarlo: su un progetto Supabase NUOVO (o vuoto).\n-- Come usarlo: Supabase → SQL Editor → New query → incolla tutto → Run.\n-- Crea anche il bucket privato \"documents\" e le viste statistiche dashboard.\n-- È idempotente: si può rieseguire senza errori.\n-- ═══════════════════════════════════════════════════════════════\n"
out = [head]
for title, body in parts:
    out.append("\n\n-- ═══════════════════════════════════════════════════════════════\n-- PARTE: " + title + "\n-- ═══════════════════════════════════════════════════════════════\n")
    out.append(body.strip() + "\n")
(b / 'INSTALLA.sql').write_text(''.join(out), encoding='utf-8')
print('scritto INSTALLA.sql', len(''.join(out)))
