# Test report

Date: 2026-12-08 · ZITADEL v4.21.0 · Railway workspace on the **Hobby** plan · region us-west2.

Environments:

- **Local**: `docker compose` on Fedora (Docker 29.9), same images as Railway.
- **Staging**: Railway project `idp-zitadel-staging` (template source), domain `gateway-production-88c423bb.up.railway.app`.
- **Deployment #2**: a fresh project created *from the Railway template* (`templateDeployV2`), domain `gateway-production-02653212.up.railway.app`.

## Results

| Area | Test | Local | Railway |
|---|---|---|---|
| Deployment | All services healthy from a cold start | ✅ 88 s (incl. builds) | ✅ staging; ✅ template deploy healthy in **48 s** |
| Deployment | Redeploy with existing data (master key stable, no re-init) | ✅ | ✅ (zitadel redeployed 6×) |
| Deployment | Public checks (`scripts/healthcheck.sh`): /healthz, issuer, JWKS, Console, Login, `/debug` hidden, notify GET hidden | ✅ | ✅ both deployments |
| OIDC | Discovery (issuer, PKCE S256, no password grant) | ✅ | ✅ |
| OIDC | JWKS public RSA keys only | ✅ | ✅ |
| OIDC | Client credentials → signed JWT, issuer, audience, ≤ 1 h, role claim | ✅ | ✅ |
| OIDC | Introspection active; tampered token inactive | ✅ | ✅ |
| OIDC | Wrong client secret gets no token | ✅ | ✅ |
| OIDC | Secret rotation: old secret refused, new works, issued tokens live until expiry | ✅ | ✅ |
| OIDC | Deactivating a service account invalidates its tokens | ✅ | ✅ |
| OIDC | Authorization request (code + PKCE) routed to Login V2 | ✅ | ✅ |
| OIDC | Unregistered redirect URI refused, never redirected to | ✅ | ✅ |
| Security | APIs require authentication | ✅ | ✅ |
| Security | Cross-organization access denied (list/read/create users, grant roles) | ✅ | ✅ |
| Security | Org owner cannot become instance admin, change instance policy or use System API | ✅ | ✅ |
| Security | Login credential cannot change settings, create orgs, use System API | ✅ | ✅ |
| Security | **Documented risk**: login credential *can* manage instance members (upstream `IAM_LOGIN_CLIENT`) | ✅ asserted | ✅ asserted |
| Security | Token for another audience rejected | ✅ | ✅ |
| Security | Secure defaults applied (no registration, forced MFA, no enumeration, min 12, lockout 10, org domain validation, 1 h tokens) | ✅ | ✅ |
| Security | Spoofed `X-Zitadel-*`, `Forwarded`, `X-Forwarded-Host` do not change the issuer | ✅ | ✅ |
| Security | Railway edge behaviour (which client headers pass through) | — | ✅ verified with a probe service |
| Security | Security headers, backend not disclosed | ✅ | ✅ |
| Isolation | Two template deployments: distinct master key, DB/admin/Redis/Postgres passwords, cookie secret; no shared signing key; credentials of one rejected by the other (401) | — | ✅ |
| Template | Exported template contains no secret value of the source project | — | ✅ (4 secrets checked) |
| Email | HTTPS mode: real ZITADEL webhook → gateway → notify (signature verified) → Resend-format API → inbox | ✅ (mock Resend → Mailpit) | ⚠️ not tested end-to-end (no Resend API key) |
| Email | SMTP mode: verification email delivered | ✅ (Mailpit) | ⚠️ not tested end-to-end (no Resend API key) |
| Email | Outbound SMTP reachability from Hobby | — | ✅ 25/465/587/2525 blocked; 2465/2587 open |
| Backup | Scheduled job: dump, encrypt (post-quantum age), upload, read-back checksum, monthly copy, retention | ✅ | ✅ 6 s, 389 KB |
| Recovery | Railway backup restored **off Railway** into a fresh Postgres; ZITADEL starts with the master key; 6 orgs present; new token signed | — | ✅ 21 s download→working |
| Cache | Railway Redis cache used without breaker opening (after tuning) | — | ✅ no breaker warnings |
| Unit | notify worker (signature vector from openssl, replay, retries, idempotency key, sanitizing, no secrets in logs) | ✅ 80 % coverage, `-race` | — |

Integration suites: `tests/integration/oidc.test.mjs` (9 tests) and `security.test.mjs` (10 tests): **19/19 pass locally and on Railway staging**.

## Found and fixed during testing

- Railway injects `PORT=8080` into every service; Login V2 then left port 3000 → gateway 502. Login now listens on 8080 everywhere.
- `zitadel ready` dials HTTPS unless `ZITADEL_TLS_ENABLED=false`.
- ZITADEL's Redis circuit breaker opened at once with default settings (cache unused); tuned.
- Railway's edge forwards client `Forwarded` and `X-Zitadel-Instance-Host` headers: removed at the gateway.
- Access logs could contain codes through the `Referer` header: removed.
- Railway template generation drops literal values and the cron schedule: restored in the template editor; static settings moved into images.
- A first assumption (rotation revokes issued tokens) was wrong; the test now asserts the real behaviour.

## Not executed (and why)

| Item | Status |
|---|---|
| Browser end-to-end (Login V2 UI: password change, TOTP/passkey enrolment, password reset, logout) | Not executed: Playwright harness started, not finished. Login UI reachability and the API flows behind it are covered. |
| Real email through Resend (SMTP and HTTPS) | Needs a Resend API key and a verified sender domain. |
| SAML login with a test SP | Not executed. |
| Native gRPC through Railway's public domain | Not verified (Connect/REST/gRPC-Web paths are the documented choice). |
| Load tests (k6) and Redis on/off comparison | Not executed; no performance claims are made. |
| Next.js / FastAPI example applications | Not built; [INTEGRATION.md](INTEGRATION.md) has minimal snippets. |
| Custom domain on Railway | Procedure documented, not executed (no domain available). |
| Restore *into* Railway (TCP proxy path) | Not executed; off-Railway restore was. |

## Static checks

`gitleaks` found no secrets in the committed tree (and a value-by-value check of the local secrets against
staged files before the first push). Trivy / hadolint / ShellCheck run in CI (`.github/workflows/ci.yml`);
results of the first CI run are on GitHub.
