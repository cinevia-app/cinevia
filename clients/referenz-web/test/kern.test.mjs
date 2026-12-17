// node --test test/   (Node 20+, keine Pakete)
import { test } from "node:test";
import assert from "node:assert/strict";
import { setzeSprache } from "../kern/sprache.js";
setzeSprache("de");   // die Erwartungen hier sind deutsch; Englisch in test/sprache.test.mjs

import { Verbindung, ProtokollFehler, VerbindungsFehler, normalisiereAdresse, jetztRFC3339 } from "../kern/verbindung.js";
import { genreAuswahl, trefferHinweis, posterAnzeige, bildNachweis } from "../kern/katalog.js";
import { titelSeite, kapitel, fortschrittLesen, fortschrittSetzen, kopplungAnfragen, entkoppeln, pruefliste, gleicheFilmeEntscheiden, kandidatZeilen, versatzLesen, versatzText, metadatenZeilen, dauerText, datumText, genres, titel, merklisteLesen, istGemerkt, merken, vergessen } from "../kern/katalog.js";
import { ermittleFaehigkeiten, sprachenDesBrowsers } from "../kern/faehigkeiten.js";
import { waehleAngebot, erklaereAblehnung, besteSpur, hauptsprache } from "../kern/aushandeln.js";
import { FortschrittMelder } from "../kern/fortschritt.js";
import { profileLaden, profilText, profilWechseln } from "../kern/profile.js";

/** fetch-Ersatz: Liste von [Methode, Pfad-Regex, Status, Koerper, Kopf]; merkt sich die Aufrufe. */
function attrappe(regeln) {
  const aufrufe = [];
  const f = async (url, init = {}) => {
    aufrufe.push({ url, ...init });
    const r = regeln.find(([m, re]) => m === (init.method || "GET") && re.test(url));
    if (!r) return new Response(JSON.stringify({ code: "nicht_gefunden", detail: `Unbekannter Pfad ${url}` }),
      { status: 404, headers: { "content-type": "application/problem+json" } });
    const [, , status, koerper, kopf = {}] = r;
    const istFehler = status >= 400;
    return new Response(koerper === null ? null : JSON.stringify(koerper), {
      status, headers: { "content-type": istFehler ? "application/problem+json" : "application/json", ...kopf },
    });
  };
  return { f, aufrufe };
}

test("Adresse normalisieren", () => {
  assert.equal(normalisiereAdresse("192.168.178.148:48443"), "https://192.168.178.148:48443");
  assert.equal(normalisiereAdresse("https://x:1/api/v1/"), "https://x:1");
  assert.equal(normalisiereAdresse("http://localhost:8000/"), "http://localhost:8000");
  assert.equal(normalisiereAdresse("  "), "");
  assert.equal(jetztRFC3339(new Date("2026-11-08T21:02:11.456Z")), "2026-11-08T21:02:11Z");
});

test("URL, Token und Abfrage", async () => {
  const { f, aufrufe } = attrappe([["GET", /\/api\/v1\/titel/, 200, { eintraege: [{ id: "tit-1" }], weiter: "s2", gesamt: 3 }]]);
  const v = new Verbindung({ basis: "", token: "mh1_x", fetch: f });
  const s = await titelSeite(v, { suche: "die hard", limit: 2 });
  assert.equal(aufrufe[0].url, "/api/v1/titel?suche=die%20hard&limit=2");
  assert.equal(aufrufe[0].headers.Authorization, "Bearer mh1_x");
  assert.deepEqual(s, { eintraege: [{ id: "tit-1" }], weiter: "s2", gesamt: 3 });
  assert.equal(v.url("/api/v1/dateien/d/hls/master.m3u8?zugang=z"), "/api/v1/dateien/d/hls/master.m3u8?zugang=z");
});

