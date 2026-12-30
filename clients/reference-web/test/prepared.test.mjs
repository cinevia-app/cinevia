// Changes prepared by an assistant: node --test test/prepared.test.mjs
import { test } from "node:test";
import assert from "node:assert/strict";
import { Connection } from "../core/connection.js";
import { setLanguage } from "../core/language.js";
import { isPreparedAddress, preparedAction, preparedDevice, preparedText, runPrepared } from "../core/prepared.js";

setLanguage("en");

function connection(answer = {}) {
  const calls = [];
  const f = async (url, init = {}) => {
    calls.push([init.method, new URL(url).pathname, init.body && JSON.parse(init.body)]);
    return init.method === "DELETE" ? new Response(null, { status: 204 })
      : new Response(JSON.stringify(answer), { status: 200, headers: { "content-type": "application/json" } });
  };
  return { v: new Connection({ base: "https://x", token: "mh1_t", fetch: f }), calls };
}

test("address: known actions with valid values only", () => {
  assert.equal(isPreparedAddress("#/confirm?action=invite"), true);
  assert.equal(isPreparedAddress("#/confirmed"), false);
  assert.deepEqual(preparedAction("#/confirm?action=add_source&path=%2Fsrv%2Fmy%20films"), { action: "add_source", path: "/srv/my films" });
  assert.deepEqual(preparedAction("#/confirm?action=create_profile&name=Kids&fsk=6"), { action: "create_profile", name: "Kids", fsk: 6 });
  assert.deepEqual(preparedAction("#/confirm?action=invite&name=Anna"), { action: "invite", name: "Anna", days: 7 });
  assert.deepEqual(preparedAction("#/confirm?action=remote_access&enabled=true"), { action: "remote_access", enabled: true });
  for (const bad of ["", "?action=toString", "?action=delete_all", "?action=add_source&path=films", "?action=create_profile&name=Kids&fsk=7", "?action=create_profile&name=",
    "?action=remove_device&device_id=..%2Fsources", "?action=invite&name=A&days=365", "?action=remote_access", "?action=rename_device&device_id=ger-1&name=a%E2%80%AEb"]) {
    assert.equal(preparedAction(`#/confirm${bad}`), null, bad);
  }
});

test("fields that do not belong to the action are not taken over", () => {
  assert.deepEqual(preparedAction("#/confirm?action=create_profile&name=Kids&pin=1234&standard=true"), { action: "create_profile", name: "Kids" });
});

test("the sentence names the device as the server knows it", async () => {
  const { v } = connection({ items: [{ id: "ger-3", name: "Living Room" }] });
  const a = preparedAction("#/confirm?action=remove_device&device_id=ger-3&name=Old%20phone");
  assert.match(preparedText(a, await preparedDevice(v, a)), /Living Room/);
  assert.equal(await preparedDevice(v, { device_id: "ger-9" }), null);
});

test("requests", async () => {
  const { v, calls } = connection({ invitation: { id: "inv-1" }, link: "https://l", code: "ABCD" });
  for (const q of ["action=add_source&path=/srv/films", "action=create_profile&name=Kids&fsk=6", "action=rename_device&device_id=ger-3&name=TV",
    "action=remove_device&device_id=ger-3", "action=remote_access&enabled=false"]) assert.equal(await runPrepared(v, preparedAction(`#/confirm?${q}`)), null);
  assert.deepEqual(await runPrepared(v, preparedAction("#/confirm?action=invite&name=Anna&days=1")), { link: "https://l", code: "ABCD" });
  assert.deepEqual(calls, [
    ["POST", "/api/v2/sources", { path: "/srv/films" }], ["POST", "/api/v2/profiles", { name: "Kids", fsk: 6 }],
    ["PATCH", "/api/v2/devices/ger-3", { name: "TV" }], ["DELETE", "/api/v2/devices/ger-3", undefined],
    ["PATCH", "/api/v2/away", { enabled: false }], ["POST", "/api/v2/invitations", { name: "Anna", valid_days: 1 }]]);
});
