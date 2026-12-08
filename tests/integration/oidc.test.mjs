// OIDC / OAuth 2.0 behaviour of a running deployment (node --test).
import assert from "node:assert/strict";
import { createPublicKey, verify } from "node:crypto";
import { before, describe, test } from "node:test";
import { IDP_URL, adminClient, createFixture, decodeJwt, http, pkcePair } from "../lib/idp.mjs";

const basic = (id, secret) => ({ authorization: `Basic ${Buffer.from(`${id}:${secret}`).toString("base64")}` });

async function verifyJwt(jwt) {
  const { keys } = (await http("GET", "/oauth/v2/keys")).json;
  const { header, payload } = decodeJwt(jwt);
  const jwk = keys.find((k) => k.kid === header.kid);
  if (!jwk) return false;
  const [h, p, s] = jwt.split(".");
  return verify("RSA-SHA256", Buffer.from(`${h}.${p}`), createPublicKey({ key: jwk, format: "jwk" }), Buffer.from(s, "base64url")) && payload;
}

describe("OIDC", () => {
  let fx;
  let token;
  before(async () => {
    fx = await createFixture(adminClient());
  });

  test("discovery document advertises the public issuer and PKCE", async () => {
    const { status, json } = await http("GET", "/.well-known/openid-configuration");
    assert.equal(status, 200);
    assert.equal(json.issuer, IDP_URL);
    assert.ok(json.authorization_endpoint.startsWith(`${IDP_URL}/`));
    assert.ok(json.code_challenge_methods_supported.includes("S256"));
    assert.ok(!json.grant_types_supported.includes("password"), "resource owner password grant must not be offered");
  });

  test("JWKS exposes RSA signing keys", async () => {
    const { status, json } = await http("GET", "/oauth/v2/keys");
    assert.equal(status, 200);
    assert.ok(json.keys.length > 0 && json.keys.every((k) => k.kid && k.kty === "RSA" && !k.d), "public keys only");
  });

  test("machine-to-machine: client credentials issue a signed JWT with audience and roles", async () => {
    const { status, json } = await http("POST", "/oauth/v2/token", {
      headers: basic(fx.machine.clientId, fx.machine.clientSecret),
      form: { grant_type: "client_credentials", scope: `openid urn:zitadel:iam:org:project:id:${fx.projectId}:aud urn:zitadel:iam:org:projects:roles` },
    });
    assert.equal(status, 200, JSON.stringify(json));
    token = json.access_token;
    const claims = await verifyJwt(token);
    assert.ok(claims, "signature verifies against the JWKS");
    assert.equal(claims.iss, IDP_URL);
    assert.ok([].concat(claims.aud).includes(fx.projectId), "project audience present");
    assert.ok(claims.exp > Date.now() / 1000 && claims.exp - claims.iat <= 3600, "short-lived (<= 1 h)");
    // With the "projects:roles" scope ZITADEL scopes the claim to the project.
    assert.ok(claims[`urn:zitadel:iam:org:project:${fx.projectId}:roles`]?.reader, "role claim present");
  });

  const introspect = async (t) => (await http("POST", "/oauth/v2/introspect", { headers: basic(fx.api.clientId, fx.api.clientSecret), form: { token: t } })).json;
  const clientCredentials = (secret) => http("POST", "/oauth/v2/token", {
    headers: basic(fx.machine.clientId, secret),
    form: { grant_type: "client_credentials", scope: `openid urn:zitadel:iam:org:project:id:${fx.projectId}:aud` },
  });

  test("introspection: active token; tampered token inactive", async () => {
    assert.equal((await introspect(token)).active, true);
    const tampered = token.slice(0, -4) + (token.endsWith("AAAA") ? "BBBB" : "AAAA");
    assert.equal(await verifyJwt(tampered), false, "tampered signature fails local verification");
    assert.equal((await introspect(tampered)).active, false, "tampered token is inactive");
  });

  test("wrong client secret gets no token", async () => {
    const { status, json } = await clientCredentials("wrong-secret");
    assert.ok([400, 401].includes(status));
    assert.ok(["invalid_client", "invalid_request"].includes(json.error));
    assert.equal(json.access_token, undefined);
  });

  // /oauth/v2/revoke only accepts OIDC application clients. For service accounts, rotating the
  // secret stops new tokens; tokens already issued stay valid until they expire (<= 1 h here).
  // Deactivating the account invalidates them at once (emergency revocation).
  test("secret rotation: old secret refused, new one works, issued tokens live until expiry", async () => {
    const rotated = await adminClient()("PUT", `/management/v1/users/${fx.machine.userId}/secret`, {}, fx.orgId);
    assert.ok([400, 401].includes((await clientCredentials(fx.machine.clientSecret)).status));
    const fresh = await clientCredentials(rotated.clientSecret);
    assert.equal(fresh.status, 200);
    assert.equal((await introspect(token)).active, true, "documented: rotation does not revoke issued tokens");
    fx.machine.clientSecret = rotated.clientSecret;
    token = fresh.json.access_token;
  });

  test("deactivating the service account invalidates its tokens", async () => {
    assert.equal((await introspect(token)).active, true);
    await adminClient()("POST", `/v2/users/${fx.machine.userId}/deactivate`, {});
    assert.equal((await introspect(token)).active, false);
    assert.notEqual((await clientCredentials(fx.machine.clientSecret)).status, 200);
  });

  const authorize = (params) => http("GET", `/oauth/v2/authorize?${new URLSearchParams(params)}`, { raw: true });

  test("authorization code + PKCE request is sent to Login V2", async () => {
    const { challenge } = pkcePair();
    const res = await authorize({ client_id: fx.web.clientId, redirect_uri: fx.redirectUri, response_type: "code", scope: "openid profile email offline_access", code_challenge: challenge, code_challenge_method: "S256", state: "s1" });
    assert.equal(res.status, 302);
    assert.match(new URL(res.headers.get("location"), IDP_URL).pathname, /^\/ui\/v2\/login\/login/);
  });

  test("unregistered redirect URI is refused and never redirected to", async () => {
    const { challenge } = pkcePair();
    const res = await authorize({ client_id: fx.web.clientId, redirect_uri: "https://evil.example/callback", response_type: "code", scope: "openid", code_challenge: challenge, code_challenge_method: "S256" });
    assert.ok(!(res.headers.get("location") || "").includes("evil.example"));
    assert.ok(res.status >= 400, `status ${res.status}`);
  });
  // PKCE is enforced when the code is exchanged: see tests/e2e/login.spec.mjs.
});
