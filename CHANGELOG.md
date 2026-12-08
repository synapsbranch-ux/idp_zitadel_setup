# Changelog

All notable changes to this template. Versions follow [Semantic Versioning](https://semver.org).

## [1.0.0] - Unreleased

### Added

- Railway template: `gateway` (Caddy 2.11.9), `zitadel` and `login` (official ZITADEL v4.21.0
  images, pinned by digest), `notify` (Go HTTPS email worker), `backup` (cron every 6 h),
  Railway Postgres 18, Redis and Storage Bucket.
- Single public gateway: path routing, removal of spoofable forwarding and instance headers,
  hidden `/debug`, log redaction of codes and tokens, security headers.
- Login V2 authenticates as a system user with a per-deployment key pair
  (`scripts/generate-keys.sh`); no PAT, no shared volume.
- Hardened instance defaults: no self-registration, MFA required, 12+ character passwords,
  lockout, 1 h tokens, no username enumeration, DNS-verified org domains, telemetry off.
- Email through SMTP (Pro) or ZITADEL's signed HTTP provider and the `notify` worker (Resend API).
- Encrypted backups: `pg_dump` with post-quantum age keys, SHA-256 sidecar, read-back check,
  30 daily + monthly retention; `restore.sh` and restore drill.
- Local stack (`docker compose`, Mailpit), `make` targets, integration, browser and recovery tests.
- CI: compose/Caddyfile validation, hadolint, ShellCheck, Go tests, gitleaks, Trivy, SBOM,
  integration tests; Dependabot.
- Documentation: architecture, deployment, template, variables, backup and restore, security,
  threat model, upgrading, troubleshooting, integration, cost.
