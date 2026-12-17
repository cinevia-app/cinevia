// Einrichtung (Server-Sitzung 31): node --test test/*.test.mjs (Node 20+, keine Pakete)
// Seit Server-Sitzung 53 dazu am Ende der ganze erste Weg eines Kunden im echten Browser (Ende zu Ende, braucht
// playwright-core wie barrierefrei.test.mjs; ohne wird nur dieser Teil uebersprungen).
import { test } from "node:test";
import assert from "node:assert/strict";
import { setzeSprache, t as text } from "../kern/sprache.js";
setzeSprache("de");   // die Erwartungen hier sind deutsch; Englisch in test/sprache.test.mjs

import { Verbindung, ProtokollFehler } from "../kern/verbindung.js";
import {
  einrichtungOffen, einrichten, laufwerke, laufwerkZeile, vorschlagsListe, auswahlBereinigen, abgedeckt, quellenAnlegen,
  wartendeKopplungen, kopplungZeile, umwandlerZeilen, einlesenStand, verschwundeneKopplungen, kopplungEnde,
  sicherungsVorschlaege, sicherungsAenderung,
} from "../kern/einrichtung.js";

function attrappe(regeln) {
  const aufrufe = [];
  const f = async (url, init = {}) => {
    aufrufe.push({ url, ...init });
    const r = regeln.find(([m, re, , , bed]) => m === (init.method || "GET") && re.test(url) && (!bed || bed(init)));
    if (!r) return new Response(JSON.stringify({ code: "nicht_gefunden", status: 404 }), { status: 404, headers: { "content-type": "application/problem+json" } });
    const [, , status, koerper] = r;
    return new Response(koerper === null ? null : JSON.stringify(koerper), {
      status, headers: { "content-type": status >= 400 ? "application/problem+json" : "application/json" },
    });
  };
  return { f, aufrufe };
}

const LAUFWERKE = { eintraege: [
  { pfad: "/srv/filmhort/Filme", dateisystem: "ext4", groesse: 2e12, frei: 1.2e12, ist_quelle: false, vorschlaege: [
    { pfad: "/srv/filmhort/Filme", videos: 40, ist_quelle: false },
    { pfad: "/srv/filmhort/Filme/Serien", videos: 30, ist_quelle: false },
    { pfad: "/srv/filmhort/Filme/Kino", videos: 10, ist_quelle: false }] },
  { pfad: "/mnt/nas", dateisystem: "nfs4", groesse: 8e12, frei: 1e12, ist_quelle: false, vorschlaege: [
    { pfad: "/mnt/nas/Video", videos: 5, ist_quelle: true }] },
  { pfad: "/media/leer", dateisystem: "exfat", groesse: 6.4e10, frei: 6.4e10, ist_quelle: false, vorschlaege: [] },
] };

test("Stand offen oder fertig aus /server", () => {
  assert.equal(einrichtungOffen({ einrichtung: "offen" }), true);
  assert.equal(einrichtungOffen({ einrichtung: "fertig" }), false);
  assert.equal(einrichtungOffen({}), false, "aelterer Server ohne Feld: wie bisher koppeln");
  assert.equal(einrichtungOffen(null), false);
});

test("einrichten: ohne Token, Name gekuerzt; 403 nur_lokales_netz und 409 kommen als ProtokollFehler", async () => {
  const { f, aufrufe } = attrappe([
    ["POST", /\/einrichtung$/, 201, { token: "mh1_neu", token_id: "tok-2", name: "Browser", rechte: ["lesen", "verwalten"] },
      (i) => JSON.parse(i.body).name === "Browser"],
    ["POST", /\/einrichtung$/, 409, { type: "about:blank", title: "Conflict", status: 409, code: "schon_eingerichtet", detail: "schon eingerichtet" },
      (i) => JSON.parse(i.body).name === "Zweiter"],
    ["POST", /\/einrichtung$/, 403, { type: "about:blank", title: "Forbidden", status: 403, code: "nur_lokales_netz", detail_code: "nur_lokales_netz",
      detail_werte: { adresse: "203.0.113.9" }, detail: "nicht aus dem eigenen Netz" }],
  ]);
  const v = new Verbindung({ token: "alt", fetch: f });
  const r = await einrichten(v, "  Browser  ");
  assert.equal(r.token, "mh1_neu");
  assert.equal(aufrufe[0].url, "/api/v1/einrichtung");
  assert.equal(aufrufe[0].headers?.authorization ?? aufrufe[0].headers?.Authorization, undefined, "ohne Token");
  await assert.rejects(einrichten(v, "Zweiter"), (e) => e instanceof ProtokollFehler && e.code === "schon_eingerichtet" && e.status === 409);
  await assert.rejects(einrichten(v, "Fremd"), (e) => e instanceof ProtokollFehler && e.code === "nur_lokales_netz" && e.detailWerte?.adresse === "203.0.113.9");
  await assert.rejects(einrichten(v, "   "), /Namen/);
  const lang = "x".repeat(80);
  await einrichten(v, lang).catch(() => {});
  assert.equal(JSON.parse(aufrufe.at(-1).body).name.length, 64);
});

