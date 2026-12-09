# Environment variables

Two sources:

- **Image defaults** (`ENV` in `services/*/Dockerfile`): static, non-secret. A Railway variable with
  the same name overrides them.
- **Railway variables** (below): generators `${{secret(n)}}`, references `${{service.VAR}}` and
  the four template inputs.

Railway injects `PORT=8080` into every service; all services listen on 8080.

Legend: **Req** = required, **Opt** = optional · **Secret** = handle as a secret (seal where noted).

## zitadel

| Variable | Purpose | Req | Value / default | Secret | Format |
|---|---|---|---|---|---|
| `ZITADEL_MASTERKEY` | Encrypts secrets and keys in the database. Never change it | Req | `${{secret(32)}}` | yes, keep a copy offline | exactly 32 chars |
| `ZITADEL_EXTERNALDOMAIN` | Public domain; becomes the OIDC issuer and passkey RP | Req | `${{gateway.RAILWAY_PUBLIC_DOMAIN}}` (or your custom domain) | no | hostname |
| `ZITADEL_DATABASE_POSTGRES_HOST` | Database host | Req | `${{Postgres.RAILWAY_PRIVATE_DOMAIN}}` | no | hostname |
| `ZITADEL_DATABASE_POSTGRES_USER_PASSWORD` | Password of the `zitadel` DB user (created by init) | Req | `${{secret(40)}}` | yes | string |
| `ZITADEL_DATABASE_POSTGRES_ADMIN_USERNAME` | Admin user for init | Req | `${{Postgres.PGUSER}}` | no | string |
| `ZITADEL_DATABASE_POSTGRES_ADMIN_PASSWORD` | Admin password for init | Req | `${{Postgres.PGPASSWORD}}` | yes | string |
| `ZITADEL_DATABASE_POSTGRES_ADMIN_EXISTINGDATABASE` | Database the admin connects to | Req | `${{Postgres.PGDATABASE}}` | no | string |
| `IDP_ADMIN_EMAIL` | First administrator email | Req | **template input** | no | email |
| `ZITADEL_FIRSTINSTANCE_ORG_HUMAN_USERNAME` | First admin login name | Req | `${{IDP_ADMIN_EMAIL}}` | no | email |
| `ZITADEL_FIRSTINSTANCE_ORG_HUMAN_EMAIL_ADDRESS` | First admin email | Req | `${{IDP_ADMIN_EMAIL}}` | no | email |
| `IDP_ADMIN_INITIAL_PASSWORD` | Initial admin password (change forced at first sign-in; read at first start only) | Req | `Idp-${{secret(24)}}-7!` | yes | string |
| `ZITADEL_FIRSTINSTANCE_ORG_HUMAN_PASSWORD` | Passes it to ZITADEL | Req | `${{IDP_ADMIN_INITIAL_PASSWORD}}` | yes | string |
| `LOGIN_CLIENT_PUBLIC_KEY` | Public key of the `login-client` system user | Req | **template input** (`generate-keys.sh`) | no | base64 PEM |
| `ZITADEL_SYSTEMAPIUSERS` | Trusts that key with role `IAM_LOGIN_CLIENT` | Req | `{"login-client":{"KeyData":"${{LOGIN_CLIENT_PUBLIC_KEY}}","Memberships":[{"MemberType":"System","Roles":["IAM_LOGIN_CLIENT"]}]}}` | no | JSON |
| `ZITADEL_CACHES_CONNECTORS_REDIS_URL` | Redis cache | Req with Redis | `${{Redis.REDIS_URL}}` | yes (contains password) | URL |

Image defaults (`services/zitadel/Dockerfile`), overridable:

