# Architecture

## Services

| Service | Responsibility | State |
|---|---|---|
| `gateway` | Caddy. The only public service: routes paths, strips spoofable headers, redacts logs | stateless |
| `zitadel` | ZITADEL API, OIDC/SAML, Management Console, runs init/setup at start | stateless |
| `login` | ZITADEL Login V2 (Next.js): sign-in, registration, MFA, password reset | stateless |
| `notify` | Go worker: verifies ZITADEL's signed HTTP email calls, sends through Resend's API | stateless |
| `backup` | Railway cron (`0 */6 * * *`): encrypted `pg_dump` to the bucket, then exits | stateless |
| `Postgres` | Railway PostgreSQL 18: all identity data, events, keys, branding | volume |
| `Redis` | Railway Redis: ZITADEL cache (instance, organization, milestones); disposable | memory |
| `backups` | Railway Storage Bucket: backup destination | object storage |

## Network topology

```mermaid
flowchart LR
  internet((Internet)) -- HTTPS --> edge[Railway edge<br/>TLS termination]
  edge -- "HTTP/1.1 from 100.64.0.0/10" --> gw[gateway :8080]
  subgraph private["*.railway.internal (WireGuard)"]
    gw --> login[login :8080]
    gw -- h2c --> zitadel[zitadel :8080]
    gw --> notify[notify :8080]
    login --> zitadel
    zitadel -- "TLS (sslmode=require)" --> pg[(Postgres :5432)]
    zitadel --> redis[(Redis :6379)]
    backup[backup cron] --> pg
  end
  backup --> bucket[(backups bucket)]
  zitadel -. "HTTPS POST /notify/email via public domain" .-> edge
```

- Only `gateway` has a public domain. Postgres, Redis, `zitadel`, `login`, `notify` have no public
  domain and no TCP proxy.
- Services reach each other over `*.railway.internal` (Railway's WireGuard private network).
- Railway's edge connects to the gateway from `100.64.0.0/10`; only that range may set
  `X-Forwarded-*` / `X-Real-IP` (`trusted_proxies` + `trusted_proxies_strict` in the Caddyfile).
- Postgres uses TLS with Railway's self-signed certificate (`sslmode=require`: encrypted, server
  identity not verified; the private network is relied upon for that).

## Request routing

From [`services/gateway/Caddyfile`](../services/gateway/Caddyfile). Routing never depends on the
`Host` header, so custom domains need no gateway change.

| Path | Target |
|---|---|
| `/healthz` | `login` `/ui/v2/login/ready` (200 only if login and the ZITADEL API are ready) |
| `/debug/*` | `404` |
| `POST /notify/email` | `notify` (signed HTTPS email) |
| other `/notify/*` | `404` |
| `/ui/v2/login`, `/ui/v2/login/*` | `login` (HTTP/1.1) |
| `/` | `302` to `/ui/v2/login` |
| everything else | `zitadel` over h2c: OIDC, SAML, REST, gRPC, gRPC-Web, Connect, Console |

Before routing, the gateway removes `Forwarded`, `X-Zitadel-Instance-Host`, `X-Zitadel-Public-Host`,
`X-Forwarded-Port`, `X-Forwarded-Prefix`, `X-Original-Url`, `X-Rewrite-Url`, limits bodies to 10 MB,
and adds HSTS, `nosniff` and `Referrer-Policy`.

## Authentication flow (authorization code + PKCE)

```mermaid
sequenceDiagram
  participant App
  participant GW as gateway
  participant Login as login (V2)
  participant API as zitadel
  App->>GW: GET /oauth/v2/authorize (client_id, redirect_uri, code_challenge)
  GW->>API: forward (h2c)
  API-->>App: 302 /ui/v2/login/login?authRequest=...
  App->>GW: GET /ui/v2/login/...
  GW->>Login: forward
  Login->>API: sessions, checks, MFA (system-user JWT)
  Login->>API: finalize auth request
  API-->>App: 302 redirect_uri?code=...
  App->>GW: POST /oauth/v2/token (code, code_verifier)
  GW->>API: forward
  API-->>App: access token, ID token (refresh token if requested)
```

Unregistered redirect URIs are refused (integration test "unregistered redirect URI is refused and
never redirected to").

## Initialization lifecycle

`zitadel` runs `start-from-init --masterkeyFromEnv --tlsMode external`: at **every** start it runs
`init` (database, user, grants) and `setup` (migrations, first instance, config changes) and only
applies what is missing, then serves. The first start creates the instance, the administrator and
the signing keys (2 to 4 minutes on Railway).

Railway allows only **one pre-deploy command** per service, so `init` and `setup` cannot be split
there; running both at start keeps them idempotent and ordered. For horizontal scaling (several
`zitadel` replicas), ZITADEL's official split is `init` / `setup` as one-off jobs and `start` in
the replicas; this template does not do that.

## Credential provisioning (Login V2 to API)

```mermaid
flowchart LR
  keys["scripts/generate-keys.sh<br/>(operator machine)"] -- "LOGIN_CLIENT_PUBLIC_KEY" --> z[zitadel<br/>ZITADEL_SYSTEMAPIUSERS]
  keys -- "SYSTEM_USER_PRIVATE_KEY (sealed)" --> l[login]
  l -- "JWT signed with private key<br/>iss/sub = login-client" --> z
```

- Login V2 authenticates as the ZITADEL **system user** `login-client` with a short-lived JWT
  signed by `SYSTEM_USER_PRIVATE_KEY`.
- ZITADEL trusts the matching public key through `ZITADEL_SYSTEMAPIUSERS`
  (`MemberType: System`, role `IAM_LOGIN_CLIENT`).
- No PAT is created or stored, and no volume is shared (Railway volumes cannot be shared between
  services).
- Railway templates can only generate random strings, not key pairs, so the operator runs
  `scripts/generate-keys.sh` once per deployment and pastes the values as template inputs.

## Architectural decisions

| Decision | Chosen | Rejected alternatives and why |
|---|---|---|
| Login V2 credential | System user with a per-deployment key pair | PAT written by `zitadel` at first start and handed to `login` via a shared volume (Railway volumes cannot be shared), Redis or a sidecar (extra moving parts, a long-lived bearer token at rest) |
| Email on plans without SMTP | ZITADEL HTTP provider calls the **public** `/notify/email` route; `notify` verifies the HMAC signature | HTTP worker on the private network: requires removing private ranges from ZITADEL's SSRF deny-list |
| Images | Thin Dockerfiles over the official images, pinned by digest | Plain official images with variables: Railway template generation drops all literal variable values, so static settings must live in the images |
| Cache | Railway Redis, circuit breaker tuned (5 consecutive failures) | No cache: works (Postgres is the source of truth), Redis is included because it is Railway-native and cheap; it can be removed (see [TEMPLATE.md](TEMPLATE.md#profiles)) |
| Init/setup | `start-from-init` at every start | Pre-deploy `init` + `setup`: only one pre-deploy command allowed |
| Public surface | One gateway on one domain | Public `zitadel` and `login` domains: more surface, client headers reach ZITADEL unfiltered |
