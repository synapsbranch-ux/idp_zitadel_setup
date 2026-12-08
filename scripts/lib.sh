# Helpers shared by the scripts in this directory (bash).
# shellcheck shell=bash

info() { printf '\033[32m==>\033[0m %s\n' "$*" >&2; }
warn() { printf '\033[33mwarning:\033[0m %s\n' "$*" >&2; }
die() { printf '\033[31merror:\033[0m %s\n' "$*" >&2; exit 1; }

random_hex() { openssl rand -hex "$1"; }

# Satisfies ZITADEL's default password complexity (upper, lower, digit, symbol, 12+).
admin_password() { printf 'Idp-%s-7!' "$(openssl rand -hex 12)"; }

# Prints "<private key> <public key>", each a single-line base64 PEM (RSA 2048, PKCS#8).
rsa_keypair() {
	local key
	key=$(openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 2>/dev/null)
	printf '%s %s\n' \
		"$(printf '%s\n' "$key" | openssl base64 -A)" \
		"$(printf '%s\n' "$key" | openssl pkey -pubout | openssl base64 -A)"
}

# age_keygen FILE: writes a post-quantum hybrid age identity (ML-KEM + X25519) to FILE (mode 600)
# and prints its public key. Backups are kept for months: classic keys risk "decrypt later".
# Uses a local age-keygen, or the backup image when age is not installed.
age_keygen() {
	if command -v age-keygen >/dev/null; then
		age-keygen -pq -o "$1" 2>/dev/null
		age-keygen -y "$1"
	else
		docker run --rm --entrypoint age-keygen "$(backup_image)" -pq >"$1" 2>/dev/null
		chmod 600 "$1"
		docker run --rm -i --entrypoint age-keygen "$(backup_image)" -y <"$1"
	fi
}

backup_image() {
	docker build -q services/backup
}
