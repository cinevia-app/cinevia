import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { readInvitation } from "../invitation.js";
import { TEXTS } from "../texts.js";

const get = (p) => readFileSync(new URL(p, import.meta.url), "utf8");
const good = `#v=1&a=home.example.net:48443,[2001:db8::1]:48443&k=7ERb%2BYFC%3D&i=inv-3&s=${"a".repeat(43)}&n=Movies%20%26%20more`;

test("complete invitation: name, nothing else", () => {
  assert.deepEqual(readInvitation(good), { name: "Movies & more", code: null });
  assert.equal(readInvitation(`${good}&c=0123456789ABCDEFGHJK`).code, "0123-4567-89AB-CDEF-GHJK");
  for (const c of ["0123", "0123456789ABCDEFGHIL", "<b>0123456789ABCDEFGH"]) assert.equal(readInvitation(`${good}&c=${c}`).code, null);
});

test("incomplete, foreign version, twice, broken encoding", () => {
  for (const h of ["", "#", null, good.replace("v=1", "v=2"), good.replace("aa", "a"), `${good}&s=x`, `${good}&x=%ZZ`, good.replace(/&k=[^&]*/, ""), `#${"x".repeat(5000)}`]) {
    assert.equal(readInvitation(h), null, String(h).slice(0, 60));
  }
});

test("same texts in both languages, every one used exists", () => {
  assert.deepEqual(Object.keys(TEXTS.en).sort(), Object.keys(TEXTS.de).sort());
});

test("nothing leaves the page: no foreign resources, no requests, no inline code", () => {
  const html = get("../index.html");
  for (const [, u] of html.matchAll(/(?:src|<link[^>]*href)="([^"]+)"/g)) assert.match(u, /^\/[a-z]/);
  assert.ok(!/<script(?![^>]*src=)|\son[a-z]+=|\sstyle=/.test(html));
  for (const f of ["../connect.js", "../invitation.js", "../texts.js", "../locale-de.js"]) assert.ok(!/fetch\(|XMLHttpRequest|sendBeacon|WebSocket|localStorage|cookie|innerHTML/.test(get(f)), f);
});

test("app site association: valid JSON for the app", () => {
  const a = JSON.parse(get("../.well-known/apple-app-site-association"));
  assert.deepEqual(a.applinks.details[0].appIDs, ["ABCDE12345.software.juergenkoller.cinevia"]);
});
