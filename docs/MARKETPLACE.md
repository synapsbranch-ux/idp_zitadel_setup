# Deploy and Host ZITADEL Identity Provider on Railway

ZITADEL is an open-source identity and access management platform: OAuth 2.0, OpenID Connect and SAML,
single sign-on, MFA and passkeys, multi-tenant organizations, roles and service accounts. This template
runs the official, unmodified ZITADEL v4 images behind a hardened gateway, with Railway Postgres, Redis
and a Storage Bucket for encrypted backups.

## About Hosting ZITADEL Identity Provider

The template deploys ZITADEL's API and Management Console, the Login V2 UI, a Caddy gateway (the only
public service), Railway PostgreSQL 18, Railway Redis as cache, a scheduled backup job and an optional
HTTPS email worker for plans without outbound SMTP. Secrets (master key, database and admin passwords,
session secret) are generated per deployment. You only provide your admin email and three keys created
with `scripts/generate-keys.sh`: a key pair for the login and a backup encryption public key, so the
backup decryption key never lives on Railway. Secure defaults: no self-registration, MFA required,
lockout, 12+ character passwords, 1-hour tokens, org domains verified by DNS.

## Common Use Cases

- Single sign-on and user management for SaaS, ERP, e-commerce and internal tools
- OIDC/OAuth 2.0 login for web and mobile apps, with PKCE and passkeys
- Machine-to-machine authentication for backend APIs (service accounts, client credentials)
- Multi-tenant B2B identity: one organization per customer, with its own policies and branding

## Dependencies for ZITADEL Identity Provider Hosting

- PostgreSQL (Railway database, included)
- Redis (Railway database, included; cache only)
- An email provider for verification and password reset emails (e.g. Resend; SMTP on Pro, HTTPS on Hobby)

### Deployment Dependencies

- Source, guides and scripts: https://github.com/synapsbranch-ux/idp_zitadel_setup
- ZITADEL: https://zitadel.com/docs and https://github.com/zitadel/zitadel
- Before deploying, run `scripts/generate-keys.sh` from the repository (needs openssl and age or Docker)

### Implementation Details

After the first deploy: sign in at `https://<gateway domain>/ui/console` with your admin email and the
`IDP_ADMIN_INITIAL_PASSWORD` variable of the `zitadel` service (password change and MFA enrolment are
required), copy `ZITADEL_MASTERKEY` to your password manager, seal `SYSTEM_USER_PRIVATE_KEY`, and configure
email (`scripts/configure-email.sh smtp|http`). Use your final custom domain early: it becomes the OIDC issuer.

## Why Deploy ZITADEL Identity Provider on Railway?

Railway is a singular platform to deploy your infrastructure stack. Railway will host your infrastructure
so you don't have to deal with configuration, while allowing you to vertically and horizontally scale it.

By deploying ZITADEL Identity Provider on Railway, you are one step closer to supporting a complete
full-stack application with minimal burden. Host your servers, databases, AI agents, and more on Railway.
