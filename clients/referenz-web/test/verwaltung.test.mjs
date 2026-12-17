// Verwaltung (Server-Sitzung 25): node --test test/*.test.mjs (Node 20+, keine Pakete)
import { test } from "node:test";
import assert from "node:assert/strict";
import { setzeSprache } from "../kern/sprache.js";
setzeSprache("de");   // die Erwartungen hier sind deutsch; Englisch in test/sprache.test.mjs
import { readFileSync } from "node:fs";

import { Verbindung, ProtokollFehler } from "../kern/verbindung.js";
import {
  auftraegeSeite, auftraegeUebersicht, einreihen, einreihungZeilen, wiederholbar, auftragWiederholen, auftragAbbrechen,
  uebersichtZeilen, auftragZeile, einstellungenLesen, einstellungenAendern, einstellungsWerte, einstellungsAenderung,
  einstellungsFormular, quellen, quelle, aufraeumen, verwaistZeile, linkZeile, aufraeumenZeilen, serverStand, serverZeilen,
  ausgelastet, bytesText, dauerKurz, zeitpunktText, scannen, auftragLesen, offen, quelleInhalt, inhaltZeile, quelleBefunde, befundZeile, befundeKopf,
  aktualisierungLesen, aktualisierungPruefen, aktualisierungEinspielen, aktualisierungZeilen, einspielbar, sicherungZeile,
  kanalZertifikatLesen, kanalVertrauenSetzen, kanalVertrauenEntfernen, kanalVertrauenAngebot, kanalZertifikatZeilen, kanalVertrauenText, fingerabdruckGruppen,
  naechsterSchritt, erkannteSpur, erkannteDatei, erkennbareSpuren, darfErkennen, eigeneRechte, untertitelErkennen, spurText, werkzeugFuer,
} from "../kern/verwaltung.js";

function attrappe(regeln) {
  const aufrufe = [];
  const f = async (url, init = {}) => {
    aufrufe.push({ url, ...init });
    const r = regeln.find(([m, re]) => m === (init.method || "GET") && re.test(url));
    if (!r) return new Response(JSON.stringify({ code: "nicht_gefunden" }), { status: 404, headers: { "content-type": "application/problem+json" } });
    const [, , status, koerper, kopf = {}] = r;
    return new Response(koerper === null ? null : JSON.stringify(koerper), {
      status, headers: { "content-type": status >= 400 ? "application/problem+json" : "application/json", ...kopf },
    });
  };
  return { f, aufrufe };
}
const jetzt = new Date("2026-11-10T12:00:00Z");

test("Auftraege: Seite mit Status und nach, Uebersicht", async () => {
  const { f, aufrufe } = attrappe([
    ["GET", /\/auftraege\/uebersicht$/, 200, { anzahl: { wartet: 2 }, meldung: "2 warten (3 h Film), 1 laufen, 0 fertig", meldung_code: "auftraege_uebersicht",
      meldung_werte: { wartet: 2, stunden: 3, laeuft: 1, fertig: 0 }, laeuft_seit: "2026-11-10T11:00:00Z", naechster_fertig: "2026-11-10T12:30:00Z",
      naechster_start: "2026-11-10T22:00:00Z", wartet_auf: "nachtfenster", nachtfenster: "23:00-06:30", nachtfenster_offen: false,
      heute_begonnen: 1, je_tag: 3, belegt: 26785162342, belegt_video: 2e10, frei: [{ quelle_id: "qu-a", frei: 1.5e12 }] }],
    ["GET", /\/auftraege/, 200, { eintraege: [{ id: "auf-9", status: "fehler" }], weiter: "s50" }],
  ]);
  const v = new Verbindung({ token: "t", fetch: f });
  const s = await auftraegeSeite(v, { status: "fehler", nach: "s0", limit: 20 });
  assert.equal(aufrufe[0].url, "/api/v1/auftraege?status=fehler&nach=s0&limit=20");
  assert.deepEqual(s, { eintraege: [{ id: "auf-9", status: "fehler" }], weiter: "s50" });
  const u = await auftraegeUebersicht(v);
  const z = Object.fromEntries(uebersichtZeilen(u, { sprache: "de", jetzt }));
  assert.equal(z.Stand, "2 warten (3 h Film), 1 laufen, 0 fertig");
  assert.match(z["Läuft seit"], /\(vor 1 h 00 min\)$/);
  assert.match(z["Nächster fertig"], /\(in 30 min\)$/);
  assert.match(z["Nächster Start"], /in 10 h 00 min\), wartet auf das Nachtfenster$/);
  assert.equal(z.Nachtfenster, "23:00-06:30 (zu)");
  assert.equal(z["Heute begonnen"], "1 von 3");
  assert.equal(z.Belegt, "26,8 GB (davon Video 20,0 GB)");
  assert.equal(z["Frei auf qu-a"], "1,50 TB");
  // Englisch ueber meldung_code
  const en = Object.fromEntries(uebersichtZeilen(u, { sprache: "en", jetzt }));
  assert.notEqual(en.Stand, z.Stand);
  assert.match(en.Stand, /2/);
  assert.deepEqual(uebersichtZeilen(null), []);
  // Begleitton (Auftrag Server 70)
  const bz = Object.fromEntries(uebersichtZeilen({ ...u, begleitton: { mit: 3, betroffen: 40, ungueltig: 1, wartet: 0, laeuft: 1, fehler: 0, automatisch: true, angehalten: "wiedergabe" } }, { sprache: "de", jetzt }));
  assert.equal(bz.Begleitton, "3 von 40 Fassungen haben Begleitton, einer wird gerade erstellt, 1 passen nicht mehr zum Original, angehalten während der Wiedergabe");
  assert.equal(Object.fromEntries(uebersichtZeilen({ ...u, begleitton: { mit: 0, betroffen: 0, automatisch: false, angehalten: "aus" } })).Begleitton, undefined);
  // Umwandler ohne ffmpeg (Server-Sitzung 33)
  const mit = Object.fromEntries(uebersichtZeilen({ ...u, umwandler: [
    { name: "Pi", umwandler: { name: "umwandler", version: "0.3.0" }, zuletzt: "2026-11-10T20:00:00Z", arten: [], fehlt: ["ffmpeg"] },
    { name: "Mac", zuletzt: "2026-11-10T20:00:00Z", arten: ["glaetten", "ton_umwandeln"] }] }, { sprache: "de", jetzt }));
  assert.match(mit["Umwandler Pi (0.3.0)"], /^ffmpeg fehlt, wandelt nichts um .*; zuletzt /);
  assert.match(mit["Umwandler Mac"], /^bereit für glaetten, ton_umwandeln; zuletzt /);
});

test("Auftraege: Zeile, Wiederholen und Abbrechen", async () => {
  assert.equal(wiederholbar({ status: "fehler" }), true);
  assert.equal(wiederholbar({ status: "abgebrochen" }), true);
  assert.equal(wiederholbar({ status: "laeuft" }), false);
  const l = auftragZeile({ id: "auf-1", art: "video_umwandeln", titel_id: "tit-2", status: "laeuft", fortschritt: 0.42, restzeit: 600, begonnen_am: "2026-11-10T11:50:00Z" }, { jetzt });
  assert.equal(l.was, "video_umwandeln · tit-2");
  assert.match(l.stand, /^42 %, noch 10 min, seit .*\(vor 10 min\)$/);
  assert.equal(auftragZeile({ id: "a", art: "scan", status: "wartet", platz: 3 }).stand, "Platz 3");
  const f1 = auftragZeile({ id: "a", art: "scan", status: "fehler", meldung: "Datei fehlt", meldung_code: "datei_fehlt", meldung_werte: { datei_id: "dat-1" } }, { sprache: "en" });
  assert.match(f1.meldung, /dat-1 is missing/);

  const { f, aufrufe } = attrappe([
    ["POST", /\/auftraege\/auf-1\/wiederholen$/, 201, { id: "auf-7", status: "wartet" }],
    ["POST", /\/auftraege\/auf-2\/wiederholen$/, 200, { id: "auf-5", status: "laeuft" }],
    ["POST", /\/auftraege\/auf-3\/wiederholen$/, 409, { code: "konflikt", detail_code: "auftrag_nicht_wiederholbar", detail_werte: { auftrag_id: "auf-3", status: "fertig" } }],
    ["DELETE", /\/auftraege\/auf-4$/, 200, { id: "auf-4", status: "abgebrochen" }],
  ]);
  const v = new Verbindung({ token: "t", fetch: f });
  assert.deepEqual(await auftragWiederholen(v, "auf-1"), { auftrag: { id: "auf-7", status: "wartet" }, neu: true });
  assert.deepEqual(await auftragWiederholen(v, "auf-2"), { auftrag: { id: "auf-5", status: "laeuft" }, neu: false });
  await assert.rejects(auftragWiederholen(v, "auf-3"), (e) => e instanceof ProtokollFehler && e.status === 409 && e.detailCode === "auftrag_nicht_wiederholbar");
  assert.equal((await auftragAbbrechen(v, "auf-4")).status, "abgebrochen");
  assert.equal(aufrufe[3].method, "DELETE");
});

