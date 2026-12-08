#!/bin/sh
# Encrypted PostgreSQL backup to S3-compatible storage (Railway Bucket, AWS S3, Cloudflare R2...).
# Runs once and exits: Railway starts it on its cron schedule and skips a run while one is active.
#
#   1. pg_dump (custom format, compressed) and check the archive with pg_restore --list
#   2. encrypt it with age to BACKUP_AGE_RECIPIENT (public key only: this job cannot decrypt)
#   3. upload <name>.dump.age and <name>.dump.age.sha256 to daily/, read it back and compare
#   4. keep the first backup of each month in monthly/
#   5. delete daily/ and monthly/ objects older than the retention periods
#
# Required: PGHOST PGUSER PGPASSWORD BACKUP_AGE_RECIPIENT BACKUP_S3_BUCKET
#           and, for S3, BACKUP_S3_ENDPOINT BACKUP_S3_ACCESS_KEY_ID BACKUP_S3_SECRET_ACCESS_KEY
# Optional: PGPORT (5432) PGDATABASE (zitadel) PGSSLMODE (require) BACKUP_S3_REGION (auto)
#           BACKUP_S3_PROVIDER (Other) BACKUP_S3_FORCE_PATH_STYLE (false) BACKUP_PREFIX (zitadel)
#           BACKUP_RETENTION_DAYS (30)
#           BACKUP_MONTHLY_RETENTION_DAYS (365, 0 = no monthly copies) BACKUP_VERIFY_UPLOAD (true)
set -eu
set -o pipefail

. /usr/local/lib/backup-common.sh

require PGHOST PGUSER PGPASSWORD BACKUP_AGE_RECIPIENT
configure_remote

daily_days="${BACKUP_RETENTION_DAYS:-30}"
monthly_days="${BACKUP_MONTHLY_RETENTION_DAYS:-365}"
case "$daily_days$monthly_days" in *[!0-9]*) die "retention values must be whole numbers of days" ;; esac
[ "$daily_days" -ge 1 ] || die "BACKUP_RETENTION_DAYS must be at least 1"

recipients=""
for r in $(printf '%s' "$BACKUP_AGE_RECIPIENT" | tr ',' ' '); do
	case "$r" in age1*) recipients="$recipients -r $r" ;; *) die "BACKUP_AGE_RECIPIENT must hold age public keys (age1...), never a private key" ;; esac
done

started=$(date +%s)
stamp=$(date -u +%Y%m%dT%H%M%SZ)
name="${PGDATABASE}-${stamp}.dump.age"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT INT TERM

wait_for_db

log info "dump started" "\"database\":\"$PGDATABASE\",\"host\":\"$PGHOST\""
pg_dump --format=custom --compress=6 --no-password --file="$work/db.dump"
pg_restore --list "$work/db.dump" >/dev/null || die "dump archive is not readable"
# shellcheck disable=SC2086 # one -r flag per recipient
age $recipients -o "$work/$name" "$work/db.dump"
rm -f "$work/db.dump"
(cd "$work" && sha256sum "$name" >"$name.sha256")
size=$(wc -c <"$work/$name" | tr -d ' ')
sum=$(cut -d' ' -f1 "$work/$name.sha256")

rclone_cmd copyto "$work/$name" "$DEST/daily/$name"
rclone_cmd copyto "$work/$name.sha256" "$DEST/daily/$name.sha256"
if [ "${BACKUP_VERIFY_UPLOAD:-true}" = "true" ]; then
	remote_sum=$(rclone_cmd cat "$DEST/daily/$name" | sha256sum | cut -d' ' -f1)
	[ "$remote_sum" = "$sum" ] || die "uploaded object does not match the local checksum"
fi
log info "backup uploaded" "\"object\":\"daily/$name\",\"bytes\":$size,\"sha256\":\"$sum\""

if [ "$monthly_days" -gt 0 ]; then
	month="${PGDATABASE}-$(date -u +%Y-%m).dump.age"
	if [ -z "$(rclone_cmd lsf "$DEST/monthly/" --include "$month")" ]; then
		rclone_cmd copyto "$DEST/daily/$name" "$DEST/monthly/$month"
		rclone_cmd copyto "$DEST/daily/$name.sha256" "$DEST/monthly/$month.sha256"
		log info "monthly copy kept" "\"object\":\"monthly/$month\""
	fi
	rclone_cmd delete "$DEST/monthly/" --min-age "${monthly_days}d"
fi
rclone_cmd delete "$DEST/daily/" --min-age "${daily_days}d"

log info "backup finished" "\"object\":\"daily/$name\",\"seconds\":$(($(date +%s) - started))"