test("G1: Hauptversion 1 verlangt", async () => {
  const gut = attrappe([["GET", /\/server$/, 200, { protokoll_versionen: ["1.0.0-rc.1"] }]]);
  await new Verbindung({ fetch: gut.f, token: "t" }).pruefeServer();
  assert.equal(gut.aufrufe[0].headers.Authorization, undefined, "GET /server ohne Token");
  const neu = attrappe([["GET", /\/server$/, 200, { protokoll_versionen: ["2.0.0"] }]]);
  await assert.rejects(new Verbindung({ fetch: neu.f }).pruefeServer(), /nur 1\.x/);
});

test("G3/G4: Fehler nach code, Retry-After, Verbindungsfehler", async () => {
  const { f } = attrappe([
    ["GET", /\/titel/, 401, { code: "nicht_angemeldet", status: 401, detail: "Token unbekannt" }],
    ["POST", /\/pairing$/, 429, { code: "zu_viele_anfragen", status: 429 }, { "retry-after": "30" }],
  ]);
  const v = new Verbindung({ fetch: f });
  await assert.rejects(titelSeite(v), (e) => e instanceof ProtokollFehler && e.code === "nicht_angemeldet" && /neu koppeln/.test(e.hinweis));
  await assert.rejects(kopplungAnfragen(v, {}), (e) => e.retryAfter === 30 && /30 s/.test(e.hinweis));
  const kaputt = new Verbindung({ fetch: async () => { throw new TypeError("Load failed"); } });
  await assert.rejects(titelSeite(kaputt), (e) => e instanceof VerbindungsFehler && /CORS/.test(e.hinweis));
});

test("Kopplung: Anfrage nach Schema, Entkoppeln vertraegt 401", async () => {
  const { f, aufrufe } = attrappe([
    ["POST", /\/pairing$/, 201, { id: "p1", status: "wartet", gueltig_bis: "2026-11-09T00:05:00Z" }],
    ["DELETE", /\/tokens\/tok-1$/, 401, { code: "nicht_angemeldet" }],
  ]);
  const v = new Verbindung({ fetch: f });
  await kopplungAnfragen(v, { geraetName: "x".repeat(80), faehigkeiten: { container: ["hls"], video: ["h264"], audio: ["aac"] } });
  const k = JSON.parse(aufrufe[0].body);
  assert.equal(k.geraet_name.length, 64);
  assert.equal(k.geraet_art, "web");
  assert.equal(k.plattform, "web");
  assert.deepEqual(Object.keys(k).sort(), ["client", "faehigkeiten", "geraet_art", "geraet_name", "plattform"]);
  assert.equal(await entkoppeln(v, "tok-1"), true);
});

test("Kapitel: Pfad fehlt -> null, Objekt fehlt -> []", async () => {
  const { f } = attrappe([["GET", /dat-2\/kapitel/, 404, { code: "nicht_gefunden", detail: "Datei dat-2 gibt es nicht" }]]);
  const v = new Verbindung({ fetch: f });
  assert.equal(await kapitel(v, "dat-1"), null);
  assert.deepEqual(await kapitel(v, "dat-2"), []);
});

test("Fortschritt: 404 ist null, 409 liefert aktuell", async () => {
  const { f, aufrufe } = attrappe([
    ["PUT", /fortschritt\/tit-1$/, 409, { code: "fortschritt_veraltet", aktuell: { position: 99 } }],
  ]);
  const v = new Verbindung({ fetch: f });
  assert.equal(await fortschrittLesen(v, "tit-1"), null);
  const r = await fortschrittSetzen(v, "tit-1", { position: 12.345, dauer: 6721.04, dateiId: "dat-1", zeit: new Date("2026-11-09T00:00:00.5Z") });
  assert.deepEqual(r, { veraltet: true, stand: { position: 99 } });
  assert.deepEqual(JSON.parse(aufrufe.at(-1).body), { position: 12.3, dauer: 6721, datei_id: "dat-1", geaendert_am: "2026-11-09T00:00:00Z" });
});

