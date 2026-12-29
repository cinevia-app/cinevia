// Inviting devices away from home: node --test test/invitations.test.mjs
import { test } from "node:test";
import assert from "node:assert/strict";
import { Connection } from "../core/connection.js";
import { canInvite, invite, endInvitation, invitationLine, approveInvitation, ownDevices, releaseDevice } from "../core/invitations.js";
import { setLanguage } from "../core/language.js";

setLanguage("en");

function connection() {
  const calls = [];
  const f = async (url, init = {}) => {
    calls.push([init.method, new URL(url).pathname, init.body && JSON.parse(init.body)]);
    return init.method === "DELETE" ? new Response(null, { status: 204 })
      : new Response(JSON.stringify({ invitation: { id: "inv-1" }, link: "x" }), { status: 201, headers: { "content-type": "application/json" } });
  };
  return { v: new Connection({ base: "https://x", token: "mh1_t", fetch: f }), calls };
}

test("only with the extension", () => {
  assert.equal(canInvite({ extensions: ["invitations"] }), true);
  assert.equal(canInvite({ extensions: [] }), false);
  assert.equal(canInvite(null), false);
});

test("create: trimmed name, profile and days; no name is an error before sending", async () => {
  const { v, calls } = connection();
  await invite(v, { name: " Anna ", profileId: "pro-2", validDays: 7 });
  await invite(v, { name: "Ben", profileId: "" });
  assert.deepEqual(calls, [["POST", "/api/v2/invitations", { name: "Anna", profile_id: "pro-2", valid_days: 7 }], ["POST", "/api/v2/invitations", { name: "Ben" }]]);
  await assert.rejects(invite(v, { name: "  " }), /name/);
  assert.equal(calls.length, 2);
});

test("end: open ones are withdrawn, redeemed ones lose the device", async () => {
  const { v, calls } = connection();
  await endInvitation(v, { id: "inv-1", status: "open" });
  await endInvitation(v, { id: "inv-2", status: "redeemed", device_id: "ger-5" });
  assert.deepEqual(calls.map((c) => c[1]), ["/api/v2/invitations/inv-1", "/api/v2/devices/ger-5"]);
});

test("waiting device: approve; state names it and who invited", async () => {
  const { v, calls } = connection();
  await approveInvitation(v, { id: "inv-4" });
  assert.deepEqual(calls[0].slice(0, 2), ["POST", "/api/v2/invitations/inv-4/approve"]);
  const z = invitationLine({ id: "inv-4", name: "Ben", status: "redeemed", waiting: true, invited_by: "ger-1" }, [], [{ id: "ger-1", name: "Living room" }]);
  assert.equal(z.waiting, true);
  assert.equal(z.state, "waits for your approval · invited by Living room");
});

test("own devices: only paired ones, no guests; a change names just one field", async () => {
  const calls = [];
  const items = [{ id: "ger-1", status: "paired" }, { id: "ger-2", status: "unpaired" }, { id: "ger-3", status: "paired", guest: true }];
  const f = async (url, init = {}) => {
    calls.push([init.method ?? "GET", new URL(url).pathname, init.body && JSON.parse(init.body)]);
    return new Response(JSON.stringify(init.method === "PATCH" ? items[0] : { items }), { headers: { "content-type": "application/json" } });
  };
  const v = new Connection({ base: "https://x", token: "mh1_t", fetch: f });
  assert.deepEqual((await ownDevices(v)).map((g) => g.id), ["ger-1"]);
  await releaseDevice(v, items[0], { may_invite: true });
  assert.deepEqual(calls[1], ["PATCH", "/api/v2/devices/ger-1", { may_invite: true }]);
});

test("line: ending an access asks first, withdrawing does not", () => {
  const p = [{ id: "pro-2", name: "Kids" }];
  const a = invitationLine({ id: "inv-1", name: "Anna", status: "redeemed", profile_id: "pro-2" }, p);
  assert.equal(a.state, "connected · profile Kids");
  assert.match(a.question, /Anna/);
  assert.equal(invitationLine({ id: "inv-2", name: "B", status: "open", valid_until: "2026-12-30T10:00:00Z" }).question, null);
});
