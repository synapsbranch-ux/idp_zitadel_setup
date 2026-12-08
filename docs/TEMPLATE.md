# Railway template

Template URL: `https://railway.com/deploy/zitadel-identity-provider`

## How it was made

1. The source project `zitadel-identity-provider` was built from this repository (services, Postgres,
   Redis, bucket and canvas group as described in [`.railway/railway.ts`](../.railway/railway.ts);
   variables are set separately, see [ENVIRONMENT_VARIABLES.md](ENVIRONMENT_VARIABLES.md)).
2. `railway templates create` generated the template from that project.
3. What Railway keeps and drops (observed):
   - **kept**: `${{secret()}}` generators and `${{service.VAR}}` references;
   - **dropped**: every literal value. Each becomes an empty, required template input.
4. Fixed by hand in the dashboard template editor:
   - Postgres defaults restored: `PGDATA=/var/lib/postgresql/data/pgdata`, `PGPORT=5432`,
     `POSTGRES_DB=railway`, `POSTGRES_USER=postgres`, `RAILWAY_DEPLOYMENT_DRAINING_SECONDS=60`,
     `SSL_CERT_DAYS=820`;
   - Redis defaults restored: `REDISPORT=6379`, `REDISUSER=default`;
   - backup cron schedule restored: `0 */6 * * *`;
   - descriptions added to the four inputs: `IDP_ADMIN_EMAIL`, `LOGIN_CLIENT_PUBLIC_KEY` (zitadel),
     `SYSTEM_USER_PRIVATE_KEY` (login), `BACKUP_AGE_RECIPIENT` (backup).
5. Healthcheck timeouts (900 s in the source project) are **not exported**; Railway's default
   300 s applies. The measured first start was well under that.
6. The canvas group "ZITADEL Identity Provider" with the ZITADEL logo is kept.
7. Services build from the repository's default branch `main`.
8. Verified: no secret value of the source project appears in the template configuration.

Because literal values are dropped, every static setting lives in the service images
(`ENV` in `services/*/Dockerfile`), not in Railway variables.

## Private repository

The repository `synapsbranch-ux/idp_zitadel_setup` is private. Deployers need GitHub access to it
and must grant Railway access to it (Railway docs: "To deploy a template that includes a private
repo ... grant Railway access"). An unpublished template is shared by its URL.

## Profiles

| Profile | Services | How |
|---|---|---|
| **Production** | gateway, zitadel, login, notify, backup, Postgres, Redis, backups bucket | deploy the template as is |
| **Essential** | gateway, zitadel, login, Postgres | deploy the template, then delete `backup`, `notify`, `Redis` and the bucket, and set `ZITADEL_CACHES_CONNECTORS_REDIS_ENABLED=false` on `zitadel` |

> [!WARNING]
> On the Hobby plan Railway has **no native volume backups**. Without the `backup` job an Essential
> deployment has no backup at all: keep `backup` (and a bucket or external S3) unless you are on Pro
> with volume backups enabled.

Without `notify`, configure SMTP (Pro) for email; see [DEPLOYMENT.md](DEPLOYMENT.md#email).

## Updating the template

```mermaid
flowchart LR
  edit[Edit repo] --> push[Push to main]
  push --> redeploy[Services redeploy<br/>via watch paths]
  push --> structural{Structural change?}
  structural -- yes --> plan["railway config plan<br/>(.railway/railway.ts)"]
  plan --> regen[Regenerate template]
  regen --> fixes[Redo editor fixes]
```

1. **Code or image change** (Dockerfile, Caddyfile, worker): push to `main`. Each service redeploys
   only when its watch path `/services/<name>/**` changes. Existing deployments built from the
   template follow `main` the same way.
2. **Structural change** (new service, settings, cron, volumes): update `.railway/railway.ts`,
   review with `railway config plan`, apply to the source project. Variables are not managed by
   `railway.ts`; set them in the project.
3. **Regenerate the template** with `railway templates create` and repeat the editor fixes listed
   above (defaults, cron, input descriptions).

Secrets in the source project are generators (`${{secret()}}`) or inputs, so a regenerated template
never carries real values. Check the generated configuration anyway before publishing.