test("Merkliste: lesen, merken, vergessen; 404 heisst nicht gemerkt oder alter Server", async () => {
  const { f, aufrufe } = attrappe([
    ["GET", /listen\/merkliste\?/, 200, { eintraege: [{ titel_id: "tit-1", liste: "merkliste", hinzugefuegt_am: "2026-11-09T10:00:00Z", titel: { id: "tit-1", titel: "Alien", gemerkt: true } }], weiter: null }],
    ["GET", /listen\/merkliste\/tit-1$/, 200, { titel_id: "tit-1", liste: "merkliste" }],
    ["PUT", /listen\/merkliste\/tit%2F2$/, 201, { titel_id: "tit/2", liste: "merkliste" }],
    ["DELETE", /listen\/merkliste\/tit-1$/, 204, null],
  ]);
  const v = new Verbindung({ fetch: f });
  const l = await merklisteLesen(v, { limit: 10 });
  assert.equal(l.eintraege[0].titel.titel, "Alien");
  assert.match(aufrufe[0].url, /\/api\/v1\/listen\/merkliste\?limit=10$/);
  assert.equal(await istGemerkt(v, "tit-1"), true);
  assert.equal(await istGemerkt(v, "tit-9"), false);
  assert.equal((await merken(v, "tit/2")).titel_id, "tit/2");
  await vergessen(v, "tit-1");
  assert.equal(aufrufe.at(-1).method, "DELETE");
  const alt = new Verbindung({ fetch: attrappe([]).f });
  assert.equal(await merklisteLesen(alt), null);
});

test("Profile: laden mit aktivem Profil, Anzeige, Wechsel mit PIN; alter Server ohne /profile", async () => {
  const { f, aufrufe } = attrappe([
    ["GET", /\/profile$/, 200, { eintraege: [
      { id: "pro-1", name: "Familie", standard: true, pin_gesetzt: false, angelegt_am: "2026-11-09T10:00:00Z" },
      { id: "pro-2", name: "Kinder", fsk: 12, standard: false, pin_gesetzt: true, angelegt_am: "2026-11-09T10:00:00Z" }] }],
    ["GET", /\/ich$/, 200, { token_id: "tok-1", name: "Web", rechte: ["lesen", "steuern"], profil_id: "pro-1" }],
    ["PATCH", /\/ich$/, 200, { token_id: "tok-1", name: "Web", rechte: ["lesen", "steuern"], profil_id: "pro-2" }],
  ]);
  const v = new Verbindung({ fetch: f });
  const p = await profileLaden(v);
  assert.equal(p.aktiv, "pro-1");
  assert.deepEqual(p.profile.map(profilText), ["Familie", "Kinder (ab 12, PIN)"]);
  assert.equal((await profilWechseln(v, "pro-2", "1234")).profil_id, "pro-2");
  assert.deepEqual(JSON.parse(aufrufe.at(-1).body), { profil_id: "pro-2", pin: "1234" });
  assert.equal(await profileLaden(new Verbindung({ fetch: attrappe([]).f })), null);
});

test("Versatz: lesen, 404 ist null, Anzeige nur der Werte ungleich 0", async () => {
  const { f } = attrappe([["GET", /dat-1\/versatz$/, 200, { datei_id: "dat-1", ton_ms: -120, untertitel_ms: 500 }]]);
  const v = new Verbindung({ fetch: f });
  const x = await versatzLesen(v, "dat-1");
  assert.equal(versatzText(x), "Ton −120 ms · Untertitel +500 ms");
  assert.equal(await versatzLesen(v, "dat-2"), null);
  assert.equal(versatzText({ ton_ms: 0, untertitel_ms: 40 }), "Untertitel +40 ms");
  assert.equal(versatzText({ ton_ms: 0, untertitel_ms: 0 }), "");
  assert.equal(versatzText(null), "");
});

test("Melder: hoechstens eine Meldung je Sekunde, Takt ohne Bewegung schweigt", async () => {
  const { f, aufrufe } = attrappe([["PUT", /fortschritt/, 200, { position: 1 }]]);
  let t = 10_000, pos = 5;
  const m = new FortschrittMelder({ verbindung: new Verbindung({ fetch: f }), titelId: "tit-1", stand: () => ({ position: pos, dauer: 100 }), uhr: () => t });
  await m.melde("pause");
  await m.melde("sprung");
  assert.equal(aufrufe.length, 1);
  t += 2000;
  await m.melde("takt");
  assert.equal(aufrufe.length, 1, "Takt ohne Bewegung");
  pos = 20;
  await m.melde("takt");
  assert.equal(aufrufe.length, 2);
  await m.melde("ende", { erzwingen: true });
  assert.equal(aufrufe.length, 3);
});

