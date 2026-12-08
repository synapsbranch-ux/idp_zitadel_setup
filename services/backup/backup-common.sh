# Shared by backup.sh and restore.sh. POSIX sh (busybox ash). Never logs secrets or data.
# shellcheck shell=sh

: "${PGPORT:=5432}" "${PGDATABASE:=zitadel}" "${PGSSLMODE:=require}"
export PGPORT PGDATABASE PGSSLMODE

json_escape() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr -d '\n\r'; }

# log LEVEL MESSAGE [EXTRA_JSON_FIELDS]
log() {
	printf '{"time":"%s","level":"%s","service":"backup","msg":"%s"%s}\n' \
		"$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$(json_escape "$2")" "${3:+,$3}"
}
die() { log error "$1"; exit 1; }

require() {
	for v in "$@"; do
		eval "val=\${$v:-}"
		[ -n "$val" ] || die "$v is required"
	done
}

# Builds the rclone remote "backup:" from BACKUP_S3_* (no config file, nothing on disk).
# Setting RCLONE_CONFIG_BACKUP_TYPE yourself (e.g. "local" in tests) skips the S3 mapping.
configure_remote() {
	require BACKUP_S3_BUCKET
	if [ -z "${RCLONE_CONFIG_BACKUP_TYPE:-}" ]; then
		require BACKUP_S3_ENDPOINT BACKUP_S3_ACCESS_KEY_ID BACKUP_S3_SECRET_ACCESS_KEY
		export RCLONE_CONFIG_BACKUP_TYPE=s3
		export RCLONE_CONFIG_BACKUP_PROVIDER="${BACKUP_S3_PROVIDER:-Other}"
		export RCLONE_CONFIG_BACKUP_ENDPOINT="$BACKUP_S3_ENDPOINT"
		export RCLONE_CONFIG_BACKUP_ACCESS_KEY_ID="$BACKUP_S3_ACCESS_KEY_ID"
		export RCLONE_CONFIG_BACKUP_SECRET_ACCESS_KEY="$BACKUP_S3_SECRET_ACCESS_KEY"
		export RCLONE_CONFIG_BACKUP_REGION="${BACKUP_S3_REGION:-auto}"
		# Virtual-host style suits Railway Buckets, AWS S3 and R2; set true for MinIO-like servers.
		export RCLONE_CONFIG_BACKUP_FORCE_PATH_STYLE="${BACKUP_S3_FORCE_PATH_STYLE:-false}"
		# Scoped credentials usually cannot create or list buckets.
		export RCLONE_CONFIG_BACKUP_NO_CHECK_BUCKET=true
	fi
	DEST="backup:${BACKUP_S3_BUCKET}/${BACKUP_PREFIX:-zitadel}"
}

# Retries transient storage errors; quiet unless something fails.
rclone_cmd() {
	rclone --retries 5 --low-level-retries 10 --retries-sleep 5s --log-level ERROR --use-json-log "$@"
}

wait_for_db() {
	tries=0
	until pg_isready --quiet --timeout=5; do
		tries=$((tries + 1))
		[ "$tries" -lt 24 ] || die "database $PGHOST:$PGPORT not ready after 2 minutes"
		sleep 5
	done
}