test("Einreihen: Vorschau mit probe=1, dann anlegen; Gruende de/en", async () => {
  const probe = { probe: true, moeglich: 3, neu: 2, uebrig: 1, filme: 1, folgen: 1, dauer: 9000,
    titel: [{ titel_id: "tit-1", titel: "Alpha", jahr: 2001, dauer: 6000 }, { titel_id: "tit-2", titel: "Serie", staffel: 1, folge: 2, dauer: 3000 }],
    abgelehnt: [], uebersprungen: [{ titel_id: "tit-9", grund: "Titel tit-9 hat schon eine umgewandelte Fassung.", grund_code: "schon_umgewandelt", grund_werte: { titel_id: "tit-9" } },
      { pfad: "X.iso", grund: "Abbild fehlt, nur die Sidecar ist da (verschoben oder geloescht)", grund_code: "uebersprungen_abbild_fehlt" }],
    meldung: "2 wuerden angelegt", meldung_code: "einreihung_probe", meldung_werte: { neu: 2, filme: 1, folgen: 1, stunden: 2.5, uebrig: 1 } };
  const { f, aufrufe } = attrappe([
    ["POST", /\/auftraege\/einreihen\?probe=1$/, 200, probe],
    ["POST", /\/auftraege\/einreihen$/, 201, { ...probe, probe: false, titel: probe.titel.map((t, i) => ({ ...t, auftrag_id: `auf-${i + 10}`, platz: i + 1 })) }],
  ]);
  const v = new Verbindung({ token: "t", fetch: f });
  const p = await einreihen(v, { grenze: 2, probe: true, vorschaubilder: true });
  assert.equal(aufrufe[0].url, "/api/v1/auftraege/einreihen?probe=1");
  assert.deepEqual(JSON.parse(aufrufe[0].body), { grenze: 2, vorschaubilder: true });
  const z = einreihungZeilen(p, { sprache: "de" });
  assert.equal(z.kopf, "2 wuerden angelegt");
  assert.deepEqual(z.titel, ["Alpha · 2001 · 1 h 40 min", "Serie · S01E02 · 50 min"]);
  assert.equal(z.gruende[0], "tit-9: Titel tit-9 hat schon eine umgewandelte Fassung.");
  assert.match(einreihungZeilen(p, { sprache: "en" }).gruende[1], /^X\.iso: /);
  assert.notEqual(einreihungZeilen(p, { sprache: "en" }).gruende[1], z.gruende[1]);
  const r = await einreihen(v, { grenze: 2 });
  assert.equal(aufrufe[1].url, "/api/v1/auftraege/einreihen");
  assert.deepEqual(JSON.parse(aufrufe[1].body), { grenze: 2 });
  assert.equal(einreihungZeilen(r).titel[1], "Serie · S01E02 · 50 min · auf-11 · Platz 2");
});

test("Einstellungen: Formular, Pruefung, nur Geaendertes, alter Name", async () => {
  const bisher = { umwandlung_nachtfenster: "23:00-06:30", umwandlung_reihenfolge: "weiterschauen", umwandlung_gleichzeitig: 1,
    umwandlung_je_tag: 3, umwandlungen_je_tag: 3, herkunft: { umwandlung_nachtfenster: "api" }, nachtfenster_offen: false };
  assert.deepEqual(einstellungsFormular(bisher), { umwandlung_nachtfenster: "23:00-06:30", umwandlung_reihenfolge: "weiterschauen",
    umwandlung_gleichzeitig: "1", umwandlung_je_tag: "3", sicherung_taeglich: "", untertitel_automatisch: "an", untertitel_je_tag: "",
    sicherung_ordner: "", sicherung_behalten: "", begleitton_automatisch: "aus" });
  // Begleitton-Schlange (Auftrag Server 70): nur an Server, die das Feld nennen
  assert.deepEqual(einstellungsAenderung(bisher, { begleitton_automatisch: true }), {});
  assert.deepEqual(einstellungsAenderung({ ...bisher, begleitton_automatisch: false }, { begleitton_automatisch: true }), { begleitton_automatisch: true });
  // Server vor rc.1 (nur der alte Name)
  assert.equal(einstellungsFormular({ umwandlungen_je_tag: 4 }).umwandlung_je_tag, "4");
  assert.equal(einstellungsFormular({}).umwandlung_reihenfolge, "weiterschauen");

  const gut = einstellungsWerte({ ...einstellungsFormular(bisher), umwandlung_gleichzeitig: "", sicherung_taeglich: "03:30" });
  assert.deepEqual(gut.fehler, {});
  assert.deepEqual(einstellungsAenderung(bisher, gut.werte), { umwandlung_gleichzeitig: null, sicherung_taeglich: "03:30" });
  assert.deepEqual(einstellungsAenderung(bisher, einstellungsWerte(einstellungsFormular(bisher)).werte), {});
  assert.deepEqual(einstellungsAenderung({ umwandlungen_je_tag: 3, umwandlung_reihenfolge: "angelegt" }, { umwandlung_je_tag: 3 }), {});

  const schlecht = einstellungsWerte({ umwandlung_nachtfenster: "23-6", umwandlung_reihenfolge: "zufall", umwandlung_gleichzeitig: "17",
    umwandlung_je_tag: "2.5", sicherung_taeglich: "24:00" });
  assert.deepEqual(Object.keys(schlecht.fehler).sort(), ["sicherung_taeglich", "umwandlung_gleichzeitig", "umwandlung_je_tag", "umwandlung_nachtfenster", "umwandlung_reihenfolge"]);
  assert.deepEqual(schlecht.werte, {});

  const { f, aufrufe } = attrappe([
    ["GET", /\/einstellungen$/, 200, bisher],
    ["PATCH", /\/einstellungen$/, 200, { ...bisher, umwandlung_gleichzeitig: undefined }],
  ]);
  const v = new Verbindung({ token: "t", fetch: f });
  assert.equal((await einstellungenLesen(v)).umwandlung_je_tag, 3);
  await einstellungenAendern(v, { umwandlung_gleichzeitig: null });
  assert.equal(aufrufe[1].method, "PATCH");
  assert.deepEqual(JSON.parse(aufrufe[1].body), { umwandlung_gleichzeitig: null });
  // 403 nennt das fehlende Recht
  const ohne = attrappe([["GET", /\/einstellungen$/, 403, { code: "keine_berechtigung", detail_code: "recht_noetig", detail_werte: { recht: "verwalten" } }]]);
  await assert.rejects(einstellungenLesen(new Verbindung({ token: "t", fetch: ohne.f })), (e) => e.status === 403 && e.detailWerte.recht === "verwalten");
});

test("Quellen: Liste, verwaiste Sidecars, Aufraeumen mit Vorschau", async () => {
  const sidecar = { pfad: "Epsilon (2005).iso", art: "iso", groesse: 7834583040, fehlt_seit: "2026-11-10T10:00:00Z",
    titel: [{ id: "tit-4", titel: "Epsilon", jahr: 2005, im_katalog: true, haengt: ["fortschritt", "merkliste"] }, { id: "tit-x", titel: "Weg", im_katalog: false }] };
  const probe = { probe: true, quelle_id: "qu-a", ziel: ".verwaist", verschoben: ["B.iso"], titel_entfernt: ["tit-5"],
    bleibt: [{ pfad: "Epsilon (2005).iso", titel_ids: ["tit-4"], grund: "Bleibt: an tit-4 haengt fortschritt", grund_code: "aufraeumen_haengt", grund_werte: { titel_ids: ["tit-4"], haengt: ["fortschritt"] } }],
    meldung: "1 verwaiste Sidecars kaemen nach .verwaist, 1 Titel fielen weg, 1 blieben", meldung_code: "aufraeumen_probe",
    meldung_werte: { verschoben: 1, ziel: ".verwaist", titel: 1, bleibt: 1 } };
  const { f, aufrufe } = attrappe([
    ["GET", /\/quellen$/, 200, { eintraege: [{ id: "qu-a", name: "A", art: "lokal", erreichbar: true, dateien: 3 }] }],
    ["GET", /\/quellen\/qu-a$/, 200, { id: "qu-a", name: "A", art: "lokal", erreichbar: true, verwaiste_sidecars: [sidecar] }],
    ["POST", /\/quellen\/qu-a\/aufraeumen\?probe=1$/, 200, probe],
    ["POST", /\/quellen\/qu-a\/aufraeumen$/, 200, { ...probe, probe: false, fehler: ["C.iso"] }],
  ]);
  const v = new Verbindung({ token: "t", fetch: f });
  assert.equal((await quellen(v))[0].dateien, 3);
  const q = await quelle(v, "qu-a");
  const z = verwaistZeile(q.verwaiste_sidecars[0], { jetzt });
  assert.equal(z.groesse, "7,8 GB");
  assert.match(z.seit, /\(vor 2 h 00 min\)$/);
  assert.deepEqual(z.titel, ["Epsilon · 2005 · tit-4 · hängt an fortschritt und merkliste", "Weg · nicht im Katalog"]);
  const p = await aufraeumen(v, "qu-a", { probe: true });
  assert.equal(aufrufe[2].url, "/api/v1/quellen/qu-a/aufraeumen?probe=1");
  assert.equal(aufrufe[2].method, "POST");
  assert.deepEqual(aufraeumenZeilen(p, { sprache: "de" }), [probe.meldung, "Epsilon (2005).iso: Bleibt: an tit-4 haengt fortschritt"]);
  const en = aufraeumenZeilen(p, { sprache: "en" });
  assert.notEqual(en[0], probe.meldung);
  const r = await aufraeumen(v, "qu-a");
  assert.equal(aufrufe[3].url, "/api/v1/quellen/qu-a/aufraeumen");
  assert.equal(aufraeumenZeilen(r).at(-1), "nicht verschoben: C.iso");
});