test("W1: Faehigkeiten aus Laufzeitabfragen (Safari-artig)", () => {
  const ja = new Set(["application/vnd.apple.mpegurl", "video/mp4", 'video/mp4; codecs="avc1.640029, mp4a.40.2"',
    'video/mp4; codecs="avc1.640029"', 'video/mp4; codecs="hvc1.1.6.L120.90"', 'video/mp4; codecs="hvc1.2.4.L153.B0"',
    'audio/mp4; codecs="mp4a.40.2"', 'audio/mp4; codecs="ac-3"', 'audio/mp4; codecs="ec-3"', 'audio/mp4; codecs="flac"']);
  const r = ermittleFaehigkeiten({ canPlayType: (t) => (ja.has(t) ? "maybe" : ""), hdrBildschirm: true });
  assert.deepEqual(r.faehigkeiten.container, ["mp4", "hls"]);
  assert.deepEqual(r.faehigkeiten.video, ["h264", "hevc"]);
  assert.deepEqual(r.faehigkeiten.audio, ["aac", "ac3", "eac3", "flac"]);
  assert.deepEqual(r.faehigkeiten.hdr, ["sdr", "hdr10", "hlg"]);
  assert.equal(r.kannHls, true);
});

test("W1: Chrome-artig ohne natives HLS, MSE nur als Befund", () => {
  const nativ = new Set(["video/mp4", 'video/mp4; codecs="avc1.640029, mp4a.40.2"', 'video/mp4; codecs="avc1.640029"', 'audio/mp4; codecs="mp4a.40.2"']);
  const r = ermittleFaehigkeiten({ canPlayType: (t) => (nativ.has(t) ? "probably" : ""), isTypeSupported: () => true, hdrBildschirm: false });
  assert.deepEqual(r.faehigkeiten.container, ["mp4"]);
  assert.deepEqual(r.faehigkeiten.audio, ["aac"]);
  assert.deepEqual(r.faehigkeiten.hdr, ["sdr"]);
  assert.equal(r.kannHls, false);
  assert.equal(r.befund['audio/mp4; codecs="ac-3"'].mse, true);
});

test("W2/W5: Angebot fuer <video> waehlen", () => {
  const antwort = { angebote: [
    { rang: 1, protokoll: "range", container: "mkv", art: "original" },
    { rang: 2, protokoll: "hls", container: "hls", art: "remux" },
    { rang: 3, protokoll: "range", container: "mp4", art: "umwandlung" },
  ] };
  assert.equal(waehleAngebot(antwort, { kannHls: true, kannMp4: true }).angebot.rang, 2);
  const ohneHls = waehleAngebot(antwort, { kannHls: false, kannMp4: true });
  assert.equal(ohneHls.angebot.rang, 3);
  assert.deepEqual(ohneHls.uebersprungen.map((a) => a.rang), [1, 2]);
  assert.equal(waehleAngebot({ angebote: [] }, { kannHls: true, kannMp4: true }).angebot, null);
  assert.deepEqual(erklaereAblehnung({ abgelehnt: [{ datei_id: "d", gruende: [{ code: "video_codec", text: "MPEG-2" }] }], vorschlag: { text: "Umwandeln?" } }),
    ["d: MPEG-2", "Vorschlag: Umwandeln?"]);
});

test("W8: Tonspur nach Sprache, BCP 47 gegen ISO 639-2", () => {
  assert.equal(hauptsprache("de-DE"), "de");
  assert.equal(hauptsprache("ger"), "de");
  assert.equal(hauptsprache("deu"), "de");
  const spuren = [{ language: "en" }, { language: "fr" }, { language: "de" }];
  assert.equal(besteSpur(spuren, ["de", "en"]), 2);
  assert.equal(besteSpur(spuren, ["ja"]), -1);
  assert.deepEqual(sprachenDesBrowsers({ languages: ["de-DE", "de", "en-US"] }), ["de", "en"]);
});

