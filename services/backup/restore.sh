#!/bin/sh
# Restore an encrypted backup made by backup.sh. Run it from an operator machine or a one-off
# container; the age identity (private key) must never be stored in Railway.
#
#   restore.sh list                     list available backups (daily/ and monthly/)
#   restore.sh latest                   restore the newest daily backup
#   restore.sh daily/<name>.dump.age    restore a specific object
#
# Steps: download, verify the sha256 sidecar, decrypt with BACKUP_AGE_IDENTITY_FILE, check the
# archive, then pg_restore --clean in a single transaction (all or nothing) into PGDATABASE.
#
# Required for a restore: the BACKUP_S3_* variables of backup.sh, BACKUP_AGE_IDENTITY_FILE,
# PGHOST PGUSER PGPASSWORD (the owner of the target database), and RESTORE_CONFIRM set to the
# target database name: the restore replaces every ZITADEL table in that database.
# The target database and its owner must exist (see docs/BACKUP_RESTORE.md).
set -eu
set -o pipefail

. /usr/local/lib/backup-common.sh

configure_remote
cmd="${1:-}"

if [ "$cmd" = "list" ]; then
	rclone_cmd lsf -R --files-only --include '*.dump.age' "$DEST/" | sort
	exit 0
fi
[ -n "$cmd" ] || die "usage: restore.sh list | latest | <daily|monthly>/<name>.dump.age"

require PGHOST PGUSER PGPASSWORD BACKUP_AGE_IDENTITY_FILE
[ -r "$BACKUP_AGE_IDENTITY_FILE" ] || die "BACKUP_AGE_IDENTITY_FILE is not readable"
[ "${RESTORE_CONFIRM:-}" = "$PGDATABASE" ] ||
	die "refusing to overwrite database '$PGDATABASE' on $PGHOST: set RESTORE_CONFIRM=$PGDATABASE to confirm"

object="$cmd"
if [ "$cmd" = "latest" ]; then
	object="daily/$(rclone_cmd lsf --files-only --include '*.dump.age' "$DEST/daily/" | sort | tail -n 1)"
	[ "$object" != "daily/" ] || die "no backup found in $DEST/daily/"
fi
case "$object" in daily/*.dump.age | monthly/*.dump.age) ;; *) die "unexpected object name: $object" ;; esac

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT INT TERM
umask 077

log info "downloading" "\"object\":\"$object\""
rclone_cmd copyto "$DEST/$object" "$work/backup.age"
rclone_cmd copyto "$DEST/$object.sha256" "$work/backup.sha256"
expected=$(cut -d' ' -f1 "$work/backup.sha256")
actual=$(sha256sum "$work/backup.age" | cut -d' ' -f1)
if [ -z "$expected" ] || [ "$expected" != "$actual" ]; then
	die "checksum mismatch for $object: the file is corrupted or was modified"
fi
log info "checksum verified" "\"sha256\":\"$actual\""

age -d -i "$BACKUP_AGE_IDENTITY_FILE" -o "$work/db.dump" "$work/backup.age" || die "decryption failed (wrong identity?)"
pg_restore --list "$work/db.dump" >/dev/null || die "decrypted archive is not readable"

wait_for_db
log warn "restoring" "\"object\":\"$object\",\"database\":\"$PGDATABASE\",\"host\":\"$PGHOST\""
pg_restore --clean --if-exists --no-owner --no-privileges --single-transaction --exit-on-error \
	--dbname="$PGDATABASE" "$work/db.dump"
log info "restore finished" "\"object\":\"$object\",\"database\":\"$PGDATABASE\""
