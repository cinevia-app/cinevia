// Pairing other devices and one-time link (server session 86): node --test test/pairing.test.mjs
import { test } from "node:test";
import assert from "node:assert/strict";
import { Connection, ProtocolError } from "../core/connection.js";
import { isPairingAddress, oneTimeLinkToken, exchangeOneTimeLink, approvePairing, canApprove } from "../core/setup.js";

function dummy(rules) {
  const calls = [];
  const f = async (url, init = {}) => {
    calls.push({ url, ...init });
    const r = rules.find(([m, re]) => m === (init.method || "GET") && re.test(url));
    if (!r) return new Response(JSON.stringify({ code: "not_found", status: 404 }), { status: 404, headers: { "content-type": "application/problem+json" } });
    const [, , status, body] = r;
    return new Response(body === null ? null : JSON.stringify(body), {
      status, headers: { "content-type": status >= 400 ? "application/problem+json" : "application/json" },
    });
  };
  return { f, calls };
}

test("Addresses of the pairing page: #/pairing (app), the short forms and the old German links", () => {
  for (const h of ["#/pairing", "#pairing", "#/pair", "#pair", "#/kopplung"]) assert.equal(isPairingAddress(h), true, h);   // language-check: german-data
  for (const h of ["", "#/", "#/setup", "#/pairing/x", null]) assert.equal(isPairingAddress(h), false, String(h));
});

test("One-time link: only #/login/mh1_… (or the old #/anmelden/mh1_…) with enough characters", () => {   // language-check: german-data
  assert.equal(oneTimeLinkToken("#/login/mh1_testOneTimeLink001-qNmKAaDR"), "mh1_testOneTimeLink001-qNmKAaDR");
  assert.equal(oneTimeLinkToken("#/anmelden/mh1_testOneTimeLink001-qNmKAaDR"), "mh1_testOneTimeLink001-qNmKAaDR");   // language-check: german-data
  assert.equal(oneTimeLinkToken("#/login/mh1_short"), null);
  assert.equal(oneTimeLinkToken("#/login/xyz_testOneTimeLink001"), null);
  assert.equal(oneTimeLinkToken("#/login/mh1_testOneTimeLink001<script>"), null);
  assert.equal(oneTimeLinkToken("#/pairing"), null);
});

test("Exchange the one-time link: new token with the same permissions, the link token is revoked", async () => {
  const { f, calls } = dummy([
    ["GET", /\/me$/, 200, { token_id: "tok-7", name: "One-time link (web-link)", permissions: ["read", "manage"] }],
    ["POST", /\/tokens$/, 201, { id: "tok-8", name: "Browser", permissions: ["read", "manage"], created_at: "2026-12-16T10:00:00Z", token: "mh1_new" }],
    ["DELETE", /\/tokens\/tok-7$/, 204, null],
  ]);
  const v = new Connection({ base: "https://x", token: "mh1_link", fetch: f });
  const r = await exchangeOneTimeLink(v, "Browser (Safari, one-time link)");
  assert.deepEqual(r, { token: "mh1_new", tokenId: "tok-8", permissions: ["read", "manage"] });
  assert.equal(JSON.parse(calls[1].body).name, "Browser (Safari, one-time link)");
  assert.deepEqual(JSON.parse(calls[1].body).permissions, ["read", "manage"]);
  assert.equal(calls[1].headers.Authorization, "Bearer mh1_link");
  // revoked with the new token
  assert.equal(calls[2].method, "DELETE");
  assert.equal(calls[2].headers.Authorization, "Bearer mh1_new");
  assert.equal(v.token, "mh1_new");
});

test("One-time link expired or used: 401 comes as a ProtocolError", async () => {
  const { f } = dummy([["GET", /\/me$/, 401, { code: "not_authenticated", status: 401 }]]);
  const v = new Connection({ base: "https://x", token: "mh1_old", fetch: f });
  await assert.rejects(exchangeOneTimeLink(v, "B"), (e) => e instanceof ProtocolError && e.status === 401);
});

test("Approve: POST /pairing/{id}/approve, only if the server reports pairing_approval", async () => {
  const { f, calls } = dummy([["POST", /\/pairing\/pair-1\/approve$/, 200, { id: "pair-1", approved: true, code: "123456" }]]);
  const v = new Connection({ base: "https://x", token: "mh1_t", fetch: f });
  assert.equal((await approvePairing(v, "pair-1")).approved, true);
  assert.equal(calls[0].method, "POST");
  assert.equal(canApprove({ extensions: ["pairing_waiting", "pairing_approval"] }), true);
  assert.equal(canApprove({ extensions: ["pairing_waiting"] }), false);
  assert.equal(canApprove(null), false);
});
