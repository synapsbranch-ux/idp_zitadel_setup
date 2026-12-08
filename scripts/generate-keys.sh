#!/usr/bin/env bash
# Generates the three values a Railway deployment needs that Railway cannot generate itself
# (template functions only produce random strings, not key pairs). Run it once PER deployment
# and never reuse the output for another deployment or environment.
#
#   scripts/generate-keys.sh [OUTPUT_DIR]
#
# Prints the template inputs, and writes the backup decryption identity to
# OUTPUT_DIR/backup-age-identity-<timestamp>.txt: move that file to your password manager or
# offline storage, then delete it. Without it, backups cannot be decrypted.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/lib.sh

out_dir="${1:-.}"
[[ -d "$out_dir" ]] || die "output directory $out_dir does not exist"
umask 077
identity="$out_dir/backup-age-identity-$(date -u +%Y%m%dT%H%M%SZ).txt"

read -r login_private login_public < <(rsa_keypair)
age_recipient=$(age_keygen "$identity")

cat <<EOF
Paste these values in the Railway template (or service variables):

  zitadel service
    LOGIN_CLIENT_PUBLIC_KEY=$login_public

  login service (seal this variable after saving it)
    SYSTEM_USER_PRIVATE_KEY=$login_private

  backup service
    BACKUP_AGE_RECIPIENT=$age_recipient

EOF
warn "backup decryption identity written to $identity"
warn "store it offline (password manager / vault) and delete the file: it is NOT needed in Railway"