test("Server: Auskunft, Gesundheit, Last", async () => {
  const { f, aufrufe } = attrappe([
    ["GET", /\/server$/, 200, { name: "Pi", protokoll_version: "1.0.0-rc.1", protokoll_versionen: ["1.0.0-rc.1"], software: { name: "filmhort-server", version: "0.2.0" },
      erweiterungen: ["hls_remux", "mcp"], last: { loadavg: [4.5, 2, 1], kerne: 4, iowait_prozent: 3.25, katalog_ms: 3, stream_laeuft: true } }],
    ["GET", /\/gesundheit$/, 200, { status: "ok", version: "0.2.0", laufzeit_sekunden: 93784, katalog_bereit: true }],
  ]);
  const s = await serverStand(new Verbindung({ token: "t", fetch: f }));
  assert.ok(aufrufe.every((a) => a.headers.Authorization === undefined), "ohne Token");
  const z = Object.fromEntries(serverZeilen(s));
  assert.equal(z.Software, "filmhort-server 0.2.0");
  assert.equal(z.Protokoll, "1.0.0-rc.1");
  assert.equal(z.Gesundheit, "ok, Katalog bereit");
  assert.equal(z["Läuft seit"], "1 d 2 h");
  assert.equal(z["Last (1/5/15 min)"], "4,50 / 2,00 / 1,00 bei 4 Kernen");
  assert.equal(z["Warten auf E/A"], "3,3 %");
  assert.equal(z.Stream, "läuft (Einlesen gedrosselt)");
  assert.equal(ausgelastet(s.auskunft.last), true);
  assert.equal(ausgelastet({ loadavg: [1, 1, 1], kerne: 4 }), false);
  assert.equal(ausgelastet(undefined), false);
  assert.deepEqual(serverZeilen({ gesundheit: { status: "ok", laufzeit_sekunden: 5, katalog_bereit: false } }),
    [["Gesundheit", "ok, liest den Katalog noch ein"], ["Läuft seit", "5 s"]]);
  // Selbstschutz: Gruende lesbar, unbekannte als Code
  const e = Object.fromEntries(serverZeilen({ gesundheit: { status: "eingeschraenkt", laufzeit_sekunden: 5, katalog_bereit: true,
    gruende: ["platz_knapp", "neu_von_morgen"] } }));
  assert.equal(e.Gesundheit, "eingeschraenkt, Katalog bereit");
  assert.equal(e["Eingeschränkt"], "Platz knapp im Datenordner: liest nicht ein, nimmt keine Ergebnisse an; neu_von_morgen");
});

test("Texte: Bytes, Dauer, Zeitpunkt", () => {
  assert.equal(bytesText(512000), "512 kB");
  assert.equal(bytesText(2.5e6), "2,5 MB");
  assert.equal(bytesText(undefined), "–");
  assert.equal(dauerKurz(59), "59 s");
  assert.equal(dauerKurz(3725), "1 h 02 min");
  assert.equal(dauerKurz(NaN), "–");
  assert.match(zeitpunktText("2026-11-10T12:00:10Z", jetzt), /\(jetzt\)$/);
  assert.equal(zeitpunktText("kaputt", jetzt), "kaputt");
});

test("Oberflaeche: jede ID aus app.js steht in index.html, nur textContent", () => {
  const app = readFileSync(new URL("../app.js", import.meta.url), "utf8");
  const html = readFileSync(new URL("../index.html", import.meta.url), "utf8");
  const ids = new Set([...app.matchAll(/\$\("([a-z0-9-]+)"\)/g)].map((m) => m[1]));
  for (const k of EINSTELLUNGSFELDER) ids.add(`e-${k}`);
  const fehlen = [...ids].filter((id) => !html.includes(`id="${id}"`));
  assert.deepEqual(fehlen, []);
  assert.ok(!/\.innerHTML\s*=|insertAdjacentHTML|outerHTML\s*=/.test(app), "kein innerHTML");
  for (const route of ["#/auftraege", "#/einstellungen", "#/quellen", "#/server"]) assert.ok(html.includes(`href="${route}"`), route);
});

test("Quellen: scannen, Auftrag verfolgen, 409, Inhalt mit Filtern und Zeilen", async () => {
  const { f, aufrufe } = attrappe([
    ["POST", /\/quellen\/qu-a\/scannen$/, 202, { id: "auf-7", art: "scan", status: "wartet", quelle_id: "qu-a" }, { location: "/api/v1/auftraege/auf-7" }],
    ["POST", /\/quellen\/qu-b\/scannen$/, 409, { code: "scan_laeuft", status: 409, auftrag_id: "auf-3", detail_code: "scan_laeuft_schon" }],
    ["GET", /\/auftraege\/auf-7$/, 200, { id: "auf-7", art: "scan", status: "fertig", meldung: "3 Dateien gelesen" }],
    ["GET", /\/quellen\/qu-a\/inhalt/, 200, { eintraege: [
      { pfad: "a.mkv", groesse: 2e9, geaendert_am: "2026-11-10T10:00:00Z", medienart: "video", datei_ids: ["dat-1"], sidecar: "vorhanden", sha256: "ab".repeat(32) },
      { pfad: "b.iso.mediathek.json", groesse: 3000, geaendert_am: "2026-11-10T10:00:00Z", medienart: "sonstige", datei_ids: ["dat-2"], sidecar: "verwaist", verfuegbar_grund: "abbild_fehlt" },
      { pfad: "c.mkv", groesse: 5e6, geaendert_am: "2026-11-10T10:00:00Z", medienart: "video", sidecar: "fehlt" },
    ], weiter: "s100" }],
  ]);
  const v = new Verbindung({ token: "t", fetch: f });
  const a = await scannen(v, "qu-a", { pfad: "Serien" });
  assert.equal(a.id, "auf-7");
  assert.equal(aufrufe[0].method, "POST");
  assert.deepEqual(JSON.parse(aufrufe[0].body), { pfad: "Serien" });
  assert.ok(offen(a));
  await scannen(v, "qu-a", { pruefsummen: true });
  assert.deepEqual(JSON.parse(aufrufe[1].body), { pruefsummen: true });
  const fertig = await auftragLesen(v, "auf-7");
  assert.ok(!offen(fertig));
  await assert.rejects(scannen(v, "qu-b"), (e) => e instanceof ProtokollFehler && e.status === 409 && e.auftragId === "auf-3");
  const l = await quelleInhalt(v, "qu-a", { sidecar: "verwaist", nach: "s0", limit: 50 });
  assert.equal(aufrufe.at(-1).url, "/api/v1/quellen/qu-a/inhalt?sidecar=verwaist&nach=s0&limit=50");
  assert.equal(l.weiter, "s100");
  const z = l.eintraege.map(inhaltZeile);
  assert.deepEqual(z.map((x) => x.warnung), [false, true, true]);
  assert.equal(z[0].text, "video · 2,0 GB · dat-1 · Sidecar da · SHA-256 abababababab…");
  assert.match(z[1].text, /verwaist \(Datei fehlt\) · Titel nicht abspielbar: Datei fehlt$/);
  assert.match(z[2].text, /keinem Titel zugeordnet · ohne Sidecar$/);
});

