// Kopplung anderer Geraete und Einmal-Link (Server-Sitzung 86): node --test test/kopplung.test.mjs
import { test } from "node:test";
import assert from "node:assert/strict";
import { Verbindung, ProtokollFehler } from "../kern/verbindung.js";
import { istKopplungsAdresse, einmalLinkToken, einmalLinkTauschen, kopplungFreigeben, kannFreigeben } from "../kern/einrichtung.js";

function attrappe(regeln) {
  const aufrufe = [];
  const f = async (url, init = {}) => {
    aufrufe.push({ url, ...init });
    const r = regeln.find(([m, re]) => m === (init.method || "GET") && re.test(url));
    if (!r) return new Response(JSON.stringify({ code: "nicht_gefunden", status: 404 }), { status: 404, headers: { "content-type": "application/problem+json" } });
    const [, , status, koerper] = r;
    return new Response(koerper === null ? null : JSON.stringify(koerper), {
      status, headers: { "content-type": status >= 400 ? "application/problem+json" : "application/json" },
    });
  };
  return { f, aufrufe };
}

test("Adressen der Kopplungsseite: #/kopplung (App) und die kurzen Formen", () => {
  for (const h of ["#/kopplung", "#kopplung", "#/koppeln", "#koppeln"]) assert.equal(istKopplungsAdresse(h), true, h);
  for (const h of ["", "#/", "#/einrichtung", "#/kopplung/x", null]) assert.equal(istKopplungsAdresse(h), false, String(h));
});

test("Einmal-Link: nur #/anmelden/mh1_… mit genug Zeichen", () => {
  assert.equal(einmalLinkToken("#/anmelden/mh1_testEinmalLink0001-qNmKAaDR"), "mh1_testEinmalLink0001-qNmKAaDR");
  assert.equal(einmalLinkToken("#/anmelden/mh1_kurz"), null);
  assert.equal(einmalLinkToken("#/anmelden/xyz_testEinmalLink0001"), null);
  assert.equal(einmalLinkToken("#/anmelden/mh1_testEinmalLink0001<script>"), null);
  assert.equal(einmalLinkToken("#/kopplung"), null);
});

test("Einmal-Link tauschen: neues Token mit denselben Rechten, das Link-Token wird widerrufen", async () => {
  const { f, aufrufe } = attrappe([
    ["GET", /\/ich$/, 200, { token_id: "tok-7", name: "Einmal-Link (web-link)", rechte: ["lesen", "verwalten"] }],
    ["POST", /\/tokens$/, 201, { id: "tok-8", name: "Browser", rechte: ["lesen", "verwalten"], angelegt_am: "2026-12-16T10:00:00Z", token: "mh1_neu" }],
    ["DELETE", /\/tokens\/tok-7$/, 204, null],
  ]);
  const v = new Verbindung({ basis: "https://x", token: "mh1_link", fetch: f });
  const r = await einmalLinkTauschen(v, "Browser (Safari, Einmal-Link)");
  assert.deepEqual(r, { token: "mh1_neu", tokenId: "tok-8", rechte: ["lesen", "verwalten"] });
  assert.equal(JSON.parse(aufrufe[1].body).name, "Browser (Safari, Einmal-Link)");
  assert.deepEqual(JSON.parse(aufrufe[1].body).rechte, ["lesen", "verwalten"]);
  assert.equal(aufrufe[1].headers.Authorization, "Bearer mh1_link");
  // widerrufen mit dem neuen Token
  assert.equal(aufrufe[2].method, "DELETE");
  assert.equal(aufrufe[2].headers.Authorization, "Bearer mh1_neu");
  assert.equal(v.token, "mh1_neu");
});

test("Einmal-Link abgelaufen oder benutzt: 401 kommt als ProtokollFehler", async () => {
  const { f } = attrappe([["GET", /\/ich$/, 401, { code: "nicht_angemeldet", status: 401 }]]);
  const v = new Verbindung({ basis: "https://x", token: "mh1_alt", fetch: f });
  await assert.rejects(einmalLinkTauschen(v, "B"), (e) => e instanceof ProtokollFehler && e.status === 401);
});

test("Freigeben: POST /pairing/{id}/freigeben, nur wenn der Server pairing_freigabe meldet", async () => {
  const { f, aufrufe } = attrappe([["POST", /\/pairing\/pair-1\/freigeben$/, 200, { id: "pair-1", freigegeben: true, code: "123456" }]]);
  const v = new Verbindung({ basis: "https://x", token: "mh1_t", fetch: f });
  assert.equal((await kopplungFreigeben(v, "pair-1")).freigegeben, true);
  assert.equal(aufrufe[0].method, "POST");
  assert.equal(kannFreigeben({ erweiterungen: ["pairing_wartend", "pairing_freigabe"] }), true);
  assert.equal(kannFreigeben({ erweiterungen: ["pairing_wartend"] }), false);
  assert.equal(kannFreigeben(null), false);
});
