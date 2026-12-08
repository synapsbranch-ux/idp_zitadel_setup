# Cost analysis

## Railway prices used

| Item | Price |
|---|---|
| Hobby plan | $5 / month, includes $5 of usage |
| Pro plan | $20 / month, includes $20 of usage |
| Memory | $10 / GB-month |
| CPU | $20 / vCPU-month |
| Volume | $0.15 / GB-month |
| Egress | $0.05 / GB |
| Storage Buckets | $0.015 / GB-month, API operations free |

Check [railway.com/pricing](https://railway.com/pricing) for current prices. Email:
see [resend.com/pricing](https://resend.com/pricing).

## Estimate

> [!IMPORTANT]
> **ESTIMATE**, not a measurement. Railway bills actual usage per minute.

Assumptions (to be replaced by measured values):

- idle memory: zitadel 200-400 MB, login 150-250 MB, gateway ~30 MB, Postgres 100-200 MB,
  Redis ~10 MB, notify ~10 MB; backup runs a few seconds every 6 h (negligible);
- average CPU 0.05 vCPU (Essential, small) to 0.5 vCPU (large) in total;
- volume 1 GB (small) to 10 GB (large); bucket = 30 daily + 12 monthly dumps;
- egress 1 GB (small) to 50 GB (large) per month.

| Profile | Memory | CPU | Volume + bucket | Egress | **Usage / month** |
|---|---|---|---|---|---|
| Essential (gateway, zitadel, login, Postgres; idle) | 0.5-0.9 GB → $5-9 | 0.05 → $1 | 1 GB → $0.15 | 1 GB → $0.05 | **≈ $6-10** |
| Production small (all services; idle to light) | 0.5-0.9 GB → $5-9 | 0.1 → $2 | 1 GB + <1 GB → $0.17 | 1 GB → $0.05 | **≈ $7-11** |
| Production medium (steady logins) | 1-1.5 GB → $10-15 | 0.25 → $5 | 5 GB + 2 GB → $0.78 | 10 GB → $0.50 | **≈ $16-21** |
| Production large (heavy auth traffic) | 2-3 GB → $20-30 | 0.5-1 → $10-20 | 10 GB + 10 GB → $1.65 | 50 GB → $2.50 | **≈ $34-54** |

Plan fee: Hobby $5 includes $5 of usage, Pro $20 includes $20; you pay the larger of the fee and
your usage. Pro features recommended for production (volume backups, PITR, SMTP) are not priced here.

## Measured on staging

Railway metrics of the template's source project, 2026-12-08, 30-minute window with light test traffic
(integration tests, a backup run). Hobby plan, us-west2.

| Service | Avg RAM | Peak RAM | Avg vCPU | Volume used |
|---|---|---|---|---|
| zitadel | 139 MB | 319 MB | 0.030 | — |
| login | 114 MB | 219 MB | 0.020 | — |
| Postgres | 163 MB | 193 MB | 0.005 | 176 MB |
| Redis | 41 MB | 50 MB | 0.002 | 82 MB |
| gateway | 28 MB | 56 MB | 0.002 | — |
| notify (idle) | 2 MB | 7 MB | ~0 | — |
| **Total** | **~490 MB** | | **~0.06** | **~0.26 GB** |

At Railway's usage prices this is about **$4.90 RAM + $1.20 CPU + $0.04 volume ≈ $6.1 per month**, plus the
backup job (a few seconds every 6 h) and egress. On Hobby the $5 included usage covers most of it.
Measured idle usage, not a load test: busy deployments use more CPU and memory.