test("Befunde einer Quelle: lesen, Kopf, Zeilen mit Kandidat und Vorschlag", async () => {
  const befunde = { quelle_id: "qu-a", gelesen_am: "2026-11-10T12:00:00Z", abbild_fehlt: 1, sidecar_verwaist: 1, titel_im_katalog: 1,
    mit_kandidat: 1, vorschlaege: { verschieben: 1, sidecar_verwaisen: 1 }, befunde: [
      { pfad: "Alpha (2001).iso", grund: "abbild_fehlt", groesse: 2e9, fehlt_seit: "2026-11-10T10:00:00Z",
        titel: [{ id: "tit-1", titel: "Alpha", jahr: 2001, im_katalog: true }],
        kandidat: { quelle_id: "qu-b", pfad: "alpha/Alpha (2001).iso", groesse: 2e9, passt: "name_und_groesse", datei_ids: ["dat-9"] }, kandidaten: 2,
        vorschlag: "verschieben", vorschlag_text: "qu-b:alpha/Alpha (2001).iso hat Namen und Groesse der fehlenden Datei: an Alpha (2001).iso zurueckverschieben",
        vorschlag_code: "befund_verschieben", vorschlag_werte: { kandidat: "qu-b:alpha/Alpha (2001).iso", pfad: "Alpha (2001).iso" } },
      { pfad: "Zeta.iso", grund: "sidecar_verwaist", titel: [{ id: "tit-7", titel: "Zeta", im_katalog: false }], kandidaten: 0,
        vorschlag: "sidecar_verwaisen", vorschlag_text: "Keine Datei ... Sidecar nach .verwaist (aufraeumen)",
        vorschlag_code: "befund_sidecar_verwaisen", vorschlag_werte: { ziel: ".verwaist" } },
    ] };
  const { f, aufrufe } = attrappe([["GET", /\/quellen\/qu-a\/befunde$/, 200, befunde]]);
  const v = new Verbindung({ token: "t", fetch: f });
  const r = await quelleBefunde(v, "qu-a");
  assert.equal(aufrufe[0].url, "/api/v1/quellen/qu-a/befunde");
  assert.equal(befundeKopf(r), "2 Befunde (1 abbild_fehlt, 1 nur Sidecar), 1 Titel im Katalog, 1 mit Kandidat; Vorschläge: 1 sidecar_verwaisen, 1 verschieben");
  const [a, z] = r.befunde.map((b) => befundZeile(b, { jetzt, sprache: "en" }));
  assert.ok(a.warnung && !z.warnung);
  assert.equal(a.kandidat, "Kandidat: qu-b:alpha/Alpha (2001).iso (2,0 GB, passt: Name und Größe), 1 weitere");
  assert.match(a.kopf, /^Titel im Katalog, Datei fehlt · 2,0 GB · fehlt seit /);
  assert.equal(a.vorschlagText, "qu-b:alpha/Alpha (2001).iso has the name and size of the missing file: move it back to Alpha (2001).iso");
  assert.equal(befundZeile(r.befunde[0], { sprache: "de" }).vorschlagText,
    "qu-b:alpha/Alpha (2001).iso hat Namen und Groesse der fehlenden Datei: an Alpha (2001).iso zurueckverschieben");
  assert.equal(z.kandidat, "Keine Datei gleichen Namens oder gleicher Größe in den Quellen");
  assert.deepEqual(z.titel, ["Zeta · nicht im Katalog"]);
});

test("Aktualisierung: lesen, pruefen, einspielen, Zeilen und Knopf", async () => {
  const verfuegbar = { version: "0.3.0", kanal: "https://k/freigaben.json", zuletzt_geprueft: "2026-11-10T03:12:00Z",
    verfuegbar: { version: "0.3.1", datum: "2026-11-10", hinweis: "HLS stueckweise" }, zustand: "verfuegbar", weg: "automatisch" };
  const { f, aufrufe } = attrappe([
    ["GET", /\/aktualisierung$/, 200, verfuegbar],
    ["POST", /\/aktualisierung\/pruefen$/, 200, verfuegbar],
    ["POST", /\/aktualisierung\/einspielen$/, 202, { ...verfuegbar, zustand: "laeuft", schritt: "laden", prozent: 40 }],
  ]);
  const v = new Verbindung({ token: "t", fetch: f });
  const a = await aktualisierungLesen(v);
  assert.equal(einspielbar(a), "0.3.1");
  assert.equal((await aktualisierungPruefen(v)).zustand, "verfuegbar");
  const l = await aktualisierungEinspielen(v, "0.3.1");
  assert.equal(JSON.parse(aufrufe.at(-1).body).version, "0.3.1");
  assert.equal(einspielbar(l), null);
  const z = Object.fromEntries(aktualisierungZeilen(l, { jetzt }));
  assert.equal(z.Stand, "läuft: lädt 40 %");
  assert.equal(z["Verfügbar"], "0.3.1 · 2026-11-10 · HLS stueckweise");
  assert.match(z["Zuletzt nachgesehen"], /vor 8 h 48 min\)$/);
  const f2 = Object.fromEntries(aktualisierungZeilen({ ...verfuegbar, zustand: "fehlgeschlagen", grund: "signatur_falsch", detail: "kein Schluessel" }));
  assert.equal(f2.Grund, "Signatur falsch (kein Schluessel)");
  assert.equal(einspielbar({ ...verfuegbar, zustand: "fehlgeschlagen" }), "0.3.1");
  const aus = aktualisierungZeilen({ version: "0.3.0", zustand: "keine", weg: "von_hand" });
  assert.deepEqual(aus, [["Laufende Fassung", "0.3.0"], ["Kanal", "aus (aktualisierungKanal)"]]);
  assert.equal(einspielbar({ version: "0.3.0", zustand: "keine", weg: "von_hand" }), null);
  const n = Object.fromEntries(aktualisierungZeilen({ ...verfuegbar, verfuegbar: null, zustand: "fertig", neustart_noetig: true, weg: "selbst", hinweis: "neu starten" }));
  assert.equal(n.Stand, "fertig, Neustart nötig");
  assert.equal(n.Hinweis, "neu starten");
  // in /server
  const s = Object.fromEntries(serverZeilen({ auskunft: { name: "x", protokoll_version: "1.0.0-rc.1", aktualisierung_verfuegbar: "0.3.1" } }));
  assert.equal(s.Aktualisierung, "0.3.1 verfügbar");
  // 409 als ProtokollFehler
  const { f: f3 } = attrappe([["POST", /einspielen$/, 409, { status: 409, code: "keine_aktualisierung", detail: "nicht angeboten" }]]);
  await assert.rejects(aktualisierungEinspielen(new Verbindung({ token: "t", fetch: f3 }), "9.9.9"), (e) => e instanceof ProtokollFehler && e.code === "keine_aktualisierung");
});

test("sicherungZeile: wiederhergestellter Stand, letzte und naechste Sicherung, aeltere Server ohne Feld", () => {
  const jetzt = new Date("2026-11-11T12:00:00Z");
  const e = { sicherung_letzte: "2026-11-11T02:30:04Z sicherung-2026-11-11T023004Z", naechste_sicherung: "2026-11-12T02:30:00Z",
    sicherung_wiederhergestellt: { stand: "2026-11-10T02:30:04Z", am: "2026-11-11T11:00:00Z", version: "0.3.0" },
    umwandlung_nachtfenster: "23:00-06:30", nachtfenster_offen: false };
  const z = sicherungZeile(e, { jetzt });
  assert.match(z, /^Wiederhergestellt aus der Sicherung vom \d\d\.11\. \d\d:\d\d \(vor 1 d 9 h\), eingespielt \d\d\.11\. \d\d:\d\d \(vor 1 h 00 min\)/);
  assert.match(z, / · Letzte tägliche Sicherung: 2026-11-11T02:30:04Z sicherung-2026-11-11T023004Z · nächste: .* · Nachtfenster gerade zu$/);
  // aelterer Server: kein Feld, kein Teil
  const alt = sicherungZeile({ sicherung_letzte: "x" }, { jetzt });
  assert.equal(alt, "Letzte tägliche Sicherung: x");
  assert.equal(sicherungZeile(undefined), "");
});

// Aktualisierung mit Ruecksicht auf Zuschauer (Server-Sitzung 42)
import { trotzStreamAngebot } from "../kern/verwaltung.js";
import { SseLeser, NeustartStand, folgeEreignisse } from "../kern/ereignisse.js";

test("Aktualisierung: warten auf Streams, trotz_stream, stream_laeuft", async () => {
  const { f, aufrufe } = attrappe([
    ["POST", /\/aktualisierung\/einspielen$/, 202, { version: "0.3.0", kanal: "https://k/l.json", verfuegbar: { version: "0.3.1" }, zustand: "laeuft", schritt: "warten",
      wartet_bis: "2026-11-11T20:25:00Z", weg: "automatisch" }],
  ]);
  const v = new Verbindung({ token: "t", fetch: f });
  const a = await aktualisierungEinspielen(v, "0.3.1");
  assert.deepEqual(JSON.parse(aufrufe[0].body), { version: "0.3.1" }, "ohne trotz_stream kein Feld");
  await aktualisierungEinspielen(v, "0.3.1", { trotzStream: true });
  assert.deepEqual(JSON.parse(aufrufe[1].body), { version: "0.3.1", trotz_stream: true });
  const z = Object.fromEntries(aktualisierungZeilen(a, { jetzt }));
  assert.match(z.Stand, /^läuft: wartet auf das Ende eines Streams \(höchstens bis \d\d:\d\d\)$/);
  assert.equal(einspielbar(a), null);
  assert.equal(trotzStreamAngebot(a), false);
  const an = { ...a, schritt: "ankuendigung", wartet_bis: undefined, neustart_um: "2026-11-11T20:15:30Z" };
  assert.match(Object.fromEntries(aktualisierungZeilen(an, { jetzt })).Stand, /^läuft: Neustart angekündigt \(ab \d\d:\d\d\)$/);
  const aus = { ...a, zustand: "fehlgeschlagen", schritt: undefined, wartet_bis: undefined, grund: "stream_laeuft", detail: "Nicht eingespielt" };
  assert.equal(Object.fromEntries(aktualisierungZeilen(aus, { jetzt })).Grund, "nicht eingespielt, es lief noch ein Stream (Nicht eingespielt)");
  assert.equal(einspielbar(aus), "0.3.1");
  assert.equal(trotzStreamAngebot(aus), true);
  assert.equal(trotzStreamAngebot({ ...aus, grund: "pruefsumme_falsch" }), false);
  const { f: g } = attrappe([["POST", /einspielen$/, 409, { code: "stream_laeuft", detail: "Es laeuft noch ein Stream", detail_code: "stream_laeuft", detail_werte: { minuten: 10 } }]]);
  await assert.rejects(aktualisierungEinspielen(new Verbindung({ token: "t", fetch: g }), "0.3.1"),
    (e) => e instanceof ProtokollFehler && e.status === 409 && e.code === "stream_laeuft" && e.detailCode === "stream_laeuft" && e.detailWerte.minuten === 10);
});