test("Kandidaten der Pruefliste mit Bild, Jahr und Gruenden (Server-Sitzung 54)", () => {
  const eintrag = { kandidaten: [
    { tmdb_id: 865, titel: "Running Man", originaltitel: "The Running Man", jahr: 1987, punkte: 1, quelle: "tmdb",
      bild: "/api/v1/titel/tit-12/kandidaten/tmdb-865/bild",
      gruende: [{ text: "Titel gleich", text_code: "kandidat_titel_gleich" },
        { text: "Jahr 1987 wie erwartet", text_code: "kandidat_jahr_gleich", text_werte: { jahr: 1987 } }] },
    { wikidata_id: "Q9", titel: "Running Man", punkte: 0.304 },
  ] };
  const [a, b] = kandidatZeilen(eintrag, "de");
  assert.deepEqual(a, { titel: "Running Man", jahr: 1987, originaltitel: "The Running Man", prozent: 100, quelle: "tmdb",
    kennung: "tmdb 865", bild: "/api/v1/titel/tit-12/kandidaten/tmdb-865/bild", gruende: ["Titel gleich", "Jahr 1987 wie erwartet"] });
  // aelterer Server: ohne quelle, bild, gruende
  assert.deepEqual(b, { titel: "Running Man", jahr: null, originaltitel: null, prozent: 30, quelle: "wikidata", kennung: "Q9", bild: null, gruende: [] });
  assert.deepEqual(kandidatZeilen({}), []);
});

test("Pruefliste mit gleichen Filmen und Entscheidung", async () => {
  const gruppe = { titel: [{ id: "tit-30", titel: "Blade Runner" }, { id: "tit-31", titel: "Blade Runner Final Cut" }], tmdb_id: 78, grund: "Gleiche TMDB-ID 78" };
  const { f, aufrufe } = attrappe([
    ["GET", /\/api\/v1\/pruefen/, 200, { eintraege: [], gesamt: 0, gleiche_filme: [gruppe] }],
    ["POST", /\/api\/v1\/pruefen\/gleiche-filme$/, 200, { entscheidung: "zusammenlegen", bleibt: "tit-30", entfernt: ["tit-31"] }],
  ]);
  const v = new Verbindung({ basis: "", token: "mh1_x", fetch: f });
  const p = await pruefliste(v, { limit: 1 });
  assert.deepEqual(p.gleicheFilme, [gruppe]);
  const r = await gleicheFilmeEntscheiden(v, ["tit-30", "tit-31"], "zusammenlegen");
  assert.equal(r.bleibt, "tit-30");
  assert.equal(aufrufe[1].method, "POST");
  assert.deepEqual(JSON.parse(aufrufe[1].body), { titel: ["tit-30", "tit-31"], entscheidung: "zusammenlegen" });
});

import { meldungstext, feldtext, KATALOGE, oberflaechensprache } from "../kern/meldungen.js";
import { readFileSync } from "node:fs";

test("Meldungen: Code mit Werten, deutscher Text als Rueckfall", () => {
  assert.equal(meldungstext("titel_unbekannt", { titel_id: "tit-9" }, "Titel tit-9 gibt es nicht.", "en"), "Title tit-9 does not exist.");
  assert.equal(meldungstext("titel_unbekannt", { titel_id: "tit-9" }, "Titel tit-9 gibt es nicht.", "de"), "Titel tit-9 gibt es nicht.");
  assert.equal(meldungstext("neu_beim_server", {}, "Deutsch", "en"), "Deutsch");
  // Teilmeldung: Grund eines Feldfehlers mit eigenem Code
  const feld = { feld: "jahr", meldung: "1870 bis 2100", meldung_code: "bereich", meldung_werte: { von: 1870, bis: 2100 } };
  assert.equal(meldungstext("feld_ungueltig", feld, "Feld jahr: 1870 bis 2100", "en"), "Field jahr: 1870 to 2100");
  assert.equal(meldungstext("feld_ungueltig", { ...feld, meldung_code: "neu" }, "x", "en"), "Field jahr: 1870 bis 2100");
  assert.equal(meldungstext("kein_ton_abspielbar", { codecs: ["dts", "truehd"] }, "x", "en"), "No audio track can be played (dts, truehd)");
  assert.equal(meldungstext("vorschlag_unbestaetigt", { herkunft: "tmdb", vertrauen: 72 }, "x", "en"), "Suggestion (source tmdb), not confirmed, confidence 72 %");
  assert.equal(feldtext({ grund: "Nur Dateiname bekannt", grund_code: "nur_dateiname" }, "grund", "en"), "Only the file name is known");
  assert.equal(oberflaechensprache(["en-GB", "de"]), "en");
  assert.equal(oberflaechensprache([]), "de");
});

