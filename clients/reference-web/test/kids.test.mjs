// Kids area from the browser: node --test test/kids.test.mjs
import { test } from "node:test";
import assert from "node:assert/strict";
import { Connection } from "../core/connection.js";
import { needsParentPin, setParentPin, switchKidsOff } from "../core/kids.js";
import { setLanguage } from "../core/language.js";

setLanguage("en");

test("new PIN and switching off; a wrong PIN is an error before sending", async () => {
  const calls = [];
  const f = async (url, init = {}) => {
    calls.push([init.method, new URL(url).pathname, JSON.parse(init.body)]);
    return new Response(JSON.stringify({ enabled: true }), { status: 200, headers: { "content-type": "application/json" } });
  };
  const v = new Connection({ base: "https://x", token: "mh1_t", fetch: f });
  await setParentPin(v, " 4711 ");
  await switchKidsOff(v);
  assert.deepEqual(calls, [["PATCH", "/api/v2/kids", { pin: "4711" }], ["PATCH", "/api/v2/kids", { enabled: false }]]);
  for (const p of ["", "123", "123456789", "12a4"]) await assert.rejects(setParentPin(v, p), /4 to 8/);
  assert.equal(calls.length, 2);
});

test("parent PIN only out of a child profile", () => {
  const all = [{ id: "a", pin_set: false }, { id: "b", pin_set: true }, { id: "m", child: true }, { id: "n", child: true }];
  const need = (from, to) => needsParentPin(all, from, all.find((p) => p.id === to));
  assert.deepEqual([need("m", "a"), need("m", "n"), need("m", "b"), need("m", "m"), need("a", "m"), need("a", "b")], [true, true, false, false, false, false]);
});
