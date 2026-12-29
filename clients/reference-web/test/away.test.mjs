// Access from the internet: node --test test/away.test.mjs
import { test } from "node:test";
import assert from "node:assert/strict";
import { Connection } from "../core/connection.js";
import { awayAddresses, awayAddressText, awayInfo, awayResult, awayRouter, changeAway, checkAway } from "../core/away.js";
import { setLanguage } from "../core/language.js";

function connection(status, body) {
  const calls = [];
  const f = async (url, init = {}) => {
    calls.push([init.method ?? "GET", new URL(url).pathname]);
    return new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });
  };
  return { v: new Connection({ base: "https://x", token: "mh1_t", fetch: f }), calls };
}

test("info: null when it cannot be switched, not allowed or unknown to the server", async () => {
  assert.equal(await awayInfo(connection(200, { addresses: [] }).v), null);
  assert.equal(await awayInfo(connection(403, { code: "permission_missing" }).v), null);
  assert.equal(await awayInfo(connection(404, { code: "not_found" }).v), null);
  assert.equal((await awayInfo(connection(200, { addresses: [], suggested_port: 48443 }).v)).suggested_port, 48443);
  const { v, calls } = connection(200, { port: 48443, addresses: [] });
  assert.equal((await awayInfo(v)).port, 48443);
  assert.deepEqual(calls, [["GET", "/api/v2/away"]]);   // looking never starts a check
});

test("check: one POST", async () => {
  const { v, calls } = connection(200, { status: "reachable", port: 48443, address: "203.0.113.7" });
  assert.equal((await checkAway(v)).status, "reachable");
  assert.deepEqual(calls, [["POST", "/api/v2/away/check"]]);
});

test("every result has a complete sentence in both languages", () => {
  const info = { port: 48443, addresses: ["home.example:443"] };
  for (const l of ["en", "de"]) {
    setLanguage(l);
    for (const status of ["reachable", "other_address", "other_device", "closed", "too_many", "unavailable", "something_new"]) {
      for (const i of [info, { port: 48443, addresses: [] }]) {
        const r = awayResult({ status, address: "203.0.113.7", port: 443 }, i);
        assert.equal(r.good, status === "reachable");
        assert.ok(r.text.length > 20 && !/\{(?!code:)/.test(r.text) && !r.text.startsWith("away."), r.text);
      }
    }
  }
  setLanguage("en");
  assert.match(awayResult({ status: "other_address", address: "203.0.113.7", port: 443 }, { port: 48443, addresses: [] }).text, /Only the address is missing/);
  assert.match(awayResult({ status: "reachable", address: "2001:db8::7", port: 443 }, info).text, /\[2001:db8::7\]/);
});

test("the address seen from outside is offered only if the router lets it through", () => {
  const info = { port: 48443, addresses: [] };
  assert.equal(awayResult({ status: "other_address", address: "203.0.113.7", port: 443 }, info).use, "203.0.113.7:443");
  assert.equal(awayResult({ status: "other_address", address: "2001:db8::7", port: 48443 }, info).use, "[2001:db8::7]:48443");
  for (const status of ["reachable", "closed", "other_device", "unavailable"]) assert.equal(awayResult({ status, address: "203.0.113.7", port: 443 }, info).use, null);
});

test("change: only the named fields", async () => {
  const { v, calls } = connection(200, { port: 48443, addresses: [] });
  assert.equal((await changeAway(v, { enabled: true })).port, 48443);
  assert.deepEqual(calls, [["PATCH", "/api/v2/away"]]);
});

test("addresses: pasted web addresses, several, back into the field without the server's own port", () => {
  assert.deepEqual(awayAddresses(" https://home.example.org:443/web/#x , 203.0.113.7\n"), ["home.example.org:443", "203.0.113.7"]);
  assert.deepEqual(awayAddresses("  "), []);
  assert.equal(awayAddressText({ port: 48443, addresses: ["home.example.org:48443", "203.0.113.7:443", "[2001:db8::1]:48443"] }), "home.example.org, 203.0.113.7:443, [2001:db8::1]");
});

test("router: names computer and both ports", () => {
  setLanguage("en");
  assert.match(awayRouter({ port: 48443, local_address: "192.168.1.20" }, "8443"), /48443 to 192\.168\.1\.20, port 48443.*8443/);
  assert.match(awayRouter({ port: 48443 }, "8443"), /to the computer this server runs on/);
});
