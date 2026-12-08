# Integrating applications

Issuer: `https://<domain>` · Discovery: `https://<domain>/.well-known/openid-configuration`
· JWKS: `/oauth/v2/keys` · Token: `/oauth/v2/token` · Introspection: `/oauth/v2/introspect`.

Create a **project** per product, then one **application** per client in the Console. Use any
certified OIDC library; it reads the discovery document.

## Web applications

- Single-page or browser apps: application type **User Agent**, authentication method **NONE**,
  authorization code + **PKCE**.
- Server-rendered apps can use type **Web** with a client secret or private key JWT, still with PKCE.
- Register exact redirect and post-logout URIs; unregistered URIs are refused.
- Scopes: `openid profile email`, `offline_access` for refresh tokens.

## Mobile applications

Type **Native**, authorization code + PKCE, redirect URI with a custom scheme
(`com.example.app:/callback`) or a claimed HTTPS link. Use the system browser
(AppAuth or equivalent), not an embedded web view.

## Backend APIs

Access tokens can be **JWT or opaque** depending on the application's token type setting: do not
assume JWT.

- **JWT**: verify the signature with `/oauth/v2/keys`, `iss` = issuer, `aud` contains your
  **project ID**, `exp` not passed.
- **Opaque or JWT**: call introspection with an **API** application's credentials.

```js
// Node: npm i jose
import { createRemoteJWKSet, jwtVerify } from "jose";
const ISSUER = "https://auth.example.com";
const jwks = createRemoteJWKSet(new URL(`${ISSUER}/oauth/v2/keys`));
const { payload } = await jwtVerify(token, jwks, { issuer: ISSUER, audience: PROJECT_ID });
```

```python
# Python: pip install pyjwt[crypto]
import jwt
ISSUER = "https://auth.example.com"
key = jwt.PyJWKClient(f"{ISSUER}/oauth/v2/keys").get_signing_key_from_jwt(token).key
claims = jwt.decode(token, key, algorithms=["RS256"], issuer=ISSUER, audience=PROJECT_ID)
```

## Machine to machine

Create a **service account** (user of type machine), generate a client secret, and grant it project
roles. Request a token with `client_credentials` and HTTP Basic auth:

```bash
curl -s -u "$CLIENT_ID:$CLIENT_SECRET" https://auth.example.com/oauth/v2/token \
  -d grant_type=client_credentials \
  --data-urlencode "scope=openid urn:zitadel:iam:org:project:id:$PROJECT_ID:aud urn:zitadel:iam:org:projects:roles"
```

```python
import requests
r = requests.post(f"{ISSUER}/oauth/v2/token", auth=(CLIENT_ID, CLIENT_SECRET), data={
    "grant_type": "client_credentials",
    "scope": f"openid urn:zitadel:iam:org:project:id:{PROJECT_ID}:aud urn:zitadel:iam:org:projects:roles",
})
access_token = r.json()["access_token"]
```

Rotating the secret does not revoke issued tokens (valid until expiry, 1 h by default);
deactivating the service account does ([SECURITY.md](../SECURITY.md)).

## Roles (RBAC)

1. Define **roles** in the project (e.g. `admin`, `reader`).
2. Give users or service accounts **authorizations** (role assignments); grant the project to other
   organizations with **project grants** when customers manage their own users.
3. Enable **assert roles on authentication** on the project (or request the scope
   `urn:zitadel:iam:org:projects:roles`).
4. Read the claim `urn:zitadel:iam:org:project:<projectId>:roles`: an object whose keys are role
   names (values map organization IDs to domains).

```js
const roles = Object.keys(payload[`urn:zitadel:iam:org:project:${PROJECT_ID}:roles`] ?? {});
```

## External identity providers (optional)

Google, Microsoft Entra ID, GitHub, Apple, and generic OIDC or SAML providers are configured in the
Console (*Default settings* or per organization → *Identity providers*). Use the callback URL the
Console shows. Not configured by this template and not covered by its tests.
