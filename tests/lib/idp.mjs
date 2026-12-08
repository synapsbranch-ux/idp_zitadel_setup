// Test helpers for a running deployment. No dependencies: Node 20+ (fetch, crypto).
//
//   IDP_URL                 public URL of the gateway (default http://localhost:8088)
//   TEST_ADMIN_PRIVATE_KEY  base64 PEM of the "idp-tests" system user (IAM_OWNER), test environments only
//   TEST_ADMIN_USER_ID      system user name (default idp-tests)
import { createHash, createHmac, createSign, randomBytes } from "node:crypto";

export const IDP_URL = (process.env.IDP_URL || "http://localhost:8088").replace(/\/$/, "");
const b64url = (buf) => Buffer.from(buf).toString("base64url");

// Signs a short-lived JWT for a ZITADEL system user (same mechanism as the Login V2 client).
export function systemUserToken(privateKeyB64 = process.env.TEST_ADMIN_PRIVATE_KEY, subject = process.env.TEST_ADMIN_USER_ID || "idp-tests", audience = IDP_URL) {
  if (!privateKeyB64) throw new Error("TEST_ADMIN_PRIVATE_KEY is not set");
  const now = Math.floor(Date.now() / 1000);
  const head = b64url(JSON.stringify({ alg: "RS256", typ: "JWT" }));
  const body = b64url(JSON.stringify({ iss: subject, sub: subject, aud: audience, iat: now, exp: now + 600 }));
  const sig = createSign("RSA-SHA256").update(`${head}.${body}`).sign(Buffer.from(privateKeyB64, "base64").toString());
  return `${head}.${body}.${b64url(sig)}`;
}

export async function http(method, path, { token, body, headers = {}, form, raw = false } = {}) {
  const h = { ...headers };
  if (token) h.authorization = `Bearer ${token}`;
  let payload;
  if (form) {
    h["content-type"] = "application/x-www-form-urlencoded";
    payload = new URLSearchParams(form).toString();
  } else if (body !== undefined) {
    h["content-type"] = "application/json";
    payload = JSON.stringify(body);
  }
  const res = await fetch(path.startsWith("http") ? path : IDP_URL + path, { method, headers: h, body: payload, redirect: "manual" });
  if (raw) return res;
  const text = await res.text();
  let json;
  try { json = text ? JSON.parse(text) : {}; } catch { json = { raw: text }; }
  return { status: res.status, json, headers: res.headers };
}

// Admin API client authenticated as the test system user; fails loudly on non-2xx.
export function adminClient() {
  const token = systemUserToken();
  return async (method, path, body, orgId) => {
    const r = await http(method, path, { token, body, headers: orgId ? { "x-zitadel-orgid": orgId } : {} });
    if (r.status >= 300) throw new Error(`${method} ${path} -> ${r.status} ${JSON.stringify(r.json)}`);
    return r.json;
  };
}

export const uniq = (prefix) => `${prefix}-${Date.now().toString(36)}-${randomBytes(3).toString("hex")}`;
export const strongPassword = () => `Tst-${randomBytes(9).toString("hex")}-9!`;

export function pkcePair() {
  const verifier = b64url(randomBytes(48));
  return { verifier, challenge: b64url(createHash("sha256").update(verifier).digest()) };
}

export function decodeJwt(jwt) {
  const [h, p] = jwt.split(".");
  return { header: JSON.parse(Buffer.from(h, "base64url")), payload: JSON.parse(Buffer.from(p, "base64url")) };
}

// RFC 6238 TOTP (SHA-1, 6 digits, 30 s), enough for ZITADEL's authenticator enrollment.
export function totp(secretBase32, at = Date.now()) {
  const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
  let bits = "";
  for (const c of secretBase32.replace(/=+$/, "").toUpperCase()) bits += alphabet.indexOf(c).toString(2).padStart(5, "0");
  const key = Buffer.from(bits.match(/.{8}/g).map((b) => parseInt(b, 2)));
  const counter = Buffer.alloc(8);
  counter.writeBigUInt64BE(BigInt(Math.floor(at / 1000 / 30)));
  const hmac = createHmac("sha1", key).update(counter).digest();
  const off = hmac[hmac.length - 1] & 0xf;
  return String((hmac.readUInt32BE(off) & 0x7fffffff) % 1e6).padStart(6, "0");
}


// Creates an isolated organization with a project, two roles, a PKCE web app, an API app
// (for introspection), a machine user (client credentials) and a human user with a role.
export async function createFixture(admin, { name = uniq("it"), redirectUri = "http://localhost:3999/callback" } = {}) {
  const org = await admin("POST", "/v2/organizations", { name });
  const orgId = org.organizationId;
  const project = await admin("POST", "/management/v1/projects", { name: `${name}-project`, projectRoleAssertion: true }, orgId);
  const projectId = project.id;
  for (const key of ["reader", "editor"]) {
    await admin("POST", `/management/v1/projects/${projectId}/roles`, { roleKey: key, displayName: key }, orgId);
  }
  const web = await admin("POST", `/management/v1/projects/${projectId}/apps/oidc`, {
    name: "web-pkce",
    redirectUris: [redirectUri],
    postLogoutRedirectUris: [redirectUri.replace("/callback", "/logged-out")],
    responseTypes: ["OIDC_RESPONSE_TYPE_CODE"],
    grantTypes: ["OIDC_GRANT_TYPE_AUTHORIZATION_CODE", "OIDC_GRANT_TYPE_REFRESH_TOKEN"],
    appType: "OIDC_APP_TYPE_USER_AGENT",
    authMethodType: "OIDC_AUTH_METHOD_TYPE_NONE",
    accessTokenType: "OIDC_TOKEN_TYPE_JWT",
    accessTokenRoleAssertion: true,
    idTokenRoleAssertion: true,
    idTokenUserinfoAssertion: true,
    devMode: redirectUri.startsWith("http://"),
  }, orgId);
  const api = await admin("POST", `/management/v1/projects/${projectId}/apps/api`, { name: "resource-api", authMethodType: "API_AUTH_METHOD_TYPE_BASIC" }, orgId);
  const machine = await admin("POST", "/management/v1/users/machine", { userName: `${name}-svc`, name: "test service", accessTokenType: "ACCESS_TOKEN_TYPE_JWT" }, orgId);
  const secret = await admin("PUT", `/management/v1/users/${machine.userId}/secret`, {}, orgId);
  await admin("POST", `/management/v1/users/${machine.userId}/grants`, { projectId, roleKeys: ["reader"] }, orgId);

  const password = strongPassword();
  const username = `${name}-user`;
  const human = await admin("POST", "/v2/users/human", {
    organization: { orgId },
    username,
    profile: { givenName: "Test", familyName: "User" },
    email: { email: `${username}@example.com`, isVerified: true },
    password: { password, changeRequired: false },
  });
  await admin("POST", `/management/v1/users/${human.userId}/grants`, { projectId, roleKeys: ["editor"] }, orgId);
  // Pre-register a TOTP authenticator so the forced-MFA login can be completed by tests.
  const totpReg = await admin("POST", `/v2/users/${human.userId}/totp`, {});
  await admin("POST", `/v2/users/${human.userId}/totp/verify`, { code: totp(totpReg.secret) });

  return {
    orgId, projectId, redirectUri,
    web: { clientId: web.clientId },
    api: { clientId: api.clientId, clientSecret: api.clientSecret },
    machine: { userId: machine.userId, clientId: secret.clientId, clientSecret: secret.clientSecret },
    user: { userId: human.userId, username, loginName: username, password, totpSecret: totpReg.secret },
  };
}
