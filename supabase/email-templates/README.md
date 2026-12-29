# Template email Supabase Auth

Sorgenti dei 13 template email di Supabase Auth, in italiano (`it`), inglese (`en`), singalese (`si`) e tamil (`ta`). L'inglese e' il default: chi non ha una lingua salvata nel profilo riceve il ramo `{{ else }}`.

## Struttura

```
templates/<template>/<lingua>/subject.txt   oggetto
templates/<template>/<lingua>/body.html      corpo HTML (una riga, come in Supabase)
```

I template sono: `confirmation`, `email_change`, `email_changed_notification`, `identity_linked_notification`, `identity_unlinked_notification`, `invite`, `magic_link`, `mfa_factor_enrolled_notification`, `mfa_factor_unenrolled_notification`, `password_changed_notification`, `phone_changed_notification`, `reauthentication`, `recovery`.

## Modificare

1. Apri il file della lingua e del template da cambiare. I file finiscono con un a capo: viene ignorato in fase di build.
2. Non cambiare i segnaposto Go di Supabase, per esempio `{{ .ConfirmationURL }}`, `{{ .Token }}`, `{{ .Email }}`.
3. Ricompila:

```bash
node supabase/email-templates/build.mjs
```

Lo script crea `dist/` (ignorata da Git): per ogni template `<nome>.subject.txt` e `<nome>.content.html`, piu' `auth-config.json` con tutti i campi pronti per Supabase. Ogni ramo lingua viene avvolto in:

```
{{ if eq .Data.lang "it" }}...{{ else if eq .Data.lang "si" }}...{{ else if eq .Data.lang "ta" }}...{{ else }}English...{{ end }}
```

## Pubblicare su Supabase

Con il token di accesso Supabase in una variabile d'ambiente o nei secret del progetto (mai nel repository):

```bash
# controlla che i file locali siano uguali a Supabase
SUPABASE_ACCESS_TOKEN=... node supabase/email-templates/build.mjs --check

# aggiorna i 26 campi mailer_subjects_* e mailer_templates_*_content
SUPABASE_ACCESS_TOKEN=... node supabase/email-templates/build.mjs --apply
```

`SUPABASE_PROJECT_REF` e' facoltativo; il default e' `zgreknijkisqfrfattgn`. Senza `--apply` o `--check` lo script non tocca Supabase.

La lingua usata da Supabase arriva da `user_metadata.lang`. Le prove dal vivo del 29/12/2026 hanno verificato: registrazione in italiano (`lang = it`, email in italiano), magic link in singalese (`lang = si`, email in singalese), utente senza `lang` (email in inglese).
