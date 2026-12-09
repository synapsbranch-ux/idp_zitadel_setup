# Deployment on Railway

## What gets deployed

| Railway resource | Kind | Notes |
|---|---|---|
| `gateway` | service from this repo (`services/gateway`) | the only public domain; port 8080 |
| `zitadel` | service from this repo (`services/zitadel`, official image) | private, port 8080, h2c |
| `login` | service from this repo (`services/login`, official image) | private, port 8080 |
| `notify` | service from this repo (`services/notify`) | private, port 8080; idle until HTTPS email is configured |
| `backup` | service from this repo (`services/backup`) | cron `0 */6 * * *` (UTC), exits after each run |
| `Postgres` | Railway PostgreSQL 18 (`postgres-ssl:18`) | volume `/var/lib/postgresql/data`, no public TCP proxy |
| `Redis` | Railway Redis | ZITADEL cache only |
| `backups` | Railway Storage Bucket | backup destination |

Service settings (all set in the template): root directory `/services/<name>`, watch path
`/services/<name>/**` (a commit only redeploys what it touches), restart policy *on failure* (10),
healthchecks `zitadel: /debug/ready`, `login: /ui/v2/login/ready`, `gateway: /healthz`,
`notify: /healthz` (900 s timeout for the first database initialization), memory limits
zitadel 2 GB, login 1 GB, gateway 512 MB, notify 256 MB, backup 1 GB.

## Inputs

Only values Railway cannot generate are asked. Generate the three keys with
`scripts/generate-keys.sh` **once per deployment** (never reuse them across deployments).

| Variable | Service | Value |
|---|---|---|
| `IDP_ADMIN_EMAIL` | zitadel | email (and login name) of the first instance administrator |
| `LOGIN_CLIENT_PUBLIC_KEY` | zitadel | from `generate-keys.sh` |
| `SYSTEM_USER_PRIVATE_KEY` | login | from `generate-keys.sh`; **seal it** after the deploy |
| `BACKUP_AGE_RECIPIENT` | backup | from `generate-keys.sh` (public key; the identity file stays offline) |

Generated per deployment by the template (`${{secret()}}`): `ZITADEL_MASTERKEY` (32 chars),
the ZITADEL database password, `IDP_ADMIN_INITIAL_PASSWORD`, `ZITADEL_SESSION_COOKIE_SECRET`.
Everything else is a reference (`${{Postgres.PGPASSWORD}}`, `${{gateway.RAILWAY_PUBLIC_DOMAIN}}`,
`${{Redis.REDIS_URL}}`, `${{backups.ACCESS_KEY_ID}}`...). Full list: [ENVIRONMENT_VARIABLES.md](ENVIRONMENT_VARIABLES.md).

## First deploy

1. Deploy the template (see [TEMPLATE.md](TEMPLATE.md)) with the four inputs.
2. Wait until all services are green. The first start creates the database, the instance, the
   administrator and the signing keys (2 to 4 minutes). Check from your machine:
   `scripts/healthcheck.sh https://<gateway domain>`
3. Open `https://<gateway domain>/ui/console`. Sign in with `IDP_ADMIN_EMAIL` and the value of
   `IDP_ADMIN_INITIAL_PASSWORD` (zitadel service → Variables). You must set a new password and
   enrol an MFA method. Then delete nothing: the variable is only read at the first start.
4. Secure the deployment:
   - copy `ZITADEL_MASTERKEY` to your password manager (needed to use any backup);
   - login service → Variables → `SYSTEM_USER_PRIVATE_KEY` → ⋮ → **Seal**;
   - create a break-glass service account (below);
   - configure email (below).

### Break-glass administrator

Per ZITADEL's [administrator hardening guide](https://zitadel.com/docs/guides/manage/console/administrator-hardening):
in the Console, *Users → Service accounts → New* in the `Administration` organization, give it the
**Instance Owner** role (*Instance → Administrators*), create a **personal access token** and keep
it offline. It lets you reach the Admin API if the login UI is ever unusable. The same token is
what `scripts/configure-email.sh` expects as `IDP_ADMIN_TOKEN`.

The first organization (`Administration`) is meant for instance administrators only; create one
organization per customer or application.

## Email

ZITADEL sends verification, invitation, password reset and one-time-code emails. Pick the mode that
your Railway plan allows.

### SMTP (Railway Pro, or any plan allowed to send SMTP)

Console → *Default settings → Email providers → SMTP*, or:

```bash
IDP_URL=https://auth.example.com IDP_ADMIN_TOKEN=<break-glass PAT> \
EMAIL_FROM_ADDRESS=no-reply@auth.example.com SMTP_PASSWORD=<Resend API key> \
scripts/configure-email.sh smtp
```

