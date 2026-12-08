// Security behaviour of a running deployment (node --test). Run only against infrastructure
// you are authorized to test.
import assert from "node:assert/strict";
import { before, describe, test } from "node:test";
import { IDP_URL, adminClient, createFixture, http, systemUserToken } from "../lib/idp.mjs";

const basic = (id, secret) => ({ authorization: `Basic ${Buffer.from(`${id}:${secret}`).toString("base64")}` });

describe("security", () => {
  let a;
  let b;
  let ownerA; // token of a service account that is ORG_OWNER of organization A only
  const admin = adminClient();

  before(async () => {
    [a, b] = [await createFixture(admin), await createFixture(admin)];
    await admin("POST", "/management/v1/orgs/me/members", { userId: a.machine.userId, roles: ["ORG_OWNER"] }, a.orgId);
    const { json } = await http("POST", "/oauth/v2/token", {
      headers: basic(a.machine.clientId, a.machine.clientSecret),
      form: { grant_type: "client_credentials", scope: "openid urn:zitadel:iam:org:project:id:zitadel:aud" },
    });
    ownerA = json.access_token;
    assert.ok(ownerA, "organization owner token");
  });

  const as = (token, method, path, body, orgId) => http(method, path, { token, body, headers: orgId ? { "x-zitadel-orgid": orgId } : {} });

  test("APIs require authentication", async () => {
    assert.equal((await http("POST", "/management/v1/users/_search", { body: {} })).status, 401);
    assert.equal((await http("POST", "/admin/v1/orgs/_search", { body: {} })).status, 401);
    assert.equal((await http("GET", "/v2/users/" + a.user.userId)).status, 401);
  });

  test("organization owner works inside its own organization", async () => {
    const { status, json } = await as(ownerA, "POST", "/management/v1/users/_search", {}, a.orgId);
    assert.equal(status, 200);
    assert.ok(json.result.some((u) => u.id === a.user.userId));
  });

  // ZITADEL answers 403 or 404 (the other organization is hidden); both deny access.
  const denied = (status) => [401, 403, 404].includes(status);

  test("cross-organization access is denied", async () => {
    assert.ok(denied((await as(ownerA, "POST", "/management/v1/users/_search", {}, b.orgId)).status), "list users of B");
    assert.ok([403, 404].includes((await as(ownerA, "GET", `/v2/users/${b.user.userId}`)).status), "read user of B");
    assert.ok([403, 404].includes((await as(ownerA, "GET", `/management/v1/users/${b.user.userId}`, undefined, a.orgId)).status), "read user of B through A");
    assert.ok(denied((await as(ownerA, "POST", `/management/v1/users/${b.user.userId}/grants`, { projectId: b.projectId, roleKeys: ["editor"] }, b.orgId)).status), "grant roles in B");
    const create = await as(ownerA, "POST", "/v2/users/human", { organization: { orgId: b.orgId }, username: "intruder", profile: { givenName: "x", familyName: "y" }, email: { email: "intruder@example.com" } });
    assert.ok([403, 404].includes(create.status), `create user in B: ${create.status}`);
  });

  test("organization owner cannot escalate to instance administrator", async () => {
    assert.ok(denied((await as(ownerA, "POST", "/admin/v1/members", { userId: a.machine.userId, roles: ["IAM_OWNER"] })).status), "add itself as IAM_OWNER");
    assert.ok(denied((await as(ownerA, "PUT", "/admin/v1/policies/login", { allowRegister: true })).status), "change instance policy");
    assert.ok(denied((await as(ownerA, "POST", "/system/v1/instances/_search", {})).status), "system API");
    const members = (await as(systemUserToken(), "POST", "/admin/v1/members/_search", {})).json.result;
    assert.ok(!members.some((m) => m.userId === a.machine.userId), "no instance membership was created");
  });

  const loginSkip = !process.env.SYSTEM_USER_PRIVATE_KEY && "SYSTEM_USER_PRIVATE_KEY not available (sealed on Railway)";

  test("the login client credential cannot change settings, create orgs or use the System API", { skip: loginSkip }, async () => {
    const login = systemUserToken(process.env.SYSTEM_USER_PRIVATE_KEY, "login-client");
    assert.equal((await as(login, "GET", "/v2/settings/login")).status, 200, "what the login needs works");
    assert.equal((await as(login, "POST", "/v2/organizations", { name: "evil" })).status, 403);
    assert.equal((await as(login, "PUT", "/admin/v1/policies/login", { allowRegister: true })).status, 403);
    assert.equal((await as(login, "POST", "/system/v1/instances/_search", {})).status, 403);
  });

  // Documented residual risk (docs/THREAT_MODEL.md): ZITADEL's built-in IAM_LOGIN_CLIENT role
  // includes iam.member.write, so the login credential can grant instance roles. This test
  // fails if an upgrade changes that, so the documentation can be updated. It uses the
  // read-only IAM_OWNER_VIEWER role and removes it again.
  test("documented: the login client role can manage instance members", { skip: loginSkip }, async () => {
    const login = systemUserToken(process.env.SYSTEM_USER_PRIVATE_KEY, "login-client");
    const add = await as(login, "POST", "/admin/v1/members", { userId: a.user.userId, roles: ["IAM_OWNER_VIEWER"] });
    try {
      assert.equal(add.status, 200);
    } finally {
      await as(systemUserToken(), "DELETE", `/admin/v1/members/${a.user.userId}`);
    }
  });

  test("a token for another audience is rejected", async () => {
    const forged = systemUserToken(process.env.TEST_ADMIN_PRIVATE_KEY, process.env.TEST_ADMIN_USER_ID || "idp-tests", "https://other-idp.example.com");
    assert.equal((await as(forged, "GET", "/v2/settings/login")).status, 401);
  });

  test("secure defaults are applied to the instance", async () => {
    const t = systemUserToken();
    const login = (await as(t, "GET", "/v2/settings/login")).json.settings;
    assert.equal(login.allowRegister ?? false, false, "self-registration disabled");
    assert.equal(login.forceMfa, true, "MFA enforced");
    assert.equal(login.ignoreUnknownUsernames, true, "no username enumeration");
    assert.equal((await as(t, "GET", "/v2/settings/password/complexity")).json.settings.minLength, "12");
    assert.equal((await as(t, "GET", "/v2/settings/lockout")).json.settings.maxPasswordAttempts, "10");
    assert.equal((await as(t, "GET", "/admin/v1/policies/domain")).json.policy.validateOrgDomains, true);
    const oidc = (await as(t, "GET", "/admin/v1/settings/oidc")).json.settings;
    assert.equal(oidc.accessTokenLifetime, "3600s");
  });

  test("client-supplied instance and forwarding headers cannot change the issuer", async () => {
    const spoofed = await http("GET", "/.well-known/openid-configuration", {
      headers: { "x-zitadel-instance-host": "evil.example", "x-zitadel-public-host": "evil.example", forwarded: "host=evil.example;proto=https", "x-forwarded-host": "evil.example" },
    });
    assert.equal(spoofed.json.issuer, IDP_URL);
  });

  test("internal endpoints are not exposed and responses carry security headers", async () => {
    for (const p of ["/debug/metrics", "/debug/ready", "/debug/healthz"]) assert.equal((await http("GET", p, { raw: true })).status, 404, p);
    assert.equal((await http("GET", "/notify/email", { raw: true })).status, 404);
    const unsigned = await http("POST", "/notify/email", { body: {}, raw: true });
    assert.ok([401, 502, 503].includes(unsigned.status), `unsigned webhook: ${unsigned.status}`);
    const res = await http("GET", "/ui/console/", { raw: true });
    assert.equal(res.headers.get("x-content-type-options"), "nosniff");
    assert.ok(res.headers.get("content-security-policy"));
    // Railway's edge adds its own Server header; the backend (Caddy, ZITADEL) must not be disclosed.
    assert.ok(!/caddy|zitadel/i.test(res.headers.get("server") || ""), "backend not disclosed in Server header");
  });
});
