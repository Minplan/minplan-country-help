# Minplan country help catalog

Public data and update repository for the emergency numbers and helplines
that the Minplan app and minplan.org show per country.

**Catalog:** https://minplan.github.io/minplan-country-help/country-help/current.json
(GitHub Pages). Every published revision stays available at
`country-help/versions/<revision>.json`, listed in
`country-help/versions/index.json`.

## How the catalog is kept up to date

1. **Monthly check** (`.github/workflows/country-help-refresh.yml`, the 1st of
   each month). Fetches the sources and builds a candidate catalog. Nothing is
   published. When the candidate differs from the approved catalog, the
   workflow opens a pull request `Catalog update <revision>: approval required`
   that lists every added, removed and changed record (and sends an e-mail
   when SMTP is configured). An older unapproved candidate is closed as
   superseded.
2. **Approval.** Merging the pull request approves it; closing it rejects it.
   Only approved changes reach `main`.
3. **Publication** (`.github/workflows/country-help-publish.yml`). Runs when
   an approved change reaches `main`: validates the catalog and its history
   entry, publishes it to GitHub Pages and checks that the public URL serves
   the new revision. Until then the previous revision stays published.
4. **Daily monitor** (`.github/workflows/country-help-monitor.yml`). Checks
   that the monthly check ran and completed, that the last publication
   succeeded, that the public URL serves the revision on `main`, and that no
   approval pull request has waited more than 14 days. It re-enables
   the monthly check if GitHub disabled it for inactivity. Each monthly
   check also records `country-help/last-check.json` on `main`, which keeps
   the repository active; that file is a status note, not catalog data.
5. **Alerts.** A failure opens one issue per workflow, `Minplan country-help
   alert: monthly check`, `… publication` or `… monitor` (and sends one
   e-mail when SMTP is configured); that workflow's recovery closes it.
   SMTP settings are repository secrets, never in the code.

## Rollback

Actions → **Minplan country-help publish** → Run workflow, with
`rollback_revision` set to an earlier revision (file name in
`country-help/versions` without `.json`). The workflow restores that revision
on `main`, publishes it and verifies the public URL. To return to a newer
revision, run it again with that revision. No revision is ever deleted.

## Dry run

Actions → **Minplan country-help publish** → Run workflow, with `dry_run`
enabled. Every check runs on the GitHub runner — including a rollback restore
and validation when `rollback_revision` is also given — but nothing is pushed
to `main`, deployed or closed, and no alert is opened. The public catalog is
unchanged. The `Dry run summary` step reports the revision that was validated
and staged.

## Repository settings

- Settings → Pages → Source: **GitHub Actions**.
- Settings → Actions → General → Workflow permissions: **Read and write
  permissions** and **Allow GitHub Actions to create and approve pull
  requests** (the monthly check opens the approval pull request and records
  `country-help/last-check.json` on `main`).
- Optional variable `MINPLAN_COUNTRY_HELP_CATALOG_URL`; without it the
  workflows use this repository's Pages address.
- Optional secrets `COUNTRY_HELP_SMTP_*` and `COUNTRY_HELP_ALERT_EMAIL` for
  e-mail alerts.

## How records are approved

1. **Automatic agreement.** A record from Hotline Helper (primary source) is
   included only when Emergency and Helplines API (control source) has the
   same phone number. Disagreement or missing data never replaces an approved
   record; the previous value is kept and reported in `diagnostics`.
2. **Verified records.** `country-help/verified-records.json` holds numbers
   that were verified by reading the official page or the service's own page
   (`source_url`, and a second page in `control_source_url` where one was
   found). They are added where the country has no record with the same
   number; they never replace an agreed record. That file is the only source
   of verified records: removing a record there removes it from the catalog.
   Each record states its audience (`all`, `adults` or
   `children_young_people`) and the date it was verified; re-check before
   `next_review`.
   A country may also list `local_names`: the official name in the
   country's language for a number that is already published (for example
   Japan's 119, `消防・救急`), each with an HTTPS `source_url`. Only that
   record's name changes; its number, record id and sources stay as approved.
3. **Human approval.** Every change from steps 1 and 2 is published only
   after the pull request is approved.

The catalog is guidance for finding help, not an official register. In an
emergency, call the local emergency number.

## Local checks

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tool\country-help\Test-CountryHelpPipeline.ps1
```

The same checks run on GitHub (`.github/workflows/country-help-tests.yml`)
under pwsh and Windows PowerShell 5.1 when the tools change, and on demand.
They pass with Windows' UTF-8 setting (code page 65001) too: curl's
config goes to standard input without a BOM.

## Licences

- Scripts, tests and workflows: MIT, see `LICENSE`.
- Catalog data: CC BY-SA 4.0, see `DATA-LICENSE.md`. It contains data derived
  from Emergency and Helplines API (CC BY-SA 4.0, derived from Wikipedia), so
  the same licence applies. Hotline Helper data is CC0 1.0. Phone numbers
  verified on official pages are facts with their source given per record.
