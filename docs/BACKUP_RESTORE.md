# Backup and restore

## Layers

| Layer | Plan | What | Default |
|---|---|---|---|
| Encrypted `pg_dump` (`backup` service) | all | every 6 h (`0 */6 * * *` UTC) to the Railway Bucket; S3, R2 and B2 supported via `BACKUP_S3_*` | on |
| Railway native volume backups | Pro | snapshots of the Postgres volume | off, enable as second layer |
| Postgres point-in-time recovery | Pro | Railway feature | off, enable as second layer |

Retention: daily objects 30 days (`BACKUP_RETENTION_DAYS`), the first backup of each month is kept
in `monthly/` for 365 days (`BACKUP_MONTHLY_RETENTION_DAYS`, about 12 copies). Both configurable.

Recovery objectives are **targets, not guarantees**: RPO = 6 h (schedule); RTO measured at 21 s for
a small database (see below), plus your time to act.

## Encryption

- Keys: post-quantum hybrid age keys (`age-keygen -pq`), created by `scripts/generate-keys.sh`.
- Railway holds only the **recipient** (public key, `BACKUP_AGE_RECIPIENT`); the job cannot decrypt.
- The **identity** (private key) stays offline (password manager). Without it no backup can be read.
- Several recipients (comma-separated) allow key rotation and a second holder.

## Integrity

1. `pg_restore --list` on the dump before encryption (archive must be readable);
2. `sha256` sidecar uploaded next to each `.dump.age`;
3. read-back: the uploaded object is downloaded and its checksum compared (`BACKUP_VERIFY_UPLOAD`);
4. restore verifies the sidecar and runs `pg_restore --list` again after decryption.

## Restore procedure

`restore.sh` ships in the backup image. Run it from an operator machine or a one-off container;
never put the identity in Railway.

1. Stop `zitadel` (and `login`) so nothing writes during the restore.
2. Make sure the target database and its owner exist. On a fresh Postgres, as admin:
   ```sql
   CREATE ROLE zitadel LOGIN PASSWORD '<ZITADEL_DATABASE_POSTGRES_USER_PASSWORD>';
   CREATE DATABASE zitadel OWNER zitadel;
   ```
3. Restore:
   ```bash
   export BACKUP_S3_ENDPOINT=... BACKUP_S3_BUCKET=... BACKUP_S3_ACCESS_KEY_ID=... BACKUP_S3_SECRET_ACCESS_KEY=...
   export PGHOST=... PGUSER=zitadel PGPASSWORD=... PGDATABASE=zitadel
   export BACKUP_AGE_IDENTITY_FILE=/secure/backup-age-identity.txt
   restore.sh list                                   # daily/ and monthly/
   RESTORE_CONFIRM=zitadel restore.sh latest         # or daily/<name>.dump.age
   ```
   `RESTORE_CONFIRM` must equal `PGDATABASE`. The restore runs
   `pg_restore --clean --if-exists --no-owner --no-privileges --single-transaction --exit-on-error`:
   all or nothing.
4. Start `zitadel` with the **same `ZITADEL_MASTERKEY`** as the deployment that made the backup, and
   the same `ZITADEL_EXTERNALDOMAIN` (the instance is looked up by domain).
5. Check: `scripts/healthcheck.sh https://<domain>`, sign in, issue a token.

Locally: `make backup` and `make restore`.

## Administrative database access

Postgres has **no public TCP proxy** by default. For maintenance (e.g. a restore from your machine):

1. add a TCP proxy to the Postgres service temporarily;
2. use it only from your machine, for the task at hand;
3. remove the TCP proxy;
4. rotate the database password afterwards (Railway "reset database password"), then update the
   references that depend on it and redeploy.

Alternatively run `restore.sh` in a one-off container inside the project's private network.

## Master key

`ZITADEL_MASTERKEY` decrypts signing keys and stored secrets. Keep it in a password manager right
after the first deploy. It must equal the key of the deployment that made the backup: without it the
encrypted signing keys and secrets in the backup cannot be decrypted. The master key cannot be rotated.

## Restore drill

[`tests/recovery/restore-drill.sh`](../tests/recovery/restore-drill.sh) restores the newest backup
into a throwaway Postgres, starts ZITADEL on it with the deployment's master key and checks OIDC
discovery, signing keys, the admin API and token issuance. It is read-only for the source
deployment. Locally: `make test-recovery`. Run a drill after every restore-related change and
periodically (suggested: monthly).

## Verified results

On Railway staging (Hobby plan):

- the cron backup ran in **6 s** (389 KB dump); the monthly copy was kept and retention ran;
- a post-quantum-encrypted backup was downloaded from the Railway Bucket and restored **off
  Railway** into a fresh Postgres 18;
- ZITADEL started on it with the staging master key: issuer correct, JWKS present, 6 organizations
  restored, a new client-credentials token was issued (signing keys decrypted);
- **21 s** from download to a working instance (small database).

Not verified: restore times for large databases; restores using Railway volume backups or PITR.