test("Ereignisstrom: Bloecke in Stuecken, Kommentare, Neustart-Ankuendigung", () => {
  const l = new SseLeser();
  assert.deepEqual(l.fuettern(": Filmhort Ereignisse\n\nid: 7\nevent: server.neustart_ang"), []);
  const e = l.fuettern('ekuendigt\ndata: {"id":"7","typ":"server.neustart_angekuendigt","zeit":"2026-11-11T20:15:00Z","daten":{"sekunden":30,"um":"2026-11-11T20:15:30Z","grund":"aktualisierung","version":"0.3.1"}}\n\n: lebt\n\n');
  assert.equal(e.length, 1);
  assert.equal(e[0].id, "7");
  assert.equal(e[0].typ, "server.neustart_angekuendigt");
  assert.equal(e[0].daten.daten.sekunden, 30);
  assert.equal(l.fuettern("id: 8\r\nevent: x\r\ndata: kein json\r\n\r\n")[0].daten, "kein json");

  const s = new NeustartStand();
  assert.equal(s.text(), null);
  assert.equal(s.ereignis({ typ: "titel.neu", daten: {} }), false);
  assert.equal(s.ereignis(e[0]), true);
  // `um` zaehlt, nicht `sekunden`: zwoelf Sekunden spaeter gelesen bleiben achtzehn
  assert.equal(s.rest(new Date("2026-11-11T20:15:12Z")), 18);
  assert.equal(s.text(new Date("2026-11-11T20:15:12Z")), "Server startet in 18 s neu (Aktualisierung auf 0.3.1). Die Wiedergabe setzt danach an derselben Stelle fort.");
  assert.equal(s.rest(new Date("2026-11-11T20:16:00Z")), 0);
  assert.match(s.text(new Date("2026-11-11T20:16:00Z")), /^Server startet neu \(Aktualisierung auf 0\.3\.1\) …/);
  assert.equal(s.ereignis({ typ: "server.neustart_abgesagt", daten: { daten: { grund: "aktualisierung" } } }), true);
  assert.equal(s.text(), null);
  // ohne `um`: Zeit des Ereignisses plus Sekunden
  s.ereignis({ typ: "server.neustart_angekuendigt", daten: { zeit: "2026-11-11T20:00:00Z", daten: { sekunden: 10, grund: "wartung" } } });
  assert.equal(s.rest(new Date("2026-11-11T20:00:04Z")), 6);
  assert.equal(s.text(new Date("2026-11-11T20:00:04Z")), "Server startet in 6 s neu. Die Wiedergabe setzt danach an derselben Stelle fort.");
  assert.equal(s.wiederDa(), true);
  assert.equal(s.rest(), null);
});

test("Ereignisstrom: Token, Filter, Last-Event-ID nach dem Abbruch, Ende bei 401", async () => {
  const aufrufe = [];
  const strom = (text) => new Response(new ReadableStream({ start(c) { c.enqueue(new TextEncoder().encode(text)); c.close(); } }), { status: 200, headers: { "content-type": "text/event-stream" } });
  const antworten = [
    () => strom('id: 41\nevent: server.neustart_angekuendigt\ndata: {"daten":{"sekunden":10,"um":"2026-11-11T20:00:10Z","grund":"aktualisierung"}}\n\n'),
    () => { throw new TypeError("Server startet neu"); },
    () => strom(": wieder da\n\n"),
    () => new Response("{}", { status: 401 }),
  ];
  const f = async (url, init = {}) => { aufrufe.push({ url, ...init }); return antworten[aufrufe.length - 1](); };
  const gesehen = [], verbunden = [], pausen = [];
  await folgeEreignisse(new Verbindung({ token: "geheim", fetch: f }), {
    typen: ["server."], beiEreignis: (e) => gesehen.push(e.typ), beiVerbunden: (n) => verbunden.push(n), warte: async (ms) => { pausen.push(ms); },
  });
  assert.equal(aufrufe.length, 4);
  assert.match(aufrufe[0].url, /\/api\/v1\/ereignisse\?typen=server\.$/);
  assert.equal(aufrufe[0].headers.Authorization, "Bearer geheim");
  assert.equal(aufrufe[0].headers["Last-Event-ID"], undefined);
  assert.equal(aufrufe[1].headers["Last-Event-ID"], "41");
  assert.deepEqual(gesehen, ["server.neustart_angekuendigt"]);
  assert.deepEqual(verbunden, [1, 2]);
  assert.deepEqual(pausen, [1000, 2000, 1000], "nach einem Fehler laenger warten, nach einem Erfolg wieder kurz");
});

// Sicherung pruefen ohne Handarbeit (Server-Sitzung 44)
import { sicherungGeprueftText } from "../kern/verwaltung.js";

test("sicherung_geprueft: Zeile auf der Server-Seite, Grund, Hinweis unter der Sicherung", () => {
  const jetzt = new Date("2026-11-11T12:00:00Z");
  const ok = { stand: "2026-11-11T02:30:04Z", am: "2026-11-11T02:30:09Z", ergebnis: "ok",
    befund: "Zurueckgespielt und geprueft: 9 Dateien, Pruefsummen gleich, Datenbanken lesbar, Inhalt vollstaendig" };
  assert.match(sicherungGeprueftText(ok, { jetzt }), /^wiederherstellbar \(Stand \d\d\.11\. \d\d:\d\d \(vor 9 h 29 min\), geprüft .*\): Zurueckgespielt/);
  assert.equal(sicherungGeprueftText(undefined), null);
  const fehler = { ...ok, ergebnis: "fehler", befund: "Pruefsumme von zugang.sqlite stimmt nicht", befund_code: "pruefsumme" };
  const z = Object.fromEntries(serverZeilen({ gesundheit: { status: "eingeschraenkt", laufzeit_sekunden: 5, katalog_bereit: true,
    gruende: ["sicherung_nicht_wiederherstellbar"], sicherung_geprueft: fehler } }));
  assert.match(z["Eingeschränkt"], /probeweise nicht zurückspielen/);
  assert.match(z["Sicherung geprüft"], /^NICHT wiederherstellbar .*: Pruefsumme von zugang\.sqlite stimmt nicht$/);
  // nur /server (ohne /gesundheit) reicht auch
  assert.match(Object.fromEntries(serverZeilen({ auskunft: { name: "x", protokoll_version: "1.0.0-rc.1", sicherung_geprueft: ok } }))["Sicherung geprüft"], /^wiederherstellbar/);
  // unter "Sicherung taeglich" nur der Fehler, ok bleibt still
  assert.match(sicherungZeile({ sicherung_geprueft: fehler }, { jetzt }), /^Neueste Sicherung NICHT wiederherstellbar: Pruefsumme/);
  assert.equal(sicherungZeile({ sicherung_geprueft: ok }, { jetzt }), "");
  // aelterer Server ohne Feld: keine Zeile
  assert.equal(Object.fromEntries(serverZeilen({ gesundheit: { status: "ok", laufzeit_sekunden: 5, katalog_bereit: true } }))["Sicherung geprüft"], undefined);
});

// Fortschritt in einer Zeile (Server-Sitzung 45, Auftrag 39 Punkt 2)
import { fortschrittZeile } from "../kern/verwaltung.js";