test("Meldungen: jeder Code des Protokolls hat eine englische Vorlage mit denselben Werten", () => {
  const swift = readFileSync(new URL("../../../FilmhortProtokoll/Sources/FilmhortProtokoll/Meldung.swift", import.meta.url), "utf8");
  const deutsch = [...swift.matchAll(/^\s*"([a-z_]+)": "(.*)",$/gm)];
  assert.ok(deutsch.length > 50);
  for (const [, code, vorlage] of deutsch) {
    const en = KATALOGE.en[code];
    assert.ok(en, `${code} fehlt`);
    const namen = (t) => [...t.matchAll(/\{([a-z_]+)\}/g)].map((m) => m[1]).sort().join(",");
    assert.equal(namen(en), namen(vorlage), code);
  }
});

test("Fehler mit detail_code", () => {
  const e = new ProtokollFehler(404, { code: "nicht_gefunden", detail: "Unbekannter Pfad /x", detail_code: "pfad_unbekannt", detail_werte: { pfad: "/x" } });
  assert.equal(e.detailCode, "pfad_unbekannt");
  assert.ok(e.pfadFehlt);
  const f = new ProtokollFehler(404, { code: "nicht_gefunden", detail: "Titel tit-1 gibt es nicht.", detail_code: "titel_unbekannt", detail_werte: { titel_id: "tit-1" } });
  assert.ok(!f.pfadFehlt);
});

test("Metadaten als Zeilen der Detailseite", () => {
  const z = metadatenZeilen({
    textsprache: "ger", beschreibung: "Film von Andrew Niccol (1997)", genres: ["Filmdrama", "Science-Fiction-Film"],
    laufzeit: 6060, erscheinungsdatum: "1997-09-07", regie: ["Andrew Niccol"], besetzung: ["Ethan Hawke", "Uma Thurman"],
    fsk: 12, imdb_id: "tt0119177", quellen: ["wikidata"],
  });
  const m = Object.fromEntries(z);
  assert.equal(m.Genres, "Filmdrama, Science-Fiction-Film");
  assert.equal(m.Laufzeit, "1 h 41 min");
  assert.equal(m.Erschienen, "7.9.1997");
  assert.equal(m.FSK, "ab 12");
  assert.equal(m.Handlung, undefined);
  assert.deepEqual(metadatenZeilen(null), []);
  assert.equal(Object.fromEntries(metadatenZeilen({ fsk: 0 })).FSK, "ohne Altersbeschränkung");
  assert.equal(dauerText(2880), "48 min");
  assert.equal(datumText("1999"), "1999");
});

test("Genres und Filter in der Abfrage, aelterer Server ohne /genres", async () => {
  const { f, aufrufe } = attrappe([
    ["GET", /\/api\/v1\/genres/, 200, { eintraege: [{ id: "Q130232", name: "Filmdrama", anzahl: 2 }], sprache: "ger" }],
    ["GET", /\/api\/v1\/titel\?/, 200, { eintraege: [], gesamt: 0 }],
  ]);
  const v = new Verbindung({ basis: "", token: "mh1_x", fetch: f });
  assert.deepEqual(await genres(v), [{ id: "Q130232", name: "Filmdrama", anzahl: 2 }]);
  await titelSeite(v, { genre: "Q130232", sortierung: "-jahr" });
  assert.match(aufrufe.at(-1).url, /genre=Q130232/);
  assert.match(aufrufe.at(-1).url, /sortierung=-jahr/);
  const alt = attrappe([]);
  assert.deepEqual(await genres(new Verbindung({ basis: "", token: "t", fetch: alt.f })), []);
});

