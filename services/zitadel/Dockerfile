# ZITADEL API + Management Console: the official image, unmodified, pinned by digest.
# Keep the tag identical to services/login/Dockerfile (Dependabot groups both).
FROM ghcr.io/zitadel/zitadel:v4.21.0@sha256:07029b6b0690a089f4f518f6c0ef8a9b9ec30045a2514af139de4170e7b933c4

# Static, non-secret defaults. A variable set on the Railway service (or in compose)
# overrides any of these. Instance-level policies only apply when the instance is
# first created; later changes are made in the Console and are never reset here.
ENV ZITADEL_PORT=8080 \
    ZITADEL_EXTERNALPORT=443 \
    ZITADEL_EXTERNALSECURE=true \
    ZITADEL_TLS_ENABLED=false \
    ZITADEL_DATABASE_POSTGRES_PORT=5432 \
    ZITADEL_DATABASE_POSTGRES_DATABASE=zitadel \
    ZITADEL_DATABASE_POSTGRES_USER_USERNAME=zitadel \
    ZITADEL_DATABASE_POSTGRES_USER_SSL_MODE=require \
    ZITADEL_DATABASE_POSTGRES_ADMIN_SSL_MODE=require \
    ZITADEL_DATABASE_POSTGRES_AWAITINITIALCONN=5m \
    ZITADEL_INSTRUMENTATION_LOG_FORMAT=json \
    ZITADEL_LOG_FORMATTER_FORMAT=json \
    ZITADEL_SERVICEPING_ENABLED=false \
    ZITADEL_FIRSTINSTANCE_INSTANCENAME=IDP \
    ZITADEL_FIRSTINSTANCE_ORG_NAME=Administration \
    ZITADEL_FIRSTINSTANCE_ORG_HUMAN_FIRSTNAME=Instance \
    ZITADEL_FIRSTINSTANCE_ORG_HUMAN_LASTNAME=Administrator \
    ZITADEL_FIRSTINSTANCE_ORG_HUMAN_PASSWORDCHANGEREQUIRED=true \
    ZITADEL_DEFAULTINSTANCE_LOGINPOLICY_ALLOWREGISTER=false \
    ZITADEL_DEFAULTINSTANCE_LOGINPOLICY_FORCEMFA=true \
    ZITADEL_DEFAULTINSTANCE_LOGINPOLICY_IGNOREUNKNOWNUSERNAMES=true \
    ZITADEL_DEFAULTINSTANCE_PASSWORDCOMPLEXITYPOLICY_MINLENGTH=12 \
    ZITADEL_DEFAULTINSTANCE_LOCKOUTPOLICY_MAXPASSWORDATTEMPTS=10 \
    ZITADEL_DEFAULTINSTANCE_LOCKOUTPOLICY_MAXOTPATTEMPTS=10 \
    ZITADEL_DEFAULTINSTANCE_DOMAINPOLICY_VALIDATEORGDOMAINS=true \
    ZITADEL_DEFAULTINSTANCE_OIDCSETTINGS_ACCESSTOKENLIFETIME=1h \
    ZITADEL_DEFAULTINSTANCE_OIDCSETTINGS_IDTOKENLIFETIME=1h \
    ZITADEL_CACHES_CONNECTORS_REDIS_CIRCUITBREAKER_MAXFAILURERATIO=0 \
    ZITADEL_CACHES_CONNECTORS_REDIS_CIRCUITBREAKER_MAXRETRYREQUESTS=5 \
    ZITADEL_CACHES_CONNECTORS_REDIS_CIRCUITBREAKER_TIMEOUT=15s

# Redis cache (used only when ZITADEL_CACHES_CONNECTORS_REDIS_ENABLED=true): with the default
# 10% failure-ratio rule, a single rejected handshake at startup opens the circuit breaker and
# the cache stays unused. Only "5 consecutive failures" trips it here; Postgres stays the source.

# init and setup are idempotent: on every start they only apply what is missing.
# TLS ends at Railway's edge; ZITADEL speaks h2c behind the gateway.
CMD ["start-from-init", "--masterkeyFromEnv", "--tlsMode", "external"]