test("Fortschritt: laufendes Einlesen mit Technik n von m und Bremse, Sicherung und Pruefung mit naechstem Schritt", () => {
  const jetzt = new Date("2026-11-11T19:00:00Z");
  const f = fortschrittZeile({
    einstellungen: {
      einlesen: { laeuft_seit: "2026-11-11T18:58:00Z", schritt: "technik", technik_fertig: 12, technik_gesamt: 40, bremse: "stream" },
      sicherung_taeglich: "03:30", naechste_sicherung: "2026-11-12T02:30:00Z", sicherung_letzte: "2026-11-11T02:30:04Z sicherung-20261111",
    },
    gesundheit: { katalog_bereit: true, sicherung_geprueft: { stand: "2026-11-11T02:30:04Z", am: "2026-11-11T02:30:09Z", ergebnis: "ok" } },
  }, { jetzt });
  assert.deepEqual(f.teile.map((t) => t.art), ["einlesen", "technik", "sicherung", "pruefung"]);
  assert.equal(f.laeuft, true);
  assert.match(f.teile[0].stand, /^läuft seit 2 min, liest die Technik$/);
  assert.equal(f.teile[0].weiter, "danach der Abschluss");
  assert.equal(f.teile[1].stand, "12 von 40 Dateien (gebremst, ein Stream läuft)");
  assert.equal(f.teile[1].weiter, "noch 28 Dateien");
  assert.match(f.teile[2].stand, /^zuletzt 11\.11\. \d\d:30 \(vor 16 h 29 min\)$/);
  assert.match(f.teile[2].weiter, /^nächste 12\.11\. \d\d:30 \(in 7 h 30 min\)$/);
  assert.match(f.teile[3].stand, /^wiederherstellbar, geprüft/);
  assert.equal(f.teile[3].weiter, "nach der nächsten Sicherung");
  assert.deepEqual(f.teile.map((t) => t.ziel), ["#/quellen", "#/quellen", "#/einstellungen", "#/server"]);
  // eine Zeile, Teile mit " · " getrennt, jeder mit Stand und naechstem Schritt
  assert.equal(f.text.split(" · ").length, 4);
  assert.match(f.text, /^Einlesen: läuft seit 2 min, liest die Technik; danach der Abschluss · Technik: 12 von 40/);
});

test("Fortschritt: Zustand fuer das Vorlesen wechselt nicht mit den Zahlen, nur mit Schritt, Bremse und Pruefung", () => {
  const jetzt = new Date("2026-11-11T19:00:00Z");
  const mit = (fertig, schritt = "technik", bremse) => fortschrittZeile({
    einstellungen: { einlesen: { laeuft_seit: "2026-11-11T18:58:00Z", schritt, technik_fertig: fertig, technik_gesamt: 40, bremse } },
  }, { jetzt });
  assert.equal(mit(1).zustand, mit(30).zustand);
  assert.notEqual(mit(1).text, mit(30).text);
  assert.notEqual(mit(1).zustand, mit(1, "abschluss").zustand);
  assert.notEqual(mit(1).zustand, mit(1, "technik", "last").zustand);
  assert.match(mit(1, "technik", "stream_und_last").teile[1].stand, /stark gebremst/);
});

test("Fortschritt: in Ruhe, Sicherung aus, Pruefung fehlgeschlagen, aelterer Server und ohne verwalten", () => {
  const jetzt = new Date("2026-11-11T19:00:00Z");
  const ruhe = fortschrittZeile({ einstellungen: { einlesen: { zuletzt: "2026-11-11T18:48:00Z", zuletzt_sekunden: 0.4, zuletzt_technik: 0 } } }, { jetzt });
  assert.equal(ruhe.laeuft, false);
  assert.match(ruhe.teile[0].stand, /^fertig 11\.11\. \d\d:48 \(vor 12 min\)$/);
  assert.equal(ruhe.teile[0].weiter, "wieder, wenn sich auf der Platte etwas ändert");
  assert.equal(ruhe.teile[1].stand, "nichts Neues zu lesen");
  assert.deepEqual([ruhe.teile[2].stand, ruhe.teile[2].weiter], ["aus", "unter Einstellungen einschalten"]);
  assert.deepEqual([ruhe.teile[3].stand, ruhe.teile[3].weiter], ["noch keine", "erst mit eingeschalteter Sicherung"]);
  const kaputt = fortschrittZeile({ einstellungen: { sicherung_taeglich: "03:30", sicherung_geprueft: { stand: "x", am: "2026-11-11T02:30:09Z", ergebnis: "fehler", befund: "Pruefsumme von katalog.sqlite falsch" } } }, { jetzt });
  const p = kaputt.teile.find((t) => t.art === "pruefung");
  assert.equal(p.warnung, true);
  assert.match(p.stand, /^NICHT wiederherstellbar, geprüft .*: Pruefsumme von katalog\.sqlite falsch$/);
  assert.match(p.weiter, /nicht zurückspielen/);
  // aelterer Server: /einstellungen ohne einlesen; kein Einlesen-Teil, Sicherung und Pruefung bleiben
  const alt = fortschrittZeile({ einstellungen: { sicherung_taeglich: null }, gesundheit: { katalog_bereit: true } }, { jetzt });
  assert.deepEqual(alt.teile.map((t) => t.art), ["sicherung", "pruefung"]);
  // ohne verwalten: nur /gesundheit; vor dem ersten Einlesen und mit geprueftem Stand
  const ohne = fortschrittZeile({ gesundheit: { katalog_bereit: false, sicherung_geprueft: { stand: "x", am: "2026-11-11T02:30:09Z", ergebnis: "ok" } } }, { jetzt });
  assert.deepEqual(ohne.teile.map((t) => t.art), ["einlesen", "pruefung"]);
  assert.equal(ohne.teile[0].stand, "liest den Katalog seit dem Start ein");
  assert.deepEqual(fortschrittZeile({}).teile, []);
});

// Server-Sitzung 47 (Auftrag 41 Punkt 2): untertitel_erkennen in der Auftragsliste und auf der Titelseite
const erkennen = { id: "auf-3", art: "untertitel_erkennen", status: "wartet", titel_id: "tit-9", datei_id: "dat-17",
  parameter: { spur: 4, sprache: "ger", format: "pgs", tesseract_sprache: "deu" }, angelegt_am: "2026-11-11T21:00:00Z",
  meldung: "Wartet auf einen Umwandler (keiner verbunden)", meldung_code: "wartet_auf_umwandler", platz: 1 };
const piOhneTesseract = { name: "Umwandler-Pi", zuletzt: "2026-11-11T20:56:03Z", arten: ["ton_umwandeln", "video_umwandeln", "vorschaubild"], fehlt: ["tesseract"] };

test("untertitel_erkennen: Zeile mit Art, Quelle, Spur und Sprache, Fortschritt, Ergebnis", () => {
  const z = auftragZeile(erkennen, { sprache: "de", jetzt });
  assert.equal(z.was, "untertitel_erkennen · tit-9 · dat-17 · Spur 4 (pgs, ger)");
  assert.equal(z.stand, "Platz 1");
  assert.equal(z.ergebnis, null);
  const l = auftragZeile({ ...erkennen, status: "laeuft", fortschritt: 0.42, meldung: "Bild 12 von 910", meldung_code: undefined,
    begonnen_am: "2026-11-10T11:50:00Z" }, { sprache: "de", jetzt });
  assert.match(l.stand, /^42 %, seit /);
  assert.equal(l.meldung, "Bild 12 von 910");
  const f = { ...erkennen, status: "fertig", fortschritt: 1, meldung: "Untertitel erkannt: Bildprobe (2002).de.ocr.vtt", meldung_code: undefined,
    beendet_am: "2026-11-10T11:59:00Z" };
  assert.equal(auftragZeile(f).ergebnis, "Bildprobe (2002).de.ocr.vtt");
  assert.equal(erkannteDatei(f), "Bildprobe (2002).de.ocr.vtt");
  // ab Server-Sitzung 47 mit Code: der Wert gilt, auch wenn der Text uebersetzt ist
  assert.equal(erkannteDatei({ ...f, meldung: "Subtitles recognised: x", meldung_code: "untertitel_erkannt",
    meldung_werte: { datei: "Bildprobe (2002).de.ocr.vtt" } }), "Bildprobe (2002).de.ocr.vtt");
  assert.equal(erkannteDatei({ ...f, art: "video_umwandeln" }), null);
  assert.equal(erkannteDatei({ ...f, status: "laeuft" }), null);
  // Ergebnis als Spur ab 10001 (GET /dateien/{id}/untertitel, Feld datei)
  const spuren = [{ spur: 4, format: "pgs" }, { spur: 10001, format: "srt", datei: "Bildprobe (2002).en.srt" },
    { spur: 10002, format: "webvtt", sprache: "ger", datei: "Bildprobe (2002).de.ocr.vtt" }];
  assert.equal(erkannteSpur(f, spuren).spur, 10002);
  assert.equal(erkannteSpur({ ...f, meldung: "Untertitel erkannt: anders.vtt" }, spuren).spur, 10002, "sonst die erste .ocr.vtt");
  assert.equal(erkannteSpur(f, spuren.slice(0, 2)), null);
  assert.equal(erkannteSpur(f, undefined), null);
  // video_umwandeln bleibt wie bisher
  assert.equal(auftragZeile({ id: "auf-1", art: "video_umwandeln", status: "wartet", titel_id: "tit-1", datei_id: "dat-1" }).was,
    "video_umwandeln · tit-1 · dat-1");
  assert.equal(spurText({ art: "untertitel_erkennen", parameter: { spur: 2 } }), "Spur 2");
  assert.equal(spurText({ art: "video_umwandeln" }), null);
});