test("Laufwerke: Zeile, Vorschlaege mit Vorwahl, schon Quelle nicht vorgewaehlt", async () => {
  const { f } = attrappe([["GET", /\/einrichtung\/laufwerke$/, 200, LAUFWERKE]]);
  const v = new Verbindung({ token: "t", fetch: f });
  const lw = await laufwerke(v);
  assert.equal(lw.length, 3);
  assert.equal(laufwerkZeile(lw[0]), "/srv/filmhort/Filme · 2,00 TB, 1,20 TB frei · ext4");
  assert.equal(laufwerkZeile({ pfad: "/home/pi/Filme", dateisystem: "ordner" }), "/home/pi/Filme");
  const vs = vorschlagsListe(lw);
  assert.deepEqual(vs.map((x) => [x.pfad, x.gewaehlt]), [
    ["/srv/filmhort/Filme", true], ["/srv/filmhort/Filme/Serien", false], ["/srv/filmhort/Filme/Kino", false], ["/mnt/nas/Video", false]]);
  assert.equal(vs[3].ist_quelle, true);
});

test("Auswahl: Ordner in einem gewaehlten fallen weg, abgedeckt zum Ausgrauen", () => {
  assert.deepEqual(auswahlBereinigen(["/a/b", "/a", "/c", "/a", "/ab"]), ["/a", "/c", "/ab"]);
  assert.deepEqual(auswahlBereinigen(["/", "/x"]), ["/"]);
  assert.equal(abgedeckt("/a/b", ["/a"]), true);
  assert.equal(abgedeckt("/ab", ["/a"]), false);
  assert.equal(abgedeckt("/a", ["/a"]), false);
});

test("Quellen anlegen: je Pfad ein POST, Fehler halten die anderen nicht auf", async () => {
  const { f, aufrufe } = attrappe([
    ["POST", /\/quellen$/, 201, { id: "qu-Filme", name: "Filme", wurzel: "/srv/filmhort/Filme", entfernbar: true },
      (i) => JSON.parse(i.body).pfad === "/srv/filmhort/Filme"],
    ["POST", /\/quellen$/, 409, { type: "about:blank", title: "Conflict", status: 409, code: "quelle_ueberschneidung", detail_code: "quelle_ueberschneidung",
      detail_werte: { pfad: "/mnt/nas", quelle_id: "qu-nas" }, detail: "ueberschneidet" }],
  ]);
  const v = new Verbindung({ token: "t", fetch: f });
  const r = await quellenAnlegen(v, ["/srv/filmhort/Filme/Kino", "/srv/filmhort/Filme", "/mnt/nas"]);
  assert.deepEqual(aufrufe.map((a) => JSON.parse(a.body).pfad), ["/srv/filmhort/Filme", "/mnt/nas"], "Kino liegt in Filme");
  assert.deepEqual(r.angelegt.map((q) => q.id), ["qu-Filme"]);
  assert.equal(r.fehler.length, 1);
  assert.equal(r.fehler[0].pfad, "/mnt/nas");
  assert.equal(r.fehler[0].fehler.code, "quelle_ueberschneidung");
});