test("Genre-Familien: Auswahl mit Sonstiges, Detail mit Familien", () => {
  const g = [
    { id: "drama", name: "Drama", anzahl: 3, genres: [{ id: "Q130232", name: "Filmdrama", anzahl: 2 }, { id: "Q1366112", name: "Dramaserie", anzahl: 1 }] },
    { id: "sonstiges", name: "Sonstiges", anzahl: 1, genres: [{ id: "Q23653", name: "Anthologieserie", anzahl: 1 }] },
  ];
  assert.deepEqual(genreAuswahl(g).map((x) => x.wert), ["drama", "sonstiges", "Q23653"]);
  assert.equal(genreAuswahl(g)[2].text, "\u00a0\u00a0Anthologieserie (1)");
  assert.deepEqual(genreAuswahl([{ id: "Q130232", name: "Filmdrama", anzahl: 2 }]), [{ wert: "Q130232", text: "Filmdrama (2)" }]);
  const m = Object.fromEntries(metadatenZeilen({ genres: ["Filmdrama", "Anthologieserie"], familien: [{ id: "drama", name: "Drama" }, { id: "sonstiges", name: "Sonstiges" }] }));
  assert.equal(m.Genres, "Drama");
  assert.equal(m["Genres (Wikidata)"], "Filmdrama, Anthologieserie");
});

test("Bild mit Token als Blob, 404 ist null, JSON statt Bild ist null", async () => {
  const aufrufe = [];
  const f = async (url, init = {}) => {
    aufrufe.push({ url, ...init });
    if (url.endsWith("/tit-1/bilder/hintergrund")) return new Response(new Uint8Array([0x89, 0x50]), { status: 200, headers: { "content-type": "image/png" } });
    if (url.endsWith("/tit-3/bilder/hintergrund")) return new Response("{}", { status: 200, headers: { "content-type": "application/json" } });
    return new Response(JSON.stringify({ code: "nicht_gefunden" }), { status: 404, headers: { "content-type": "application/problem+json" } });
  };
  const v = new Verbindung({ basis: "", token: "mh1_x", fetch: f });
  const b = await v.bild("/api/v1/titel/tit-1/bilder/hintergrund");
  assert.equal(b.type, "image/png");
  assert.equal(b.size, 2);
  assert.equal(aufrufe[0].headers.Authorization, "Bearer mh1_x");
  assert.equal(aufrufe[0].url, "/api/v1/titel/tit-1/bilder/hintergrund");
  assert.equal(await v.bild("/api/v1/titel/tit-2/bilder/hintergrund"), null);
  assert.equal(await v.bild("/api/v1/titel/tit-3/bilder/hintergrund"), null);
});