Defaults to Resend (`smtp.resend.com:2465`, implicit TLS, user `resend`). Any SMTP provider works
with `SMTP_HOST`/`SMTP_USER`. The password is stored encrypted by ZITADEL (master key), not in
Railway. You can delete the `notify` service.

### HTTPS (Free, Trial and Hobby plans: outbound SMTP is blocked)

ZITADEL's built-in HTTP email provider posts each message, signed, to
`https://<your domain>/notify/email`; the gateway forwards only that route to `notify`, which
checks the signature and sends through Resend's HTTPS API.

```bash
IDP_URL=https://auth.example.com IDP_ADMIN_TOKEN=<break-glass PAT> scripts/configure-email.sh http
# prints ZITADEL_SIGNING_KEY=...
```

Then on the `notify` service set and seal:

| Variable | Value |
|---|---|
| `ZITADEL_SIGNING_KEY` | the printed key |
| `RESEND_API_KEY` | a Resend API key with *sending access* only |
| `EMAIL_FROM` | `Identity <no-reply@your-domain>`, on a domain verified at Resend |
| `EMAIL_REPLY_TO` | optional |

`/healthz` of `notify` reports `"emailConfigured":true` once set. Failures are logged with the event
type and recipient domain only, never codes, links or addresses.

> Hobby note (verified 2026-12-08): Railway blocks ports 25, 465, 587 and 2525, but Resend's
> ports 2465 and 2587 currently connect, so SMTP mode with `SMTP_HOST=smtp.resend.com:2465` also
> works on Hobby today. Railway does not document this; prefer HTTPS mode on Hobby.

## Custom domain

1. `gateway` → Settings → Networking → *Custom domain* → `auth.example.com` (port 8080), and create
   the CNAME record Railway shows. Railway issues the certificate.
2. Set `ZITADEL_EXTERNALDOMAIN=auth.example.com` on `zitadel` and redeploy it. ZITADEL's setup step
   adds the domain to the instance and updates the Console redirect URIs
   ([`config_change`](https://github.com/zitadel/zitadel/blob/v4.21.0/cmd/setup/config_change.go)).
3. **Redeploy `login`** as well. Its `AUDIENCE` and `CUSTOM_REQUEST_HEADERS` reference
   `ZITADEL_EXTERNALDOMAIN`, but the running deployment keeps the old values: until it is
   redeployed, the login page fails (`Audience must contain client_id "https://<old domain>"` in the
   `zitadel` logs, React error #441 in the browser).
4. Set `PUBLIC_DOMAIN=${{zitadel.ZITADEL_EXTERNALDOMAIN}}` on `gateway`. ZITADEL answers on one
   domain only; every other host (the Railway domain, a second custom domain) is then redirected to
   it instead of returning "Instance not found".
5. Optional, a separate address for the Console: add a second custom domain to `gateway` (e.g.
   `identity-console.example.com`) and set `CONSOLE_DOMAIN` to it. Its root redirects to
   `https://auth.example.com/ui/console/`; the Console itself is served on the instance domain,
   where its redirect URIs are registered.

Consequences of changing the domain of an instance that is already in use:

- the OIDC issuer becomes `https://auth.example.com`: applications must update their issuer /
  discovery URL, and tokens issued under the old issuer fail issuer validation;
- passkeys and security keys are bound to the old domain and must be enrolled again;
- update redirect URIs that point to the old domain.

Choose the final domain before onboarding real users whenever possible.

## Private networking

Services talk over `*.railway.internal` (WireGuard-encrypted, dual-stack in environments created
after 2025-10-16). Postgres connections additionally use TLS (`sslmode=require`; Railway's image
uses a self-signed certificate, so the server identity is not verified, which is why the private
network is relied upon). Postgres, Redis and the workers have no public domain or TCP proxy; keep
it that way. For database maintenance see [BACKUP_RESTORE.md](BACKUP_RESTORE.md#administrative-database-access).

## Environments

Create staging/development as separate Railway environments (or projects) and deploy the template
into each: every environment gets its own Postgres, secrets, master key, keys and domain. Never point
a non-production environment at a production database.

## Local vs Railway

| | Local (`docker compose`) | Railway |
|---|---|---|
| URL | `http://localhost:8088` | `https://<domain>` (TLS at Railway's edge) |
| Postgres TLS | off | `sslmode=require` |
| Email | Mailpit (SMTP) or mock Resend (HTTPS mode) | Resend / your SMTP |
| Backups | `.local/backups` (rclone local) | Railway Bucket or S3/R2 |
| Test system user `idp-tests` (IAM_OWNER) | present | absent (only added temporarily for staging tests) |
| Secrets | `make init` | template generators + `generate-keys.sh` |
