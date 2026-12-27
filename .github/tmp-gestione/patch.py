#!/usr/bin/env python3
# Ricompone gestione.html dalle parti e aggiorna INSTALLA.sql + documentazione.
import base64, gzip
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

def rw(rel, fn):
    p = ROOT / rel
    s = p.read_text(encoding="utf-8")
    s2 = fn(s)
    if s2 is not None and s2 != s:
        p.write_text(s2, encoding="utf-8")
        print("aggiornato", rel)

tmp = ROOT / ".github/tmp-gestione"
b64 = "".join((tmp / ("part%d.b64" % i)).read_text().strip() for i in (1, 2, 3))
html = gzip.decompress(base64.b64decode(b64))
(ROOT / "gestione.html").write_bytes(html)
print("scritto gestione.html", len(html), "byte")

mig = (ROOT / "supabase/migration-016-ambiente-gestione.sql").read_text(encoding="utf-8")

def installa(s):
    old = "schema.sql + tutte le migrazioni 001-015, in ordine."
    if old in s:
        s = s.replace(old, "schema.sql + tutte le migrazioni 001-016, in ordine.", 1)
    if "migration-016" not in s:
        if not s.endswith("\n"):
            s += "\n"
        s += ("\n\n-- ═══════════════════════════════════════════════════════════════\n"
              "-- PARTE: migration-016 - ambiente di gestione (/gestione)\n"
              "-- ═══════════════════════════════════════════════════════════════\n") + mig
    return s
rw("supabase/INSTALLA.sql", installa)

def setup(s):
    s = s.replace("001-015", "001-016")
    old = "- Auth: Site URL `https://easyitaliahub.it`, Redirect URLs `https://easyitaliahub.it/**`."
    new = old + "\n- Ambiente di gestione: `https://easyitaliahub.it/gestione` (solo titolare e collaboratori in `admin_emails`)."
    if old in s and "/gestione" not in s:
        s = s.replace(old, new, 1)
    return s
rw("SUPABASE-SETUP.md", setup)

def resume(s):
    old = "- **Supabase, da completare (dati dell'utente):**"
    add = "- **Ambiente di gestione** — `/gestione` (pagina statica `gestione.html`): login Supabase, tabella `admin_emails` (titolare: wasapeiris@gmail.com). Gestisce iscritti, visite, lavori, mercatino, forum, utenti, notizie e collaboratori. Migration-016.\n"
    if "/gestione" not in s and old in s:
        s = s.replace(old, add + old, 1)
    return s
rw("RESUME.md", resume)
print("fatto")