test("Wartende Kopplungen: Code in Dreiergruppen, Art, Restzeit", async () => {
  const { f, aufrufe } = attrappe([["GET", /\/pairing$/, 200, { eintraege: [
    { id: "pair-1", status: "wartet", code: "025812", geraet_name: "Wohnzimmer", geraet_art: "tv", plattform: "tvos", gueltig_bis: "2026-11-10T12:05:00Z" }] }]]);
  const v = new Verbindung({ token: "t", fetch: f });
  const l = await wartendeKopplungen(v);
  assert.equal(aufrufe[0].url, "/api/v1/pairing");
  assert.deepEqual(kopplungZeile(l[0], { jetzt: new Date("2026-11-10T12:00:00Z") }),
    { geraet: "Wohnzimmer (Fernseher)", code: "025 812", gueltig: "noch 5 min" });
  assert.equal(kopplungZeile({ code: "1234567", gueltig_bis: "x" }).code, "1234567");
});

test("Umwandler-Einstellungen: fehlende Felder heissen aus", () => {
  assert.deepEqual(umwandlerZeilen({}), [["Umwandeln nur nachts", "nein, jederzeit"], ["Filme je Tag höchstens", "unbegrenzt"],
    ["Tägliche Sicherung des Katalogs", "nein"]]);
  assert.deepEqual(umwandlerZeilen({ umwandlung_nachtfenster: "23:00-06:30", umwandlung_gleichzeitig: 1, umwandlung_je_tag: 3, sicherung_taeglich: "04:00" }), [
    ["Umwandeln nur nachts", "23:00-06:30"], ["Gleichzeitig", "1"], ["Filme je Tag höchstens", "3"], ["Tägliche Sicherung des Katalogs", "ja, um 04:00"]]);
  assert.deepEqual(umwandlerZeilen(null), []);
});

test("Einlesen in der Einrichtung: laeuft, fertig erst nach neuem zuletzt, ohne Filme mit naechstem Schritt", () => {
  const vorher = "2026-11-12T05:00:00Z";
  const l = einlesenStand({ einlesen: { laeuft_seit: "2026-11-12T05:01:00Z", schritt: "technik", technik_fertig: 2, technik_gesamt: 3, zuletzt: vorher } }, { vorher, titel: 0 });
  assert.equal(l.fertig, false);
  assert.equal(l.zustand, "laeuft/technik");
  assert.match(l.text, /^Einlesen läuft: liest die Technik der Filme \(2 von 3\)\. /);
  assert.doesNotMatch(l.text, /bisher 0/);
  assert.equal(einlesenStand({ einlesen: { zuletzt: vorher } }, { vorher, titel: 0 }).zustand, "wartet", "altes zuletzt: noch nicht angefangen");
  assert.equal(einlesenStand({ einlesen: {} }, { vorher: null, titel: 0 }).fertig, false);
  const f = einlesenStand({ einlesen: { zuletzt: "2026-11-12T05:02:00Z" } }, { vorher, titel: 3 });
  assert.deepEqual([f.fertig, f.zustand], [true, "fertig"]);
  assert.match(f.text, /^Einlesen fertig: 3 Titel in der Liste\. Weiter mit Schritt 4/);
  const leer = einlesenStand({ einlesen: { zuletzt: "2026-11-12T05:02:00Z" } }, { vorher, titel: 0 });
  assert.equal(leer.zustand, "fertig/leer");
  assert.match(leer.text, /keine Filme gefunden.*anderen ankreuzen/);
  assert.equal(einlesenStand(null, { titel: 2 }).fertig, true, "aelterer Server ohne einlesen: fertig, sobald Titel da sind");
});

test("Kopplung in der Einrichtung: verschwundene erkennen, Ende in einem Satz, kein doppeltes (Browser)", () => {
  const a = { id: "pair-1", geraet_name: "Wohnzimmer", geraet_art: "tv" }, b = { id: "pair-2", geraet_name: "Browser (Chrome)", geraet_art: "web" };
  assert.deepEqual(verschwundeneKopplungen([a, b], [b]), [a]);
  assert.deepEqual(verschwundeneKopplungen([], [a]), []);
  assert.equal(kopplungEnde(a, "gekoppelt"), "Wohnzimmer (Fernseher) ist gekoppelt.");
  assert.match(kopplungEnde(a, "abgelaufen"), /abgelaufen\. Am Gerät die Kopplung neu anfragen/);
  assert.match(kopplungEnde(a, "verworfen"), /verworfen/);
  assert.equal(kopplungEnde(a, "wartet"), null);
  assert.equal(kopplungZeile(b).geraet, "Browser (Chrome)");
});

