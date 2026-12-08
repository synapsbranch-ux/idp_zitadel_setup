# ZITADEL Railway IDP Setup

A self-hosted, production-oriented [ZITADEL](https://zitadel.com) identity provider for
[Railway](https://railway.com): OAuth 2.0 / OpenID Connect / SAML, SSO, MFA and passkeys,
multi-tenant organizations, RBAC and service accounts, for any number of independent projects.
Every deployment has its own database, secrets, keys and identity data.

ZITADEL runs from its **official images, unmodified** (`ghcr.io/zitadel/zitadel`,
`ghcr.io/zitadel/zitadel-login`, v4.21.0, pinned by digest). Data, cache and backup storage use
**Railway's built-in Postgres, Redis and Storage Bucket**. Monitoring is Railway's own.

```mermaid
flowchart LR
  user((Users & apps)) -- HTTPS --> edge[Railway edge<br/>TLS]
  edge --> gw[gateway<br/>Caddy · only public service]
  gw -- "/ui/v2/login" --> login[login<br/>ZITADEL Login V2]
  gw -- "API, OIDC, SAML, gRPC, Console (h2c)" --> zitadel[zitadel<br/>ZITADEL API]
  gw -. "POST /notify/email (signed)" .-> notify[notify<br/>HTTPS email worker]
  login -- "API (system-user JWT)" --> zitadel
  zitadel --> pg[(Postgres<br/>Railway database)]
  zitadel --> redis[(Redis<br/>Railway cache)]
  zitadel -. "SMTP (Pro) or HTTPS webhook" .-> mail[Resend / SMTP]
  backup[backup<br/>cron every 6 h] --> pg
  backup -- "age-encrypted dumps" --> bucket[(backups<br/>Railway Bucket or S3/R2)]
```

| Service | Source | Purpose | Public |
|---|---|---|---|
| `gateway` | Caddy 2.11.9 + [`Caddyfile`](services/gateway/Caddyfile) | One domain for API, Console and Login; strips spoofable headers; hides `/debug` | **yes** |
| `zitadel` | official image + [hardened defaults](services/zitadel/Dockerfile) | IAM API, OIDC/SAML, Management Console | no |
| `login` | official Login V2 image | Sign-in, registration, MFA, password reset UI | no (through gateway) |
| `Postgres` | Railway PostgreSQL 18 | All identity data and uploaded branding | no |
| `Redis` | Railway Redis | ZITADEL cache (instance, organization, milestones); disposable | no |
| `backup` | [`backup.sh`](services/backup/backup.sh), Railway cron | Encrypted `pg_dump` every 6 h to the bucket | no (exits after each run) |
| `backups` | Railway Storage Bucket | Backup destination (swap for S3/R2 for off-Railway copies) | no |
| `notify` | [Go worker](services/notify), stdlib only | HTTPS email for plans without outbound SMTP; idle otherwise | no (one signed route through gateway) |

## Deploy on Railway

[![Deploy on Railway](https://railway.com/button.svg)](https://railway.com/deploy/zitadel-identity-provider)

1. **Generate the per-deployment keys** (Railway cannot generate key pairs):
   ```bash
   git clone https://github.com/synapsbranch-ux/idp_zitadel_setup && cd idp_zitadel_setup
   scripts/generate-keys.sh
   ```
   It prints `LOGIN_CLIENT_PUBLIC_KEY`, `SYSTEM_USER_PRIVATE_KEY` and `BACKUP_AGE_RECIPIENT`, and
   writes the backup decryption identity to a file: **store that file offline**, never in Railway.
2. **[Deploy the template](https://railway.com/deploy/zitadel-identity-provider)**, paste the three values and your admin email (`IDP_ADMIN_EMAIL`).
   Everything else is generated (`${{secret()}}`) or wired by reference.
3. **Wait for the services to turn healthy** (first start initializes the database, about 2-4 min).
4. **Sign in**: open `https://<gateway domain>/ui/console`, user = your admin email, password =
   the `IDP_ADMIN_INITIAL_PASSWORD` variable of the `zitadel` service. You must change it and
   enrol an MFA method (TOTP or passkey) on first sign-in.
5. **Right after the first deploy**: copy `ZITADEL_MASTERKEY` (zitadel service) to your password
   manager, seal `SYSTEM_USER_PRIVATE_KEY` (login service), and configure email (below).

Full guide: [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md) · template details: [docs/TEMPLATE.md](docs/TEMPLATE.md).

> [!WARNING]
> The domain used at first start becomes the OIDC **issuer** and the passkey relying party.
> Use your final domain (e.g. `auth.example.com`) from the start if you can; changing it later is
> supported but breaks existing passkeys and clients pinned to the old issuer
> ([details](docs/DEPLOYMENT.md#custom-domain)).

> [!CAUTION]
> `ZITADEL_MASTERKEY` encrypts secrets in the database. It is generated once and must never
> change. Without it a database backup cannot be used.

## Email: SMTP or HTTPS

| Your Railway plan | Mode | Setup |
|---|---|---|
| Pro (outbound SMTP allowed) | ZITADEL's native SMTP to Resend `smtp.resend.com:465/587` or any SMTP | `scripts/configure-email.sh smtp` or Console |
| Free / Trial / Hobby (SMTP blocked) | ZITADEL HTTP provider → `notify` worker → Resend HTTPS API | `scripts/configure-email.sh http`, then set 3 variables on `notify` |

Verified on a Hobby workspace (2026-12-08): ports 25, 465, 587 and 2525 are blocked, while Resend's
alternative ports 2465 and 2587 connect. That is undocumented by Railway and may change, so the
HTTPS mode is the reliable option on Hobby. Details: [docs/DEPLOYMENT.md#email](docs/DEPLOYMENT.md#email).

## Storage and backups

- **Primary data**: Railway Postgres on a persistent volume. ZITADEL keeps everything there,
  including uploaded logos. All other services are stateless.
- **Cache**: Railway Redis. Losing it loses nothing (ZITADEL falls back to Postgres).
- **Backups** (every 6 h, 30 daily + 12 monthly kept): `pg_dump` encrypted with
  [age](https://age-encryption.org) to *your public key*, uploaded to the Railway Bucket with a
  SHA-256 checksum and read-back check. Railway never holds the decryption key.
  Point `BACKUP_S3_*` at Cloudflare R2, AWS S3 or Backblaze B2 for copies outside Railway.
- **Railway native volume backups and Postgres PITR**: Pro plan only; turn them on as a second layer.

Restore procedure and recovery drills: [docs/BACKUP_RESTORE.md](docs/BACKUP_RESTORE.md).

## Local development

```bash
make init          # .env with fresh local secrets and keys
make up            # http://localhost:8088/ui/console  ·  Mailpit: http://localhost:8026
make test          # notify unit tests, integration tests, browser tests
make up-http-email # same stack in HTTPS-email mode
make up-cache      # with Redis
make backup && make restore
```

`make help` lists every command. Local credentials are for your machine only.

## Security in short

- One public service; Postgres, Redis and workers are private. Client-supplied `Forwarded`,
  `X-Zitadel-*` and `X-Forwarded-Port/Prefix` headers are removed at the gateway.
- Hardened instance defaults: no self-registration, MFA required, 12+ character passwords,
  lockout after 10 failures, 1 h tokens, no username enumeration, org domains verified by DNS,
  usage telemetry off.
- The login authenticates with a short-lived JWT signed by a per-deployment key, not a stored
  token. That key carries ZITADEL's `IAM_LOGIN_CLIENT` role, which can grant instance roles:
  treat it like an administrator credential ([threat model](docs/THREAT_MODEL.md)).
- Images pinned by digest; Dependabot, gitleaks, Trivy and ShellCheck in CI.

See [SECURITY.md](SECURITY.md) and [docs/THREAT_MODEL.md](docs/THREAT_MODEL.md).

## Cost

Measured and estimated figures are in [docs/COST_ANALYSIS.md](docs/COST_ANALYSIS.md).

## Documentation

[Architecture](docs/ARCHITECTURE.md) · [Deployment](docs/DEPLOYMENT.md) · [Template](docs/TEMPLATE.md) ·
[Variables](docs/ENVIRONMENT_VARIABLES.md) · [Backup & restore](docs/BACKUP_RESTORE.md) ·
[Upgrading](docs/UPGRADING.md) · [Troubleshooting](docs/TROUBLESHOOTING.md) ·
[Integration](docs/INTEGRATION.md) · [Threat model](docs/THREAT_MODEL.md) · [Test report](docs/TEST_REPORT.md)

Upstream: [ZITADEL docs](https://zitadel.com/docs) · [Railway docs](https://docs.railway.com) ·
[Caddy](https://caddyserver.com/docs) · [Resend](https://resend.com/docs)
