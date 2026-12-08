# Troubleshooting

Start with the service logs (Railway → service → *Deployments* → *View logs*) and
`scripts/healthcheck.sh https://<domain>`.

| Symptom | Likely cause | Fix |
|---|---|---|
| **DB connection fails** (`zitadel` logs connection errors, `AWAITINITIALCONN` waits up to 5 min) | Postgres not ready, wrong reference, TLS mode | Check `ZITADEL_DATABASE_POSTGRES_HOST=${{Postgres.RAILWAY_PRIVATE_DOMAIN}}`, admin variables reference `Postgres.PG*`, Postgres is healthy. `sslmode=require` needs Railway's SSL image |
| **Initialization fails** | Wrong admin credentials, partial first start, invalid first-instance values | Read the first error in `zitadel` logs. init/setup are idempotent: fix the variable and redeploy. `ZITADEL_MASTERKEY` must be exactly 32 characters and unchanged |
| **"Instance not found"** | Request host differs from `ZITADEL_EXTERNALDOMAIN` | Set `ZITADEL_EXTERNALDOMAIN` to the domain you open (custom domain or `${{gateway.RAILWAY_PUBLIC_DOMAIN}}`), redeploy `zitadel`; see [DEPLOYMENT.md](DEPLOYMENT.md#custom-domain) |
| **Login V2 credential failure**: `login` logs `Could not verify API credentials` | `AUDIENCE` ≠ `https://<ZITADEL_EXTERNALDOMAIN>`, or key pair mismatch | Check `AUDIENCE`; check that `SYSTEM_USER_PRIVATE_KEY` (login) and `LOGIN_CLIENT_PUBLIC_KEY` (zitadel) come from the same `generate-keys.sh` run; check `CUSTOM_REQUEST_HEADERS` |
| **Redirect loop** | Issuer/host mismatch, wrong `X-Forwarded-Proto`, stale cookies | Check `ZITADEL_EXTERNALSECURE=true`, `ZITADEL_EXTERNALPORT=443`, `CUSTOM_REQUEST_HEADERS` contains `X-Forwarded-Proto:https`; clear cookies |
| **gRPC calls fail from outside** | Railway edge to service is HTTP/1.1 | Use Connect, gRPC-Web or REST from outside. Native gRPC over the public domain is not verified |
| **Email not delivered** | SMTP ports blocked on Hobby (25/465/587/2525; 2465/2587 were open as of 2026-12-08), or `notify` not configured | Use HTTPS mode ([DEPLOYMENT.md](DEPLOYMENT.md#email)); `notify` `/healthz` must report `"emailConfigured":true`; read `notify` logs (event type and recipient domain); check the domain is verified at Resend |
| **Backup fails** | Missing `BACKUP_*` variables, bucket credentials, DB password | Read `backup` logs (JSON, the `die` message names the problem); `BACKUP_AGE_RECIPIENT` must be `age1...`; run again with *Run now* |
| **Deployment (build) fails** | Docker build error, digest no longer available | Read build logs; the gateway build runs `caddy fmt --diff` and `caddy validate`, notify build runs `go vet` and `go test` |
| **Healthcheck fails** | Service not listening on 8080; first init too slow | Railway injects `PORT=8080`: login must listen on 8080 (set in its image). Healthcheck requests come from host `healthcheck.railway.app`. First start takes 2-4 min; template default timeout is 300 s ([TEMPLATE.md](TEMPLATE.md)) |
| **Private DNS errors right after start**: `login` logs `ENOTFOUND` | Private DNS can be unavailable for the first seconds after a container starts | Usually recovers by itself; if it persists, check the referenced service name and that it is deployed |
| **`circuit breaker is open`** in `zitadel` logs | Redis unreachable or rejected handshakes; the breaker stops using the cache | ZITADEL falls back to Postgres. The image trips only after 5 consecutive failures (`MAXFAILURERATIO=0`, `MAXRETRYREQUESTS=5`, `TIMEOUT=15s`), because the default 10 % ratio opened it on a single startup failure. Check `ZITADEL_CACHES_CONNECTORS_REDIS_URL` and Redis health, or set `ZITADEL_CACHES_CONNECTORS_REDIS_ENABLED=false` |