// MARK: Ende zu Ende: der erste Weg eines Kunden (Server-Sitzung 53, Auftrag 47 Punkt 2)
//
// Wegwerf-Server mit leerem Datenverzeichnis und TLS (selbst signiert wie beim Kunden), eine "Platte" mit drei kleinen
// Filmen als Suchort. Dann wie ein Kunde, NUR mit der Tastatur und mit dem, was vorgelesen wird:
//   Server finden (Adresse aus dem Log, wie sie installieren.sh nennt) -> Web-Client oeffnen -> Zugang anlegen ->
//   Ordner der Platte waehlen, Einlesen beobachten -> erstes Geraet koppeln (eigener Prozess test/einrichtung-app.mjs
//   wie die App, mit Code von der Seite) -> Titelseite -> Titel -> Abspielen; der App-Prozess ruft den ersten Stream ab.
// Gemessen wird jeder Schritt; Ziel: unter zehn Minuten ohne Einlesen. Ausgabe der Zeiten mit EINRICHTUNG_ZEIGEN=1.
// Vorausgesetzt wie in barrierefrei.test.mjs: playwright-core, Chromium, gebauter Server; BARRIEREFREI_PFLICHT=1 (CI)
// macht ein Fehlen zum Fehler. Die Platten des Rechners bleiben unberuehrt: der Test nimmt Haken anderer Laufwerke
// mit der Leertaste heraus und prueft vor "Uebernehmen", dass nur Ordner der eigenen Platte gewaehlt sind.

import { createRequire } from "node:module";
import { spawn } from "node:child_process";
import { cpSync, existsSync, mkdtempSync, mkdirSync, readFileSync, realpathSync, rmSync, openSync, writeFileSync } from "node:fs";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const repo = fileURLToPath(new URL("../../../", import.meta.url));
const pflicht = process.env.BARRIEREFREI_PFLICHT === "1";
let chromium = null, fehlt = null;
try { ({ chromium } = createRequire(import.meta.url)("playwright-core")); }
catch (e) { fehlt = `playwright-core fehlt (cd test && npm ci): ${e.message.split("\n")[0]}`; }
const programm = process.env.CINEVIA_SERVER || process.env.FILMHORT_SERVER
  || [".build/debug/cinevia-server", ".build/release/cinevia-server"].map((p) => join(repo, p)).find((p) => existsSync(p));
if (!fehlt && !programm) fehlt = "cinevia-server nicht gebaut (swift build --product cinevia-server) und CINEVIA_SERVER leer";

function freierPort() {
  return new Promise((ok, schlecht) => {
    const s = createServer().listen(0, "127.0.0.1", () => { const p = s.address().port; s.close(() => ok(p)); });
    s.on("error", schlecht);
  });
}

async function bis(bedingung, ms, was) {
  const ende = Date.now() + ms;
  let letzter = null;
  while (Date.now() < ende) {
    try { const r = await bedingung(); if (r) return r; } catch (e) { letzter = e; }
    await new Promise((r) => setTimeout(r, 200));
  }
  throw new Error(`${was}: nach ${ms} ms nicht erreicht${letzter ? ` (${letzter.message})` : ""}`);
}

// was die Live-Regionen sagen, mit Zeit (vor dem ersten Skript der Seite eingehaengt)
function horcher() {
  window.__gesagt = [];
  document.addEventListener("DOMContentLoaded", () => {
    for (const id of ["vorlesen", "vorlesen-dringend"]) {
      const r = document.getElementById(id);
      new MutationObserver(() => { const t = r.textContent.trim(); if (t) window.__gesagt.push(t); })
        .observe(r, { childList: true, characterData: true, subtree: true });
    }
  });
}

