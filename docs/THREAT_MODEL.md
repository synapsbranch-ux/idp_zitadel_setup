# Threat model

Scope: this template on Railway (gateway, zitadel, login, notify, backup, Postgres, Redis, bucket).
ZITADEL's own code is trusted upstream. STRIDE: **S**poofing, **T**ampering, **R**epudiation,
**I**nformation disclosure, **D**enial of service, **E**levation of privilege.

Tests named below are in `tests/integration/` and pass against the local stack.

## Trust boundaries

```mermaid
flowchart LR
  client((Client)) -->|"TB1: internet"| edge[Railway edge] --> gw[gateway]
  gw -->|"TB2: private network"| zitadel & login & notify
  zitadel --> pg[(Postgres)] & redis[(Redis)]
  backup --> pg
  backup -->|"TB3: object storage"| bucket[(bucket)]
  operator((Operator)) -->|"TB4: Railway dashboard / CLI"| railway[Railway project]
```

## Threats

| # | Threat | STRIDE | Component | Scenario | Existing mitigation | Additional mitigation | Residual risk |
|---|---|---|---|---|---|---|---|
| 1 | Credential theft | S | login, users | Phishing or password reuse | MFA forced, 12+ char passwords, lockout after 10 attempts, passkeys supported | Passkeys only for admins; external IdP with phishing-resistant MFA | Low |
| 2 | Account takeover | S | zitadel | Brute force, enumeration, reset abuse | Unknown usernames not disclosed, lockout, MFA, no self-registration | Monitor failed-login events | Low |
| 3 | Token leakage | I | gateway, apps | Codes/tokens in logs or Referer | Log redaction of `code`, `token`, hints, `authRequest`...; `Referer` dropped; `Referrer-Policy`; 1 h token lifetime; PKCE | Short refresh-token lifetimes per app | Low; app-side leaks out of scope |
| 4 | Privilege escalation | E | zitadel | Org owner grants itself instance roles | ZITADEL RBAC; tests "organization owner cannot escalate to instance administrator" | Review instance members | Low |
| 5 | Login credential abuse | E | login | Holder of `SYSTEM_USER_PRIVATE_KEY` grants `IAM_OWNER` (see below) | Sealed variable; login reachable only via gateway paths | Patch login image promptly; rotate key; review instance members and audit events | **Medium, accepted (upstream design)** |
| 6 | Cross-tenant access | I/E | zitadel | Org A user reads org B | Org isolation; test "cross-organization access is denied" | One org per customer | Low |
| 7 | Malicious redirect URIs | S/I | zitadel | Code sent to attacker URI | Exact redirect URI match; test "unregistered redirect URI is refused and never redirected to" | Review apps' redirect URIs; no dev mode in production | Low |
| 8 | Session hijacking | S | login | Stolen session cookie | Secret-encrypted cookies (`ZITADEL_SESSION_COOKIE_SECRET`), HTTPS + HSTS | Rotate cookie secret after suspected leak | Low |
| 9 | Host-header manipulation | S/T | gateway | Spoofed `Forwarded` / `X-Zitadel-Instance-Host` changes issuer or reset links | Headers stripped at gateway; trusted proxies limited to `100.64.0.0/10`; test "client-supplied instance and forwarding headers cannot change the issuer" | None | Low |
| 10 | Wrong-audience tokens | S | zitadel, APIs | Token for another IdP/app accepted | Test "a token for another audience is rejected"; [INTEGRATION.md](INTEGRATION.md) requires `aud` checks | Validate `aud` in every API | Low; depends on relying parties |
| 11 | Database compromise | I/T | Postgres | Direct DB access | Private network only, no TCP proxy; secrets encrypted with master key; TLS | Temporary TCP proxy only, then rotate password | Medium if Railway account is compromised |
| 12 | Backup theft | I | bucket | Bucket credentials leak | age post-quantum encryption, identity offline | Second off-Railway copy with separate credentials | Low |
| 13 | Dependency compromise | T | images, CI | Malicious image or action | Digests and SHAs pinned; Trivy, gitleaks; Dependabot PRs reviewed | Review release notes before merging | Medium (upstream trust) |
| 14 | Admin account compromise | E | zitadel | Admin phished | MFA forced; break-glass account offline | Passkeys for admins; few admins | Low/Medium |
| 15 | Denial of service | D | gateway, zitadel | Request floods, large bodies | Railway edge; 10 MB body limit; header timeouts; lockout | Rate limiting / WAF in front (e.g. Cloudflare) | **Medium**: no rate limiting in the gateway |
| 16 | Misconfigured networking | I | Railway | Postgres/Redis/zitadel given a public domain or TCP proxy | Template creates none; private domains in references | Periodic review of Networking settings | Low/Medium (operator error) |
| 17 | Secret exposure through templates | I | template | Real values exported | Literals are dropped; secrets are generators/inputs; verified none exported | Check config before each regeneration | Low |
| 18 | Compromised notification credentials | S/I | notify | Leaked Resend key or signing key | Sealed; Resend key with sending access only; HMAC verification; no codes in logs | Rotate both; restrict Resend key to domain | Low/Medium (phishing mail from your domain) |
| 19 | Bootstrap credential exposure | I | zitadel | `IDP_ADMIN_INITIAL_PASSWORD` read from variables | Change forced at first sign-in; MFA required | Sign in right after deploy | Low |
| 20 | Master key loss | D | zitadel | Key lost, backups unusable | Generated once; copy to password manager is a documented step | Restore drill uses it regularly | Medium (operator process) |
| 21 | Unauthorized environment access | E/R | Railway | Workspace member or token misuse | Separate projects/environments per deployment; sealed variables | Least-privilege workspace roles, 2FA on Railway and GitHub | Medium (outside this repo) |

## Login client role (verified residual risk)

ZITADEL's built-in `IAM_LOGIN_CLIENT` role includes `iam.member.write` (also `org.member.write`,
`user.write`, `user.credential.write`). Whoever holds `SYSTEM_USER_PRIVATE_KEY` can therefore grant
instance roles, **including `IAM_OWNER`**. This is upstream design; the official PAT-based setup has
the same property. The test "documented: the login client role can manage instance members"
demonstrates it; "the login client credential cannot change settings, create orgs or use the System
API" shows what it cannot do.

Mitigations: seal the variable; the login is reachable only through the gateway's `/ui/v2/login`
paths; update the login image promptly; rotate the key pair ([SECURITY.md](../SECURITY.md)); review
instance members and audit events regularly.