test("untertitel_erkennen: naechster Schritt mit fehlt: tesseract aus der Uebersicht", () => {
  assert.equal(werkzeugFuer("untertitel_erkennen"), "tesseract");
  assert.equal(werkzeugFuer("video_umwandeln"), "ffmpeg");
  const u = { umwandler: [piOhneTesseract] };
  const w = naechsterSchritt(erkennen, u);
  assert.match(w, /^fehlt: tesseract \(Umwandler Umwandler-Pi\)\. /);
  assert.match(w, /sudo apt install tesseract-ocr tesseract-ocr-deu tesseract-ocr-eng/);
  assert.match(w, /holt den Auftrag ab\.$/);
  // ein anderer Umwandler kann es: nichts zu tun
  assert.equal(naechsterSchritt(erkennen, { umwandler: [piOhneTesseract, { name: "Mac", arten: ["untertitel_erkennen"] }] }), null);
  // video_umwandeln beim selben Pi: nichts zu tun
  assert.equal(naechsterSchritt({ ...erkennen, art: "video_umwandeln" }, u), null);
  // ohne Umwandler
  assert.match(naechsterSchritt(erkennen, { umwandler: [] }), /Kein Umwandler hat sich/);
  assert.equal(naechsterSchritt(erkennen, null), null, "ohne Uebersicht (kein Recht) kein Raten");
  // Fehler des Umwandlers (Meldung ohne Code): Werkzeug fehlt -> installieren, dann Wiederholen
  const fehler = { ...erkennen, status: "fehler", meldung: "untertitel_erkennen braucht tesseract", meldung_code: undefined };
  assert.match(naechsterSchritt(fehler, { umwandler: [] }), /^fehlt: tesseract\. .*dann „Wiederholen“\.$/);
  assert.match(naechsterSchritt({ ...fehler, meldung: "in 910 Bildern kein Text erkannt (tesseract, Sprache deu)" }, { umwandler: [] }),
    /anderen Sprache neu anlegen/);
  assert.match(naechsterSchritt({ ...fehler, meldung: "Zeitplan unlesbar" }, u), /Wiederholen/);
  for (const st of ["laeuft", "fertig", "abgebrochen"]) assert.equal(naechsterSchritt({ ...erkennen, status: st }, u), null);
});