/** Regulaerer Ausdruck fuer den Text zu `schluessel` in `sprache`; `{name}` in `luecken` wird zu einem Teilmuster. */
function satz(sprache, schluessel, werte = {}, luecken = {}) {
  const marke = (n) => `\u0000${n}\u0000`;
  const roh = text(schluessel, { ...werte, ...Object.fromEntries(Object.keys(luecken).map((n) => [n, marke(n)])) }, sprache);
  let muster = roh.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  for (const [n, teil] of Object.entries(luecken)) muster = muster.replace(marke(n), teil);
  return muster;
}

// Server-Sitzung 55: einmal auf Deutsch, einmal auf Englisch (Sprache aus dem Browser, Liste 55 Punkt 4)
for (const [sprache, locale] of [["de", "de-DE"], ["en", "en-GB"]]) {
test(`Einrichtung Ende zu Ende (${sprache}): vom leeren Server zum ersten Stream, nur Tastatur und Vorlesen, unter zehn Minuten`,
  { skip: fehlt && !pflicht ? fehlt : false, timeout: 240000 }, async (t) => {
    const re = (schluessel, werte, luecken, { anfang = false, ende = false } = {}) =>
      new RegExp(`${anfang ? "^" : ""}${satz(sprache, schluessel, werte, luecken)}${ende ? "$" : ""}`);
    if (fehlt) throw new Error(fehlt);
    const zeigen = process.env.EINRICHTUNG_ZEIGEN === "1";
    const zeiten = [];
    let t0 = performance.now();
    const schritt = (name) => { const jetzt = performance.now(); zeiten.push({ name, s: (jetzt - t0) / 1000 }); t0 = jetzt; };

    // Wegwerf-Server: frisch, ohne Netz nach aussen (kein Abgleich, kein Kanal), die Platte als Suchort
    const arbeit = mkdtempSync(join(tmpdir(), "filmhort-einrichtung-"));
    let server = null, browser = null, app = null;
    t.after(async () => {
      await browser?.close().catch(() => {});
      if (app && app.exitCode === null) app.kill("SIGKILL");
      if (server && server.exitCode === null) {
        server.kill("SIGTERM");
        await Promise.race([new Promise((r) => server.once("exit", r)), new Promise((r) => setTimeout(r, 5000))]);
        if (server.exitCode === null) server.kill("SIGKILL");
      }
      rmSync(arbeit, { recursive: true, force: true });
    });
    const platte = join(arbeit, "platte");
    const fuzz = join(repo, "FilmhortKern/Tests/FilmhortKernTests/Fuzzdaten");
    mkdirSync(join(platte, "Filme/Kino"), { recursive: true });
    mkdirSync(join(platte, "Filme/Serien/Probeserie"), { recursive: true });
    cpSync(join(fuzz, "klein.mp4"), join(platte, "Filme/Kino/Probe (2001).mp4"));
    cpSync(join(fuzz, "klein.mov"), join(platte, "Filme/Kino/Zweite Probe (2002).mov"));
    cpSync(join(fuzz, "klein.ts"), join(platte, "Filme/Serien/Probeserie/Probeserie S01E01.ts"));
    const daten = join(arbeit, "daten");
    mkdirSync(daten);
    writeFileSync(join(daten, "konfiguration.json"), JSON.stringify({ abgleich: false, aktualisierungKanal: "", einrichtungSuchorte: [platte] }));
    const port = await freierPort();
    const logPfad = join(arbeit, "server.log");
    server = spawn(programm, ["starten", "--daten", daten, "--port", String(port), "--adresse", "127.0.0.1", "--ohne-bonjour"],
      { cwd: repo, stdio: ["ignore", openSync(logPfad, "w"), openSync(logPfad, "a")] });
    const log = () => readFileSync(logPfad, "utf8");

    // 1. Server finden: die Adresse nennt der Server selbst (Log; installieren.sh zeigt dieselbe Zeile). Der Name
    //    (<rechner>.local) bleibt in der Adresszeile; Chromium loest ihn hier auf 127.0.0.1 auf, das Netz des
    //    Testrechners spielt keine Rolle.
    const adresse = await bis(() => log().match(/im Browser (https:\/\/\S+\/web\/) oeffnen/)?.[1], 30000, "Logzeile mit der Adresse");
    const schluessel = log().match(/Schluessel-Kennung \(SPKI SHA-256\): (\S+)/)?.[1];
    assert.ok(schluessel, "Schluessel im Log");
    const url = new URL(adresse);
    assert.match(url.hostname, /\.local$/, "Bonjour-Name in der Adresse");
    assert.equal(url.port, String(port));
    schritt("Server finden");

    // 2. Web-Client oeffnen: der Browser warnt vor dem selbst signierten Zertifikat, der Kunde geht weiter
    browser = await chromium.launch({ args: [`--host-resolver-rules=MAP ${url.hostname} 127.0.0.1`] });
    const kontext = await browser.newContext({ locale, ignoreHTTPSErrors: true, viewport: { width: 1280, height: 900 } });
    await kontext.addInitScript(horcher);
    const seite = await kontext.newPage();
    const fehler = [];
    seite.on("pageerror", (e) => fehler.push(e.message));
    const gesagt = () => seite.evaluate(() => window.__gesagt.slice());
    const hoere = (muster, ms = 10000) => bis(async () => (await gesagt()).find((x) => muster.test(x)), ms, `vorgelesen ${muster}`)
      .catch(async (e) => assert.fail(`${e.message}; vorgelesen: ${JSON.stringify(await gesagt())}`));
    const fokus = () => seite.evaluate(() => { const e = document.activeElement; return { id: e?.id || "", tag: e?.tagName.toLowerCase(), typ: e?.type || "",
      text: (e?.labels?.[0]?.textContent || e?.textContent || "").trim().replace(/\s+/g, " "), checked: e?.checked, disabled: e?.disabled }; });
    /** Tab, bis `ziel(fokus)` stimmt; je Schritt `unterwegs(fokus)`. Hoechstens `max` Tabs (keine Falle). */
    async function tabBis(ziel, { max = 80, unterwegs = null } = {}) {
      for (let i = 0; i < max; i++) {
        await seite.keyboard.press("Tab");
        const f = await fokus();
        if (ziel(f)) return f;
        if (unterwegs) await unterwegs(f);
      }
      assert.fail(`nach ${max} Tabs nicht erreicht; Fokus ${JSON.stringify(await fokus())}`);
    }
    await seite.goto(adresse);
    await bis(() => seite.evaluate(() => window.referenzWeb?.zustand?.()?.ansicht === "einrichtung"), 15000, "Einrichtung erscheint von selbst")
      .catch((e) => assert.fail(`${e.message}; Seitenfehler: ${JSON.stringify(fehler)}`));
    schritt("Web-Client oeffnen");

    // 3. Zugang: der Fokus steht schon im Namensfeld (Vorgabe "Browser"), Enter legt an
    assert.equal((await fokus()).id, "einrichtung-name", "Fokus im Namensfeld");
    await seite.keyboard.press("Enter");
    await hoere(re("einrichtung.zugang_angelegt"));
    assert.equal(await seite.evaluate(() => document.documentElement.lang), sprache);
    await bis(async () => (await fokus()).id === "einrichtung-ordner", 5000, "Fokus auf Schritt 2");
    schritt("Zugang anlegen");

    // 4. Ordner: Laufwerke erscheinen; nur Ordner der eigenen Platte bleiben angekreuzt (Leertaste), dann Uebernehmen
    await bis(() => seite.evaluate(() => document.querySelectorAll("#einrichtung-laufwerke input[type=checkbox]").length > 0), 30000, "Laufwerke gefunden");
    const eigen = [platte, realpathSync(platte)];
    const istEigen = (text) => eigen.some((p) => text.startsWith(p));
    let eigenerHaken = false;
    await tabBis((f) => f.id === "einrichtung-uebernehmen", {
      unterwegs: async (f) => {
        if (f.typ !== "checkbox" || f.disabled) return;
        const soll = istEigen(f.text) && !eigenerHaken;   // der erste eigene (der oberste Ordner der Platte)
        if (soll) eigenerHaken = true;
        if (!!f.checked !== soll && !(istEigen(f.text) && f.checked)) await seite.keyboard.press("Space");
      },
    });
    const gewaehlt = await seite.evaluate(() => [...document.querySelectorAll("#einrichtung-laufwerke input:checked:not(:disabled)")]
      .map((b) => b.closest("label").textContent.trim()));
    assert.ok(gewaehlt.length >= 1 && gewaehlt.every(istEigen), `nur die eigene Platte gewaehlt: ${JSON.stringify(gewaehlt)}`);
    await seite.keyboard.press("Enter");
    await hoere(new RegExp(`^${satz(sprache, "einrichtung.aufgenommen", {}, { quellen: ".+" })}`));
    schritt("Ordner waehlen");

    // 5. Einlesen beobachten: die Seite sagt, wann es fertig ist und wie viele Titel da sind
    const fertig = re("ein.einlesen_fertig", { anzahl: text("ein.anzahl_titel", { anzahl: 3 }, sprache) }, {}, { anfang: true });
    await hoere(fertig, 90000);
    assert.match(await seite.locator("#einrichtung-einlesen").innerText(), fertig);
    schritt("Einlesen");

    // 6. Erstes Geraet koppeln: die "App" (eigener Prozess) fragt an, der Code erscheint auf der Seite und wird
    //    vorgelesen; der Mensch tippt ihn am Geraet ein (hier: der Test reicht ihn von der Seite an den Prozess)
    const appZeilen = [];
    app = spawn(process.execPath, [fileURLToPath(new URL("./einrichtung-app.mjs", import.meta.url)), url.origin.replace(url.hostname, "127.0.0.1"), schluessel],
      { stdio: ["pipe", "pipe", "inherit"] });
    let rest = "";
    app.stdout.on("data", (d) => { rest += d; let i; while ((i = rest.indexOf("\n")) >= 0) { appZeilen.push(JSON.parse(rest.slice(0, i))); rest = rest.slice(i + 1); } });
    const appSchritt = (name, ms = 20000) => bis(() => appZeilen.find((z) => z.schritt === name || z.schritt === "fehler"), ms, `App: ${name}`)
      .then((z) => { assert.notEqual(z.schritt, "fehler", `App: ${z.meldung}`); return z; });
    await appSchritt("angefragt");
    const wohnzimmer = `Wohnzimmer (${text("ein.art_tv", null, sprache)})`;
    const ansage = await hoere(re("einrichtung.koppeln_vorlesen", { geraet: wohnzimmer }, { code: "(\\d{3} \\d{3})" }, { anfang: true, ende: true }));
    const code = await seite.locator("#einrichtung-kopplungen .code").first().innerText();
    assert.equal(ansage.match(/Code (\d{3} \d{3})/)[1], code, "vorgelesener und sichtbarer Code gleich");
    app.stdin.write(`${code}\n`);
    await appSchritt("gekoppelt");
    await hoere(re("ein.gekoppelt", { geraet: wohnzimmer }, {}, { anfang: true, ende: true }));
    schritt("Geraet koppeln");

    // 7. Titelseite: Tab zu "Fertig, zu den Filmen", Enter; Fokus auf der Ueberschrift, Tab zum ersten Titel, Enter
    await tabBis((f) => f.id === "einrichtung-fertig");
    await seite.keyboard.press("Enter");
    await bis(() => seite.evaluate(() => window.referenzWeb.zustand().ansicht === "liste" && document.querySelectorAll("#titelliste li button").length === 3), 15000, "Titelliste mit drei Titeln");
    const erster = await tabBis((f) => f.tag === "button" && /^Probe \(2001\)/.test(f.text));
    assert.match(erster.text, /^Probe \(2001\)/);
    const name = await seite.evaluate(() => document.activeElement.textContent);
    assert.match(name, new RegExp(`\\(2001\\), ${satz(sprache, "zuordnung.offen")}$`), "Knopfname mit Trenner fuer das Vorlesen");
    await seite.keyboard.press("Enter");
    await bis(async () => (await fokus()).id === "titel-name", 10000, "Fokus auf dem Titel");
    await hoere(/^Probe$/);
    schritt("Titelseite");

    // 8. Erster Stream: im Browser Abspielen (Enter); spielt er nicht, sagt die Seite warum und wo es geht.
    //    Die App ruft ihren ersten Stream ab (Range bzw. HLS-Master, Schluessel geprueft).
    await tabBis((f) => f.id === "abspielen");
    await seite.keyboard.press("Enter");
    const browserErgebnis = await bis(() => seite.evaluate((nicht) => {
      const v = document.querySelector("#player-bereich video");
      if (!document.getElementById("player-bereich").hidden && v && v.readyState >= 2) return "spielt";
      if (document.getElementById("angebot").innerText.includes(nicht)) return "nicht abspielbar";
      return null;
    }, text("abspielen.nicht", null, sprache)), 20000, "Abspielen im Browser");
    if (browserErgebnis === "nicht abspielbar") await hoere(new RegExp(`^${satz(sprache, "abspielen.nicht")}.*${satz(sprache, "abspielen.in_der_app_kurz")}$`));
    const stream = await appSchritt("stream");
    assert.ok(stream.status === 206 || (stream.status === 200 && stream.protokoll === "hls" && stream.anfang === "#EXTM3U"),
      `erster Stream der App: ${JSON.stringify(stream)}`);
    assert.ok(stream.bytes > 0);
    schritt("Erster Stream");

    assert.deepEqual(fehler, [], "keine Skriptfehler auf der Seite");
    const ohneEinlesen = zeiten.filter((z) => z.name !== "Einlesen").reduce((s, z) => s + z.s, 0);
    const bericht = `${zeiten.map((z) => `${z.name} ${z.s.toFixed(1)} s`).join(", ")}; gesamt ohne Einlesen ${ohneEinlesen.toFixed(1)} s; `
      + `Browser: ${browserErgebnis}; App: ${stream.protokoll} ${stream.art} ${stream.status}`;
    if (zeigen) console.log(`Einrichtung Ende zu Ende (${sprache}): ${bericht}\nVorgelesen: ${JSON.stringify(await gesagt(), null, 1)}`);
    assert.ok(ohneEinlesen < 600, `unter zehn Minuten ohne Einlesen: ${bericht}`);
  });
}

