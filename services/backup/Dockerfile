# Scheduled backup job (Railway cron): PostgreSQL 18 client tools + age + rclone on Alpine.
# Runs backup.sh once and exits; restore.sh is shipped in the same image for operators.
FROM alpine:3.25@sha256:69447917796609cfd4bc55d0e4989e311549510ca3c5ee4eb768e25dce5f78bc

RUN apk add --no-cache postgresql18-client=18.7-r1 age=1.4.0-r0 rclone=1.76.0-r0 ca-certificates tzdata

COPY --chmod=0644 backup-common.sh /usr/local/lib/backup-common.sh
COPY --chmod=0755 backup.sh restore.sh /usr/local/bin/

ENV PGUSER=zitadel PGDATABASE=zitadel PGSSLMODE=require PGPORT=5432

USER 65534:65534
WORKDIR /tmp
CMD ["backup.sh"]
