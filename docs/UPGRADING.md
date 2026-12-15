# Upgrading

## Pinned versions

| Component | Version | Where |
|---|---|---|
| ZITADEL + Login V2 | v4.21.0 (**always the same tag**) | `services/zitadel/Dockerfile`, `services/login/Dockerfile` |
| Caddy | 2.11.9 | `services/gateway/Dockerfile` |
| Postgres | 18 (Railway image) | Railway service |
| Alpine (backup) | 3.25 | `services/backup/Dockerfile` |
| Go (notify build) | 1.27.5 | `services/notify/Dockerfile` |

Images are pinned by tag **and** digest. Dependabot proposes weekly updates
([`.github/dependabot.yml`](../.github/dependabot.yml)); ZITADEL and Login are grouped in one PR.
The Login build patches the official image (JWT `iat` dated 60 s in the past, see [TROUBLESHOOTING.md](TROUBLESHOOTING.md)); it checks its pattern and **fails the build** if a new Login version changes it. Then re-read how `setIssuedAt` is called for the system token in the new image, update the pattern in `services/login/Dockerfile`, or drop the patch if the upstream now allows clock skew.

## Procedure

```mermaid
flowchart LR
  notes[Release notes<br/>& advisories] --> backup[Run backup] --> staging[Upgrade staging] --> tests[Tests] --> prod[Production]
```

1. Read the release notes and security advisories of every version in between.
2. Run a backup in the target environment: `railway run-cron` on the `backup` service, or
   dashboard → `backup` → *Run now*. Check the log for `backup uploaded`.
3. Merge the PR into the branch your **staging** environment deploys, or update staging first.
4. Test staging: `scripts/healthcheck.sh https://<staging domain>`, then the integration tests:
   `IDP_URL=https://<staging domain> node --test --test-concurrency=1 'tests/integration/*.test.mjs'`
   (with the test credentials for that environment), plus a manual sign-in.
5. Upgrade production the same way.

## Migrations and rollback

Migrations run at start (`start-from-init`). They are **not** reverted when you roll back the image.
Rolling back to an older image on a migrated database is not supported by this template.

Rollback = restore the pre-upgrade backup with the old image and the same master key
([BACKUP_RESTORE.md](BACKUP_RESTORE.md)). Data written after the backup is lost.

## Postgres major versions

Use Railway's database upgrade feature (Pro) or dump/restore: run a backup, create a new Postgres
service on the new major version, restore with `restore.sh`, point the references
(`ZITADEL_DATABASE_POSTGRES_HOST`, `PGHOST`, admin variables) to it. Check the ZITADEL release notes
for supported Postgres versions first. Not verified on this template.