test("Sicherung in der Einrichtung: Ordner auf den Platten, groesste frei zuerst, nur an Server mit sicherung_ordner", () => {
  setzeSprache("de");
  const lw = [
    { pfad: "/srv/filmhort/klein", frei: 10e9, vorschlaege: [] },
    { pfad: "/mnt/raid", frei: 3e12, vorschlaege: [] },
    { pfad: "/home/nutzer/filme", dateisystem: "ordner", vorschlaege: [] },
  ];
  const e = { umwandlung_reihenfolge: "weiterschauen", herkunft: {}, sicherung_ordner: "/var/lib/filmhort/sicherungen", sicherung_behalten: 7 };
  const v = sicherungsVorschlaege(lw, e);
  assert.deepEqual(v.map((x) => x.pfad), ["/var/lib/filmhort/sicherungen", "/mnt/raid/.cinevia-sicherung", "/srv/filmhort/klein/.cinevia-sicherung"]);
  assert.ok(v[0].jetzt && !v[1].jetzt && v[1].text.includes("frei"));
  // aelterer Server: nichts anbieten
  assert.deepEqual(sicherungsVorschlaege(lw, { umwandlung_reihenfolge: "weiterschauen", herkunft: {} }), []);
  // Aenderung: Ordner nur wenn anders, Uhrzeit geprueft
  assert.deepEqual(sicherungsAenderung(e, "/mnt/raid/.cinevia-sicherung", "03:30"),
    { aenderung: { sicherung_ordner: "/mnt/raid/.cinevia-sicherung", sicherung_taeglich: "03:30" } });
  assert.deepEqual(sicherungsAenderung({ ...e, sicherung_taeglich: "03:30" }, e.sicherung_ordner, "03:30"), { aenderung: {} });
  assert.deepEqual(sicherungsAenderung(e, e.sicherung_ordner, "25:00"), { fehler: "HH:MM" });
  // Zeile in der Uebersicht
  const z = umwandlerZeilen({ ...e, sicherung_taeglich: "03:30", sicherung_behalten: 14 });
  assert.ok(z.some(([k, w]) => k === "Sicherungsordner" && w === "/var/lib/filmhort/sicherungen (14 Stände)"));
});