| Variable | Default |
|---|---|
| `ZITADEL_PORT` / `ZITADEL_EXTERNALPORT` / `ZITADEL_EXTERNALSECURE` / `ZITADEL_TLS_ENABLED` | `8080` / `443` / `true` / `false` |
| `ZITADEL_DATABASE_POSTGRES_PORT` / `_DATABASE` / `_USER_USERNAME` | `5432` / `zitadel` / `zitadel` |
| `ZITADEL_DATABASE_POSTGRES_USER_SSL_MODE` / `_ADMIN_SSL_MODE` | `require` / `require` |
| `ZITADEL_DATABASE_POSTGRES_AWAITINITIALCONN` | `5m` |
| `ZITADEL_INSTRUMENTATION_LOG_FORMAT` / `ZITADEL_LOG_FORMATTER_FORMAT` | `json` |
| `ZITADEL_SERVICEPING_ENABLED` | `false` |
| `ZITADEL_FIRSTINSTANCE_INSTANCENAME` / `_ORG_NAME` | `IDP` / `Administration` |
| `ZITADEL_FIRSTINSTANCE_ORG_HUMAN_FIRSTNAME` / `_LASTNAME` / `_PASSWORDCHANGEREQUIRED` | `Instance` / `Administrator` / `true` |
| `ZITADEL_DEFAULTINSTANCE_LOGINPOLICY_ALLOWREGISTER` / `_FORCEMFA` / `_IGNOREUNKNOWNUSERNAMES` | `false` / `true` / `true` |
| `ZITADEL_DEFAULTINSTANCE_PASSWORDCOMPLEXITYPOLICY_MINLENGTH` | `12` |
| `ZITADEL_DEFAULTINSTANCE_LOCKOUTPOLICY_MAXPASSWORDATTEMPTS` / `_MAXOTPATTEMPTS` | `10` / `10` |
| `ZITADEL_DEFAULTINSTANCE_DOMAINPOLICY_VALIDATEORGDOMAINS` | `true` |
| `ZITADEL_DEFAULTINSTANCE_OIDCSETTINGS_ACCESSTOKENLIFETIME` / `_IDTOKENLIFETIME` | `1h` / `1h` |
| `ZITADEL_CACHES_CONNECTORS_REDIS_ENABLED` | `true` (set `false` without Redis) |
| `ZITADEL_CACHES_INSTANCE_CONNECTOR` / `_MILESTONES_CONNECTOR` / `_ORGANIZATION_CONNECTOR` | `redis` |
| `ZITADEL_CACHES_CONNECTORS_REDIS_CIRCUITBREAKER_MAXFAILURERATIO` / `_MAXRETRYREQUESTS` / `_TIMEOUT` | `0` / `5` / `15s` |

`DEFAULTINSTANCE_*` and `FIRSTINSTANCE_*` only apply when the instance is created.

## login

| Variable | Purpose | Req | Value / default | Secret | Format |
|---|---|---|---|---|---|
| `ZITADEL_API_URL` | Private API URL | Req | `http://${{zitadel.RAILWAY_PRIVATE_DOMAIN}}:8080` | no | URL |
| `CUSTOM_REQUEST_HEADERS` | Makes API calls resolve the public instance | Req | `Host:${{zitadel.ZITADEL_EXTERNALDOMAIN}},X-Forwarded-Proto:https` | no | `Name:value,...` |
| `AUDIENCE` | Audience of the system-user JWT; must equal the issuer | Req | `https://${{zitadel.ZITADEL_EXTERNALDOMAIN}}` | no | URL |
| `ZITADEL_SESSION_COOKIE_SECRET` | Session cookie encryption | Req | `${{secret(64)}}` | yes | comma-separated list (allows rotation) |
| `SYSTEM_USER_PRIVATE_KEY` | Signs the `login-client` JWT | Req | **template input** (`generate-keys.sh`) | yes, **seal** | base64 PEM |
| `SYSTEM_USER_ID` | System user name | image | `login-client` | no | string |
| `PORT` / `HOSTNAME` | Listen address | image | `8080` / `::` | no | |

## gateway

| Variable | Purpose | Req | Value / default | Secret |
|---|---|---|---|---|
| `ZITADEL_UPSTREAM` | zitadel host:port | Req | `${{zitadel.RAILWAY_PRIVATE_DOMAIN}}:8080` | no |
| `LOGIN_UPSTREAM` | login host:port | Req | `${{login.RAILWAY_PRIVATE_DOMAIN}}:8080` | no |
| `NOTIFY_UPSTREAM` | notify host:port | Opt | `notify.railway.internal:8080` | no |
| `TRUSTED_PROXIES` | CIDRs allowed to set `X-Forwarded-*` / `X-Real-IP` | Opt | `100.64.0.0/10` (Railway edge) | no |
| `PUBLIC_DOMAIN` | Instance domain; requests on any other host (Railway domain, extra custom domains) are redirected to it instead of failing with "Instance not found". `/healthz` and `/notify/*` are never redirected | Opt (recommended) | `${{zitadel.ZITADEL_EXTERNALDOMAIN}}` | no |
| `CONSOLE_DOMAIN` | Extra custom domain whose root opens the Console (`https://PUBLIC_DOMAIN/ui/console/`); needs `PUBLIC_DOMAIN` | Opt | e.g. `identity-console.example.com` | no |
| `XDG_DATA_HOME` / `XDG_CONFIG_HOME` | Caddy storage | image | `/tmp/caddy` | no |