test("Uebersicht: Umwandler ohne tesseract nimmt die anderen Arten", () => {
  const z = Object.fromEntries(uebersichtZeilen({ meldung: "x", umwandler: [{ ...piOhneTesseract, umwandler: { name: "umwandler", version: "0.3.0" } }] },
    { sprache: "de", jetzt }));
  const w = z["Umwandler Umwandler-Pi (0.3.0)"];
  assert.match(w, /^bereit für ton_umwandeln, video_umwandeln, vorschaubild; fehlt: tesseract \(kein untertitel_erkennen; sudo apt install tesseract-ocr/);
  assert.doesNotMatch(w, /wandelt nichts um/);
});

test("untertitel_erkennen anlegen: Spuren der Fassung, Recht, POST /auftraege", async () => {
  const fassung = { id: "dat-17", technik: { container: "mkv", untertitel: [
    { spur: 3, format: "srt", sprache: "eng" }, { spur: 4, format: "pgs", sprache: "ger" }, { spur: 5, format: "vobsub" }] } };
  assert.deepEqual(erkennbareSpuren(fassung).map((u) => u.spur), [4, 5]);
  assert.deepEqual(erkennbareSpuren({ technik: { container: "iso", untertitel: [{ spur: 4, format: "pgs" }] } }), [], "nicht fuer Abbilder");
  assert.deepEqual(erkennbareSpuren({}), []);
  assert.equal(darfErkennen(["lesen", "pflegen", "verwalten"]), true);
  assert.equal(darfErkennen(["lesen", "pflegen"]), false);
  assert.equal(darfErkennen(undefined), false);

  const { f, aufrufe } = attrappe([
    ["GET", /\/ich$/, 200, { token_id: "tok-1", name: "Web", rechte: ["lesen", "pflegen", "verwalten"] }],
    ["POST", /\/auftraege$/, 201, { ...erkennen }],
  ]);
  const v = new Verbindung({ token: "t", fetch: f });
  assert.deepEqual(await eigeneRechte(v), ["lesen", "pflegen", "verwalten"]);
  const r = await untertitelErkennen(v, "dat-17", 4, { sprache: "de" });
  assert.equal(r.neu, true);
  assert.equal(r.auftrag.id, "auf-3");
  const post = aufrufe.find((a) => a.method === "POST");
  assert.equal(post.url, "/api/v1/auftraege");
  assert.deepEqual(JSON.parse(post.body), { art: "untertitel_erkennen", datei_id: "dat-17", parameter: { spur: 4, sprache: "de" } });
  // ohne Sprache: der Server nimmt die der Spur; ein gleicher offener Auftrag kommt mit 200
  const g = attrappe([["POST", /\/auftraege$/, 200, { ...erkennen }]]);
  const r2 = await untertitelErkennen(new Verbindung({ token: "t", fetch: g.f }), "dat-17", 4);
  assert.equal(r2.neu, false);
  assert.deepEqual(JSON.parse(g.aufrufe[0].body).parameter, { spur: 4 });
  // Fehler des Servers mit Code (400 spur_kein_bild, 403 ohne pflegen)
  const h = attrappe([["POST", /\/auftraege$/, 400, { code: "ungueltig", detail: "Spur 3 ist srt, keine Bildspur (pgs, vobsub)",
    detail_code: "spur_kein_bild", detail_werte: { spur: 3, format: "srt" } }]]);
  await assert.rejects(untertitelErkennen(new Verbindung({ token: "t", fetch: h.f }), "dat-17", 3), (e) => e instanceof ProtokollFehler && e.status === 400);
});

test("Kanalvertrauen: Zertifikat ansehen, bestaetigen, entfernen; detail_code mit naechstem Schritt", async () => {
  const fp = "rWURXs4UPBVHOpmDbgeq2XjhJ5cVZSgahO/5OhTSBfQ=";
  const zert = { rechner: "gitlab.local", port: 8443, fingerabdruck: fp, zertifikat_sha256: "3B:AE", betreff: "gitlab.local",
    aussteller: "gitlab.local", gueltig_bis: "2027-08-01T00:00:00Z", selbst_signiert: true, system_vertraut: false, vertraut: false };
  const gescheitert = { version: "0.3.0", kanal: "https://gitlab.local:8443/freigaben.json", zustand: "fehlgeschlagen", weg: "von_hand",
    grund: "kanal_nicht_erreichbar", detail: "Der Kanal gitlab.local:8443 zeigt ein Zertifikat, dem dieser Server nicht traut",
    detail_code: "kanal_zertifikat_unbekannt", detail_werte: { rechner: "gitlab.local:8443", fingerabdruck: fp },
    kanal_vertrauen: { art: "system", quelle: "konfiguration" } };
  const bestaetigt = { ...gescheitert, zustand: "keine", grund: null, detail: null, detail_code: null, detail_werte: null,
    kanal_vertrauen: { art: "fingerabdruck", fingerabdruck: fp, quelle: "web", gesetzt_am: "2026-11-10T03:00:00Z" } };
  const { f, aufrufe } = attrappe([
    ["GET", /\/aktualisierung\/kanal\/zertifikat$/, 200, zert],
    ["PUT", /\/aktualisierung\/kanal\/vertrauen$/, 200, bestaetigt],
    ["DELETE", /\/aktualisierung\/kanal\/vertrauen$/, 200, { ...gescheitert, zustand: "keine" }],
  ]);
  const v = new Verbindung({ token: "t", fetch: f });
  const z = await kanalZertifikatLesen(v);
  const zeilen = Object.fromEntries(kanalZertifikatZeilen(z, { jetzt }));
  assert.equal(zeilen.Rechner, "gitlab.local:8443");
  assert.equal(zeilen.Fingerabdruck, "rWUR Xs4U PBVH OpmD bgeq 2Xjh J5cV ZSga hO/5 OhTS BfQ=");
  assert.equal(zeilen["Ausgestellt von"], "gitlab.local (selbst signiert)");
  assert.equal(zeilen["Gültig bis"], "01.08.2027");
  assert.equal(Object.fromEntries(kanalZertifikatZeilen({ ...zert, gueltig_bis: "2026-01-01T00:00:00Z" }, { jetzt }))["Gültig bis"], "01.01.2026, abgelaufen");
  assert.match(zeilen.Stand, /^nicht vertraut: Fingerabdruck vergleichen/);
  assert.match(Object.fromEntries(kanalZertifikatZeilen({ ...zert, system_vertraut: true, selbst_signiert: false })).Stand, /vom System beglaubigt/);
  // genau der gezeigte Fingerabdruck geht an den Server
  const a = await kanalVertrauenSetzen(v, z.fingerabdruck);
  assert.deepEqual(JSON.parse(aufrufe.at(-1).body), { fingerabdruck: fp });
  assert.match(Object.fromEntries(aktualisierungZeilen(a, { jetzt })).Vertrauen, /^Fingerabdruck rWUR .* BfQ=, im Web-Client bestätigt 10\.11\. /);
  assert.equal((await kanalVertrauenEntfernen(v)).kanal_vertrauen.art, "system");
  assert.equal(aufrufe.at(-1).method, "DELETE");
  // Grund mit dem Text zum Code: deutsch vom Server, englisch aus dem Katalog, jeweils mit dem naechsten Schritt
  const de = Object.fromEntries(aktualisierungZeilen(gescheitert, { sprache: "de" }));
  assert.equal(de.Grund, `Kanal nicht erreichbar (${gescheitert.detail})`);
  assert.equal(de.Vertrauen, "Zertifikate des Systems");
  const en = Object.fromEntries(aktualisierungZeilen(gescheitert, { sprache: "en" }));
  assert.match(en.Grund, /fingerprint rWURXs4U.*confirm it in the web client under Server, Update, Channel certificate/);
  // Angebot: ansehen nur bei https; bestaetigen nicht, wenn die Konfiguration das Vertrauen festlegt; entfernen nur fuer Web
  assert.deepEqual(kanalVertrauenAngebot(gescheitert), { ansehen: true, bestaetigen: true, entfernen: false });
  assert.deepEqual(kanalVertrauenAngebot({ ...gescheitert, kanal_vertrauen: { art: "fingerabdruck", fingerabdruck: fp, quelle: "konfiguration" } }),
    { ansehen: true, bestaetigen: false, entfernen: false });
  assert.deepEqual(kanalVertrauenAngebot(bestaetigt), { ansehen: true, bestaetigen: true, entfernen: true });
  assert.deepEqual(kanalVertrauenAngebot({ ...bestaetigt, kanal: "http://k/liste.json" }), { ansehen: false, bestaetigen: false, entfernen: false });
  assert.deepEqual(kanalVertrauenAngebot(null), { ansehen: false, bestaetigen: false, entfernen: false });
  assert.equal(kanalVertrauenText({ art: "ca_datei", ca_datei: "/etc/filmhort/kanal-ca.pem", quelle: "konfiguration" }), "CA-Datei /etc/filmhort/kanal-ca.pem, in der Konfiguration");
  // Vorgabe-Kanal (Server-Sitzung 59): festgenagelt, bestaetigen im Browser bleibt moeglich, entfernen nicht
  assert.ok(kanalVertrauenText({ art: "fingerabdruck", fingerabdruck: "lhk3m0wb8ESJmP/nxHZj8QR315ePosEf3XV/fdLqR1g=", quelle: "vorgabe" }).includes("Vorgabe-Kanal"));
  assert.deepEqual(kanalVertrauenAngebot({ kanal: "https://gitlab.example:43001/x.json", kanal_vertrauen: { art: "fingerabdruck", quelle: "vorgabe" } }),
    { ansehen: true, bestaetigen: true, entfernen: false });
  assert.equal(fingerabdruckGruppen(""), "");
  // 409, wenn der Kanal inzwischen einen anderen Schluessel zeigt
  const { f: f2 } = attrappe([["PUT", /vertrauen$/, 409, { status: 409, code: "kanal_fingerabdruck_passt_nicht", detail: "nicht gespeichert" }]]);
  await assert.rejects(kanalVertrauenSetzen(new Verbindung({ token: "t", fetch: f2 }), fp), (e) => e instanceof ProtokollFehler && e.code === "kanal_fingerabdruck_passt_nicht");
});

import { EINSTELLUNGSFELDER } from "../kern/verwaltung.js";

test("Einstellungen: Untertitel nachts (an/aus, je Nacht), nur an Server, die sie kennen", () => {
  const neu = { umwandlung_reihenfolge: "weiterschauen", untertitel_automatisch: true, untertitel_je_tag: 10, herkunft: {} };
  const f = einstellungsFormular(neu);
  assert.equal(f.untertitel_automatisch, "an");
  assert.equal(f.untertitel_je_tag, "10");
  const aus = einstellungsWerte({ ...f, untertitel_automatisch: "aus", untertitel_je_tag: "" });
  assert.deepEqual(aus.fehler, {});
  assert.deepEqual(einstellungsAenderung(neu, aus.werte), { untertitel_automatisch: false, untertitel_je_tag: null });
  assert.deepEqual(Object.keys(einstellungsWerte({ ...f, untertitel_je_tag: "0" }).fehler), ["untertitel_je_tag"]);
  // aelterer Server ohne die Felder: nichts davon senden
  const alt = { umwandlung_reihenfolge: "weiterschauen", herkunft: {} };
  assert.deepEqual(einstellungsAenderung(alt, einstellungsWerte(einstellungsFormular(alt)).werte), {});
  assert.ok(EINSTELLUNGSFELDER.includes("untertitel_je_tag"));
});

test("Einstellungen: Sicherungsordner und Staende, nur an Server, die sie kennen", () => {
  const neu = { umwandlung_reihenfolge: "weiterschauen", herkunft: {}, sicherung_ordner: "/var/lib/filmhort/sicherungen", sicherung_behalten: 7 };
  const f = einstellungsFormular(neu);
  assert.equal(f.sicherung_ordner, "/var/lib/filmhort/sicherungen");
  assert.equal(f.sicherung_behalten, "7");
  const w = einstellungsWerte({ ...f, sicherung_ordner: "/mnt/raid/film-sicherung/filmhort-sicherung", sicherung_behalten: "14" });
  assert.deepEqual(w.fehler, {});
  assert.deepEqual(einstellungsAenderung(neu, w.werte), { sicherung_ordner: "/mnt/raid/film-sicherung/filmhort-sicherung", sicherung_behalten: 14 });
  // leer: wieder aus konfiguration.json
  assert.equal(einstellungsWerte({ ...f, sicherung_ordner: "" }).werte.sicherung_ordner, null);
  assert.deepEqual(Object.keys(einstellungsWerte({ ...f, sicherung_ordner: "raid" }).fehler), ["sicherung_ordner"]);
  assert.deepEqual(Object.keys(einstellungsWerte({ ...f, sicherung_ordner: "/mnt/../etc" }).fehler), ["sicherung_ordner"]);
  assert.deepEqual(Object.keys(einstellungsWerte({ ...f, sicherung_behalten: "2" }).fehler), ["sicherung_behalten"]);
  // aelterer Server (Feld fehlt in der Antwort; das Feld im Formular ist dann gesperrt und fehlt in FormData)
  const alt = { umwandlung_reihenfolge: "weiterschauen", herkunft: {} };
  assert.deepEqual(einstellungsAenderung(alt, { sicherung_ordner: "/mnt/x", sicherung_behalten: 14 }), {});
});

test("Links einer Quelle: verfolgt mit Ziel, nicht verfolgt mit Grund, unbekannter Grund als Code", () => {
  assert.deepEqual(linkZeile({ pfad: "serie-s01", ziel: "/mnt/raid2/filme/serie-s01", art: "ordner", verfolgt: true }),
    { pfad: "serie-s01 → /mnt/raid2/filme/serie-s01", text: "Ordner · verfolgt", warnung: false });
  assert.deepEqual(linkZeile({ pfad: "a/b.mkv", art: "datei", verfolgt: false, grund: "ziel_fehlt" }),
    { pfad: "a/b.mkv", text: "Datei · nicht verfolgt: Ziel fehlt (Platte nicht eingehängt?)", warnung: true });
  assert.equal(linkZeile({ pfad: "x", art: "ordner", verfolgt: false, grund: "neuer_grund" }).text, "Ordner · nicht verfolgt: neuer_grund");
});

import { tmdbAenderung, tmdbStand } from "../kern/verwaltung.js";

test("TMDB-Schluessel (Server-Sitzung 65): Pruefung wie am Server, Stand ohne den Schluessel", () => {
  assert.deepEqual(tmdbAenderung("  0123456789abcdef0123456789abcdef \n"), { aenderung: { tmdb_schluessel: "0123456789abcdef0123456789abcdef" } });
  assert.deepEqual(tmdbAenderung("eyJhbGciOiJIUzI1NiJ9.eyJhdWQiOiJ4In0.abc_DEF-123"), { aenderung: { tmdb_schluessel: "eyJhbGciOiJIUzI1NiJ9.eyJhdWQiOiJ4In0.abc_DEF-123" } });
  assert.ok(tmdbAenderung("").fehler);
  assert.ok(tmdbAenderung("kurz").fehler);
  assert.ok(tmdbAenderung("0123456789abcdef 0123456789abcdef").fehler);
  assert.ok(tmdbAenderung("x".repeat(1025)).fehler);
  assert.ok(tmdbAenderung("0123456789abcdefä").fehler);
  // aeltere Server ohne das Feld: Bereich aus
  assert.equal(tmdbStand({ herkunft: {} }), null);
  assert.equal(tmdbStand(null), null);
  assert.equal(tmdbStand({ tmdb_schluessel_gesetzt: false, herkunft: { tmdb_schluessel: "standard" } }), "Kein Schlüssel gesetzt: nur Wikidata.");
  assert.equal(tmdbStand({ tmdb_schluessel_gesetzt: true, herkunft: { tmdb_schluessel: "api" } }), "Schlüssel gesetzt (gilt ab dem nächsten Einlesen).");
  assert.equal(tmdbStand({ tmdb_schluessel_gesetzt: true, herkunft: { tmdb_schluessel: "konfiguration" } }), "Schlüssel aus konfiguration.json gesetzt.");
});