test("Poster: Herkunft entscheidet ueber Einpassen, Bildnachweis mit Urheber, Lizenz und Quelle", () => {
  const nachweis = { quelle: "commons", seite: "https://commons.wikimedia.org/wiki/File:Sol%20Levante%20title%20card.png",
    lizenz: "CC BY 4.0", lizenz_url: "https://creativecommons.org/licenses/by/4.0", urheber: "Akira Saitoh, Production I.G, Netflix" };
  const k = posterAnzeige({ poster: "/api/v1/titel/tit-1171/bilder/poster", poster_herkunft: "kandidat", poster_nachweis: nachweis });
  assert.equal(k.pfad, "/api/v1/titel/tit-1171/bilder/poster");
  assert.equal(k.eingepasst, true);
  assert.deepEqual(k.nachweis, [
    { art: "urheber", text: "Akira Saitoh, Production I.G, Netflix", adresse: null },
    { art: "lizenz", text: "CC BY 4.0", adresse: "https://creativecommons.org/licenses/by/4.0" },
    { art: "quelle", text: "Wikimedia Commons", adresse: nachweis.seite },
  ]);
  // Bild aus dem Film: quer, also eingepasst; Plakat, Serienposter, unbekannte Herkunft und aeltere Server: wie ein Plakat
  assert.equal(posterAnzeige({ poster: "/p", poster_herkunft: "vorschaubild" }).eingepasst, true);
  for (const h of ["abgleich", "serie", "eigenes_bild", undefined, 7]) {
    const a = posterAnzeige({ poster: "/p", poster_herkunft: h });
    assert.equal(a.eingepasst, false, String(h));
    assert.equal(a.nachweis, null);
  }
  assert.equal(posterAnzeige({ poster: "/p", poster_herkunft: 7 }).herkunft, null);
  // ohne Poster kein Bild, auch wenn Herkunft und Nachweis da stehen
  assert.equal(posterAnzeige({ poster: null, poster_herkunft: "kandidat", poster_nachweis: nachweis }), null);
  assert.equal(posterAnzeige(null), null);
  assert.equal(posterAnzeige({}), null);
});

test("Bildnachweis: nur https wird ein Link, fehlende Angaben fallen weg, die Seite bleibt", () => {
  // Abgleich vor Stand 12 oder Commons nicht erreichbar: nur Quelle und Seite
  assert.deepEqual(bildNachweis({ quelle: "commons", seite: "https://commons.wikimedia.org/wiki/File:X.png" }),
    [{ art: "quelle", text: "Wikimedia Commons", adresse: "https://commons.wikimedia.org/wiki/File:X.png" }]);
  // fremde Schemata und Adressen mit Leerraum nie als Link
  const b = bildNachweis({ quelle: "commons", seite: "javascript:alert(1)", lizenz: "CC BY-SA 4.0", lizenz_url: "http://example.org/l", urheber: "  Kky " });
  assert.deepEqual(b, [
    { art: "urheber", text: "Kky", adresse: null },
    { art: "lizenz", text: "CC BY-SA 4.0", adresse: null },
    { art: "quelle", text: "Wikimedia Commons", adresse: null },
  ]);
  assert.equal(bildNachweis({ quelle: "commons", seite: "https://a.example/x y" })[0].adresse, null);
  // offene Werteliste der Quelle: unbekannte Werte woertlich, Umwandler als Text
  assert.equal(bildNachweis({ quelle: "eigenes" })[0].text, "eigenes");
  assert.equal(bildNachweis({ quelle: "umwandler" })[0].text, "Bild aus dem Film");
  assert.equal(bildNachweis({ quelle: "tmdb", urheber: 5, lizenz: "" }).length, 1);
  // TMDB mit Nennung (Server-Sitzung 65): der Satz als eigener Teil, nie als Link
  const n = "This product uses the TMDB API but is not endorsed or certified by TMDB.";
  assert.deepEqual(bildNachweis({ quelle: "tmdb", seite: "https://www.themoviedb.org/", nennung: ` ${n} ` }), [
    { art: "quelle", text: "TMDB", adresse: "https://www.themoviedb.org/" },
    { art: "nennung", text: n, adresse: null },
  ]);
  assert.equal(bildNachweis({ quelle: "tmdb", nennung: 3 }).length, 1);
  assert.equal(bildNachweis({ seite: "https://a.example/b" })[0].text, "Seite des Bildes");
  assert.equal(bildNachweis(null), null);
  assert.equal(bildNachweis("commons"), null);
  assert.equal(bildNachweis({}), null);
});

test("trefferHinweis: Ort des Treffers, Titeltreffer und unbekannte Werte ohne Hinweis", () => {
  assert.equal(trefferHinweis("besetzung"), "Besetzung");
  assert.equal(trefferHinweis("tippfehler"), "ähnlich geschrieben");
  for (const g of ["titel", "titel_anfang", "titel_woerter", "titel_teilwort", "neu_in_v2", undefined]) assert.equal(trefferHinweis(g), null);
});