## backup

| Variable | Purpose | Req | Value / default | Secret |
|---|---|---|---|---|
| `PGHOST` | Database host | Req | `${{Postgres.RAILWAY_PRIVATE_DOMAIN}}` | no |
| `PGPASSWORD` | Password of the `zitadel` DB user | Req | `${{zitadel.ZITADEL_DATABASE_POSTGRES_USER_PASSWORD}}` | yes |
| `PGUSER` / `PGDATABASE` / `PGSSLMODE` / `PGPORT` | Connection | image | `zitadel` / `zitadel` / `require` / `5432` | no |
| `BACKUP_S3_ENDPOINT` | S3 endpoint | Req | `${{backups.ENDPOINT}}` | no |
| `BACKUP_S3_BUCKET` | Bucket | Req | `${{backups.BUCKET}}` | no |
| `BACKUP_S3_REGION` | Region | Opt | `${{backups.REGION}}` (script default `auto`) | no |
| `BACKUP_S3_ACCESS_KEY_ID` | Access key | Req | `${{backups.ACCESS_KEY_ID}}` | yes |
| `BACKUP_S3_SECRET_ACCESS_KEY` | Secret key | Req | `${{backups.SECRET_ACCESS_KEY}}` | yes |
| `BACKUP_AGE_RECIPIENT` | age public key(s), comma-separated, `age1...` only | Req | **template input** (`generate-keys.sh`) | no |
| `BACKUP_S3_PROVIDER` | rclone S3 provider | Opt | `Other` | no |
| `BACKUP_S3_FORCE_PATH_STYLE` | Path-style URLs | Opt | `false` | no |
| `BACKUP_PREFIX` | Object prefix | Opt | `zitadel` | no |
| `BACKUP_RETENTION_DAYS` | Daily retention (≥ 1) | Opt | `30` | no |
| `BACKUP_MONTHLY_RETENTION_DAYS` | Monthly retention (`0` = no monthly copies) | Opt | `365` | no |
| `BACKUP_VERIFY_UPLOAD` | Read back and compare checksum | Opt | `true` | no |

Restore only (operator side, never in Railway): `BACKUP_AGE_IDENTITY_FILE`, `RESTORE_CONFIRM`.

## notify

From [`services/notify/main.go`](../services/notify/main.go). Set and seal after
`scripts/configure-email.sh http`; the worker stays idle (`emailConfigured:false`) until the three
required values are set.

| Variable | Purpose | Req | Default | Secret | Format |
|---|---|---|---|---|---|
| `ZITADEL_SIGNING_KEY` | Verifies `ZITADEL-Signature` of incoming calls | Req for email | none | yes, seal | string |
| `RESEND_API_KEY` | Resend API key (sending access only) | Req for email | none | yes, seal | string |
| `EMAIL_FROM` | Sender on a domain verified at Resend | Req for email | none | no | `Name <addr@domain>` |
| `EMAIL_REPLY_TO` | Reply-To | Opt | empty | no | email |
| `RESEND_API_URL` | Resend API base URL | Opt | `https://api.resend.com` | no | URL |
| `PORT` | Listen port | Opt | `8080` | no | |

## Postgres, Redis, bucket

Railway-managed. Template defaults: `PGDATA=/var/lib/postgresql/data/pgdata`, `PGPORT=5432`,
`POSTGRES_DB=railway`, `POSTGRES_USER=postgres`, `RAILWAY_DEPLOYMENT_DRAINING_SECONDS=60`,
`SSL_CERT_DAYS=820`; Redis `REDISPORT=6379`, `REDISUSER=default`. Passwords are generated by Railway.
