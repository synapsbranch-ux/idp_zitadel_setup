# ZITADEL Login V2 (Next.js): the official image, unmodified, pinned by digest.
# Keep the tag identical to services/zitadel/Dockerfile (Dependabot groups both).
FROM ghcr.io/zitadel/zitadel-login:v4.22.0@sha256:15f547506223991daf840057ab5e220e528e53576a8ce01f7178902901250d8f

# The login authenticates to the API as the "login-client" system user (a JWT signed
# with SYSTEM_USER_PRIVATE_KEY). ZITADEL only trusts the matching public key, given
# in ZITADEL_SYSTEMAPIUSERS with the single role IAM_LOGIN_CLIENT.
# Port 8080 like every other service: Railway injects PORT=8080, which overrides the image default 3000.
ENV SYSTEM_USER_ID=login-client \
    PORT=8080 \
    HOSTNAME=::

# Clock skew between containers: the login signs its JWT with iat = now and ZITADEL rejects it while its own
# clock is behind ("issuedAt of token is in the future", 3 to 4 s measured on Sanophar), which surfaces as 401
# errors and then "Minified React error #441" on the sign-in page. The token is therefore dated 60 s in the
# past and its expiry is shortened by the same 60 s (total validity stays 1 h; signature and audience are unchanged). The pattern is checked: if a new image version changes
# it, the build fails instead of silently losing the fix.
RUN set -eu; \
    motif='.setProtectedHeader({alg:"RS256"}).setIssuedAt().setExpirationTime('; \
    fichiers=$(find /app/apps/login/.next -name '*.js' -exec grep -lF "$motif" {} +); \
    [ -n "$fichiers" ] || { echo "iat fix: pattern not found, image changed?" >&2; exit 1; }; \
    echo "$fichiers" | xargs sed -i 's#\.setProtectedHeader({alg:"RS256"})\.setIssuedAt()\.setExpirationTime(\([a-z]\)??"1h")#.setProtectedHeader({alg:"RS256"}).setIssuedAt(Math.floor(Date.now()/1000)-60).setExpirationTime(\1??"59m")#g'; \
    restants=$(find /app/apps/login/.next -name '*.js' -exec grep -lF "$motif" {} + || true); \
    [ -z "$restants" ] || { echo "iat fix: pattern still present" >&2; exit 1; }; \
    [ -n "$(find /app/apps/login/.next -name '*.js' -exec grep -lF 'setIssuedAt(Math.floor(Date.now()/1000)-60)' {} +)" ]
