# ZITADEL Login V2 (Next.js): the official image, unmodified, pinned by digest.
# Keep the tag identical to services/zitadel/Dockerfile (Dependabot groups both).
FROM ghcr.io/zitadel/zitadel-login:v4.21.0@sha256:1a549d603810df9086c54b95c30f2d1a9e38f7e85a8dc30aa650f18eb5dcf24c

# The login authenticates to the API as the "login-client" system user (a JWT signed
# with SYSTEM_USER_PRIVATE_KEY). ZITADEL only trusts the matching public key, given
# in ZITADEL_SYSTEMAPIUSERS with the single role IAM_LOGIN_CLIENT.
# Port 8080 like every other service: Railway injects PORT=8080, which overrides the image default 3000.
ENV SYSTEM_USER_ID=login-client \
    PORT=8080 \
    HOSTNAME=::
