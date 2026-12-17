// Oberflaeche des Referenz-Clients. Die Protokoll-Logik steht in kern/; hier nur DOM.
// Serverdaten kommen nur ueber textContent ins Dokument (kein innerHTML).

import { Verbindung, ProtokollFehler, VerbindungsFehler, normalisiereAdresse } from "./kern/verbindung.js";
import { profileLaden, profilText, profilWechseln } from "./kern/profile.js";
import { kopplungAnfragen, kopplungBestaetigen, entkoppeln, titelSeite, titel as titelLesen, genres as genresLesen, genreAuswahl, metadatenZeilen, posterAnzeige, kapitel as kapitelLesen,
  fortschrittLesen, istGemerkt, merken, vergessen, pruefliste, gleicheFilmeEntscheiden, kandidatZeilen, versatzLesen, versatzText, trefferHinweis } from "./kern/katalog.js";
import { faehigkeitenDesBrowsers, sprachenDesBrowsers } from "./kern/faehigkeiten.js";
import { aushandeln, waehleAngebot, erklaereAblehnung, besteSpur } from "./kern/aushandeln.js";
import { FortschrittMelder } from "./kern/fortschritt.js";
import { bildspurenFuerWiedergabe, zeitplanAbwarten, erzwungeneSpur, spurText, inhaltsRechteck, lage, BildLader, untertitelSpuren } from "./kern/untertitel.js";
import { feldtext } from "./kern/meldungen.js";
import { t as tx, dezimal, sprache, setzeSprache, SPRACHEN, locale } from "./kern/sprache.js";
import { ladeVerbindung, speichereVerbindung, vergissVerbindung, ladeUntertitelWahl, speichereUntertitelWahl, ladeSprache, speichereSprache } from "./kern/speicher.js";
import { textspuren, textspurText, vorgabeTextspur, erzwungeneTextspur, wahlAus } from "./kern/textspuren.js";
import { auftraegeSeite, auftraegeUebersicht, einreihen, einreihungZeilen, wiederholbar, auftragWiederholen, auftragAbbrechen, uebersichtZeilen, auftragZeile,
  einstellungenLesen, einstellungenAendern, einstellungsWerte, einstellungsAenderung, einstellungsFormular,
  quellen, quelle, aufraeumen, verwaistZeile, linkZeile, aufraeumenZeilen, scannen, auftragLesen, offen, quelleInhalt, inhaltZeile, quelleBefunde, befundZeile, befundeKopf, serverStand, serverZeilen, ausgelastet, zeitpunktText, sicherungZeile, fortschrittZeile,
  aktualisierungLesen, aktualisierungPruefen, aktualisierungEinspielen, aktualisierungZeilen, aktualisierungZustand, einspielbar, trotzStreamAngebot,
  kanalZertifikatLesen, kanalVertrauenSetzen, kanalVertrauenEntfernen, kanalVertrauenAngebot, kanalZertifikatZeilen, fingerabdruckGruppen,
  naechsterSchritt, erkannteSpur, erkannteDatei, erkennbareSpuren, darfErkennen, eigeneRechte, untertitelErkennen, tmdbAenderung, tmdbStand } from "./kern/verwaltung.js";
import { folgeEreignisse, NeustartStand } from "./kern/ereignisse.js";
import { escapeZiel, fokusZiel, fokusWechsel, Ansager, neustartAnsage, neueKopplungen, codeVorlesen, knopfName } from "./kern/tastatur.js";
import { einrichtungOffen, einrichten, laufwerke as laufwerkeLesen, laufwerkZeile, vorschlagsListe, abgedeckt, quellenAnlegen,
  wartendeKopplungen, kopplungZeile, umwandlerZeilen, einlesenStand, verschwundeneKopplungen, kopplungEnde,
  istKopplungsAdresse, einmalLinkToken, einmalLinkTauschen, kopplungFreigeben, kannFreigeben,
  sicherungsVorschlaege, sicherungsAenderung } from "./kern/einrichtung.js";

const $ = (id) => document.getElementById(id);

const zustand = {
  ansicht: null,
  verbindung: null,
  auskunft: null,
  gespeichert: ladeVerbindung(),
  pairing: null,
  liste: { suche: "", genre: "", sortierung: "", nurGemerkt: false, eintraege: [], weiter: null, gesamt: null, laedt: false, abbruch: null },
  gleicheFilme: null,
  titel: null,
  antwort: null,
  angebot: null,
  melder: null,
  kapitel: null,
  browser: null,
  letzteMeldung: null,
  neustartIn: null,
  profile: null,
  auftraege: null,
  // Rechte des eigenen Tokens (GET /ich), fuer "Untertitel erkennen" auf der Titelseite; null = noch nicht gelesen
  rechte: null,
  erkennen: null,
  einstellungen: null,
  quelle: null,
  // Einrichtung: Laufwerke, Vorschlaege zum Ankreuzen, wartende Kopplungen, Zeitgeber fuer deren Abfrage
  einrichtung: null,
  // Bilduntertitel vom Server: Spuren der Fassung, gewaehlte Spur, Plan, Lader, sichtbare Bilder
  bildtitel: { dateiId: null, spuren: [], spur: null, auto: false, plan: null, lader: null, abbruch: null, sichtbar: [], stand: null },
  // Untertitel-Gruppe im HLS (kern/textspuren.js): hat der Nutzer in diesem Film gewaehlt, ist die Spur automatisch
  textwahl: { manuell: false, auto: false },
};

// MARK: Hilfen

function el(tag, attrs = {}, ...kinder) {
  const e = document.createElement(tag);
  for (const [k, w] of Object.entries(attrs)) {
    if (w === undefined || w === null || w === false) continue;
    if (k === "class") e.className = w;
    else if (k.startsWith("on")) e.addEventListener(k.slice(2), w);
    else e.setAttribute(k, w === true ? "" : w);
  }
  for (const k of kinder.flat()) {
    if (k === null || k === undefined || k === false) continue;
    e.append(k instanceof Node ? k : document.createTextNode(String(k)));
  }
  return e;
}

function zeige(ansicht) {
  for (const s of document.querySelectorAll(".ansicht")) s.hidden = s.id !== `ansicht-${ansicht}`;
  const vorher = zustand.ansicht;
  zustand.ansicht = ansicht;
  // Bedienung ohne Maus: beim Wechsel der Ansicht auf ihre Ueberschrift (VoiceOver liest sie vor; Tab geht von dort
  // weiter). Sonst bliebe der Fokus auf dem Knopf, der jetzt verborgen ist, und fiele an den Anfang der Seite.
  if (fokusWechsel(vorher, ansicht)) fokussiereAnsicht(ansicht);
}

function fokussiereAnsicht(ansicht) {
  const h = document.querySelector(`#${fokusZiel(ansicht)} h2`);
  if (!h) return;
  // nicht wegnehmen, wenn der Nutzer schon in der neuen Ansicht steht (etwa im Suchfeld der Liste)
  if (h.closest(".ansicht")?.contains(document.activeElement) && document.activeElement !== document.body) return;
  h.focus();
}

// MARK: Vorlesen (Server-Sitzung 43): ueber zwei unsichtbare Live-Regionen, gedrosselt in kern/tastatur.js
const ansager = new Ansager();

function sage(text, { dringend = false } = {}) {
  const t = ansager.sage(text);
  if (t) vorlesen(t, { dringend });
}

/** Text in die Live-Region schreiben; nur nach `ansager.sage` bzw. `ansager.stand`, die schon gefiltert haben. */
function vorlesen(t, { dringend = false } = {}) {
  const r = $(dringend ? "vorlesen-dringend" : "vorlesen");
  // erst leeren, dann setzen: sonst liest VoiceOver einen gleichen Text nach einer Pause nicht noch einmal
  r.textContent = "";
  setTimeout(() => { r.textContent = t; }, 50);
}

/** Fortlaufender Stand (Einlesen, Aktualisierung): vorlesen nur beim Wechsel des Zustands, sonst hoechstens alle 15 s. */
function sageStand(schluessel, zustandText, text) {
  // nicht sage(t): ansager.stand hat t schon an ansager.sage gegeben; ein zweites Mal hielte es fuer ein Doppel und
  // verwuerfe es (so wurde von Server-Sitzung 43 bis 45 kein fortlaufender Stand vorgelesen)
  const t = ansager.stand(schluessel, zustandText, text);
  if (t) vorlesen(t);
}

function melde(text, art = "info") {
  const m = $("meldung");
  zustand.letzteMeldung = text ? { text, art } : null;
  m.hidden = !text;
  m.textContent = text || "";
  m.className = `meldung ${art}`;
  if (text) sage(text, { dringend: art === "fehler" });
}

/**
 * Knopf fuer die Dauer einer Anfrage sperren (Server-Sitzung 50, test/barrierefrei.test.mjs). `disabled` nimmt einem
 * fokussierten Knopf den Fokus: er fiel an den Anfang der Seite, VoiceOver sprang mit, und nach langen Laeufen (Einlesen,
 * laenger als die 10 s von `fokusHalten`) kam er nicht zurueck. Hat der Knopf den Fokus, bleibt er fokussierbar und ist
 * nur als gesperrt markiert (`aria-disabled`, VoiceOver sagt "gedimmt"; Klicks faengt `gesperrterKlick` ab), sonst
 * `disabled` wie bisher.
 */
function sperre(knopf, gesperrt = true) {
  if (gesperrt && document.activeElement === knopf) {
    knopf.disabled = false;
    knopf.setAttribute("aria-disabled", "true");
    return;
  }
  knopf.removeAttribute("aria-disabled");
  knopf.disabled = gesperrt;
}

const istGesperrt = (knopf) => knopf.disabled || knopf.getAttribute("aria-disabled") === "true";

/** Klick (auch Enter, Leertaste, implizites Absenden) auf einen nur per `aria-disabled` gesperrten Knopf: nichts tun. */
function gesperrterKlick(e) {
  if (e.target instanceof Element && e.target.closest('[aria-disabled="true"]')) { e.preventDefault(); e.stopImmediatePropagation(); }
}

function fehlerText(e) {
  if (e instanceof ProtokollFehler) {
    return [e.hinweis, e.message, `(${e.status} ${e.detailCode && e.detailCode !== e.code ? `${e.code}/${e.detailCode}` : e.code})`].filter(Boolean).join(" ");
  }
  if (e instanceof VerbindungsFehler) return e.hinweis;
  return e?.message || String(e);
}

function zeigeFehler(e) {
  melde(fehlerText(e), "fehler");
  if (e instanceof ProtokollFehler && e.status === 401) {
    vergissVerbindung();
    zustand.gespeichert = null; zustand.rechte = null;
    if (zustand.verbindung) zustand.verbindung.token = null;
    stand();
    zeigeKoppeln();
  }
}

const zeit = (s) => {
  if (!Number.isFinite(s)) return "–";
  const t = Math.round(s), h = Math.floor(t / 3600), m = Math.floor((t % 3600) / 60), x = t % 60;
  return (h ? `${h}:${String(m).padStart(2, "0")}` : `${m}`) + `:${String(x).padStart(2, "0")}`;
};
const gb = (b) => (Number.isFinite(b) ? `${dezimal(b / 1e9)} GB` : "–");

function stand() {
  const s = $("verbindungsstand");
  const a = zustand.auskunft;
  if (!a) { s.textContent = tx("stand.nicht_verbunden"); $("entkoppeln").hidden = true; $("navigation").hidden = true; return; }
  const wo = zustand.verbindung.basis || location.origin;
  s.textContent = `${a.name || "Server"} · ${wo} · ${tx(zustand.verbindung.token ? "stand.gekoppelt" : "stand.nicht_gekoppelt")}`;
  $("entkoppeln").hidden = !zustand.verbindung.token;
  $("navigation").hidden = !zustand.verbindung.token;
  if (!zustand.verbindung.token) { zustand.profile = null; $("profilwahl").hidden = true; }
  folgeNeustart();
}

// MARK: Neustart-Ankuendigung (Server-Sitzung 42): der Server sagt allen Clients, wenn er gleich neu startet
// (`server.neustart_angekuendigt`). Der Hinweis steht ueber jeder Ansicht, auch ueber dem Video, und zaehlt herunter.
const neustart = { stand: new NeustartStand(), abbruch: null, fuer: null, uhr: null };

function folgeNeustart() {
  const v = zustand.verbindung;
  const fuer = v?.token ? `${v.basis}|${v.token}` : null;
  if (fuer === neustart.fuer) return;
  neustart.abbruch?.abort();
  neustart.fuer = fuer;
  neustart.stand.wiederDa();
  zeichneNeustart();
  if (!fuer || !(zustand.auskunft?.erweiterungen || []).includes("neustart_ankuendigung")) return;
  neustart.abbruch = new AbortController();
  folgeEreignisse(v, {
    typen: ["server."], signal: neustart.abbruch.signal,
    beiEreignis: (e) => { if (neustart.stand.ereignis(e)) zeichneNeustart(); },
    // neu verbunden nach dem Neustart: der Hinweis ist erledigt (eine neue Ankuendigung kaeme gleich als Ereignis)
    beiVerbunden: (n) => { if (n > 1 && neustart.stand.rest() === 0 && neustart.stand.wiederDa()) zeichneNeustart(); },
  });
}

function zeichneNeustart() {
  const text = neustart.stand.text();
  const m = $("neustart-hinweis");
  m.hidden = !text;
  m.textContent = text || "";
  const vorher = zustand.neustartIn ?? null;
  zustand.neustartIn = neustart.stand.rest();
  const ansage = neustartAnsage(vorher === 0 && !text ? null : vorher, text ? zustand.neustartIn : null, text);
  if (ansage) sage(ansage, { dringend: vorher == null });
  clearTimeout(neustart.uhr);
  if (text) neustart.uhr = setTimeout(zeichneNeustart, 1000);
}

// MARK: Profil (oben; Merkliste, Fortschritt und Altersfreigabe folgen ihm)

async function ladeProfile() {
  try { zustand.profile = await profileLaden(zustand.verbindung); } catch { zustand.profile = null; }
  zeichneProfile();
}

function zeichneProfile() {
  const p = zustand.profile;
  $("profilwahl").hidden = !p || p.profile.length === 0;
  if (!p) return;
  $("profil").replaceChildren(...p.profile.map((x) => el("option", { value: x.id, selected: x.id === p.aktiv }, profilText(x))));
}

async function profilGewaehlt() {
  const p = zustand.profile;
  const ziel = p?.profile.find((x) => x.id === $("profil").value);
  if (!ziel || ziel.id === p.aktiv) return;
  let pin;
  if (ziel.pin_gesetzt) {
    pin = window.prompt(tx("profil.pin_fuer", { name: ziel.name })) ?? "";
    if (!pin) { zeichneProfile(); return; }
  }
  try {
    const ich = await profilWechseln(zustand.verbindung, ziel.id, pin);
    p.aktiv = ich?.profil_id ?? ziel.id;
    melde(tx("profil.gewechselt", { name: ziel.name }));
    zustand.liste.eintraege = [];
    if (location.hash === "#/" || location.hash === "") zeigeListe(true); else location.hash = "#/";
  } catch (e) {
    zeigeFehler(e);
  }
  zeichneProfile();
}

// MARK: 1. Verbinden

async function verbinde(adresse) {
  melde("");
  const basis = normalisiereAdresse(adresse);
  const v = new Verbindung({ basis });
  try {
    zustand.auskunft = await v.pruefeServer();
  } catch (e) {
    zustand.auskunft = null;
    stand();
    melde(fehlerText(e), "fehler");
    return;
  }
  zustand.verbindung = v; zustand.rechte = null;
  zeigeAuskunft(zustand.auskunft);
  // Einmal-Link von `cinevia-server web-link` (Server-Sitzung 86): gegen einen eigenen Zugang tauschen
  const link = einmalLinkToken(location.hash);
  let linkUngueltig = false;
  if (link) {
    history.replaceState(null, "", "#/kopplung");
    v.token = link;
    try {
      const r = await einmalLinkTauschen(v, tx("anmelden.name", { browser: browserName() }));
      uebernimmToken({ ...r, schluessel: zustand.auskunft?.schluessel_fingerabdruck }, "#/kopplung");
      melde(tx("anmelden.angemeldet"));
      return;
    } catch (e) {
      v.token = null;
      if (!(e instanceof ProtokollFehler && (e.status === 401 || e.status === 403))) { stand(); zeigeFehler(e); return; }
      linkUngueltig = true;
    }
  }
  const g = zustand.gespeichert;
  if (g && g.basis === basis) {
    v.token = g.token;
    try {
      await titelSeite(v, { limit: 1 });
      stand();
      ladeProfile();
      oeffneNachAdresse();
      if (linkUngueltig) melde(ohneMarken(tx("anmelden.ungueltig")), "warnung");
      return;
    } catch (e) {
      if (!(e instanceof ProtokollFehler && e.status === 401)) { stand(); zeigeFehler(e); return; }
      vergissVerbindung();
      zustand.gespeichert = null; zustand.rechte = null;
      v.token = null;
      melde(tx("verbinden.token_ungueltig"), "warnung");
    }
  }
  stand();
  // Neuer Server: Einrichtung statt Kopplung (es gibt noch niemanden, der einen Code bestaetigen koennte)
  if (einrichtungOffen(zustand.auskunft)) {
    await zeigeEinrichtung();
    if (istKopplungsAdresse(location.hash)) melde(tx("kopplung.erst_einrichten"));
    return;
  }
  // Knopf "Server-Seite oeffnen" der App ohne Zugang: die Wege zum Code zeigen
  if (istKopplungsAdresse(location.hash)) zeigeKopplung(); else zeigeKoppeln();
  if (linkUngueltig) melde(ohneMarken(tx("anmelden.ungueltig")), "warnung");
}

function zeigeAuskunft(a) {
  const dl = $("server-auskunft");
  dl.replaceChildren(
    el("dt", {}, tx("auskunft.name")), el("dd", {}, a.name || "–"),
    el("dt", {}, tx("auskunft.software")), el("dd", {}, a.software ? `${a.software.name} ${a.software.version}` : "–"),
    el("dt", {}, tx("auskunft.protokoll")), el("dd", {}, (a.protokoll_versionen || [a.protokoll_version]).join(", ")),
    el("dt", {}, tx("auskunft.erweiterungen")), el("dd", {}, (a.erweiterungen || []).join(", ") || tx("allg.keine")),
    el("dt", {}, tx("auskunft.schluessel")), el("dd", {}, a.schluessel_fingerabdruck || "–"),
    el("dt", {}, tx("auskunft.kopplung")), el("dd", {}, tx(a.pairing_offen ? "auskunft.kopplung_offen" : "auskunft.kopplung_zu")),
  );
  dl.hidden = false;
}

// MARK: 2. Koppeln

function browserName() {
  const ua = navigator.userAgent;
  return /Edg\//.test(ua) ? "Edge" : /Chrome\//.test(ua) ? "Chrome" : /Firefox\//.test(ua) ? "Firefox" : /Safari\//.test(ua) ? "Safari" : "Browser";
}

/** Text ohne `{code:…}`-Marken, fuer Meldungen (die setzen nur Text). */
function ohneMarken(t) {
  return String(t).replace(/\{(?:code|a):([^}|]*)(?:\|([^}]*))?\}/g, (_, a, b) => b || a);
}

function zeigeKoppeln() {
  zeige("koppeln");
  $("kopplung-code").hidden = !zustand.pairing;
  if (!$("geraetename").value) $("geraetename").value = `Browser (${browserName()})`;
  if (zustand.auskunft && !zustand.auskunft.pairing_offen) {
    melde(tx("koppeln.zu"), "warnung");
  }
}

async function frageKopplungAn() {
  melde("");
  try {
    const f = browserFaehigkeiten().faehigkeiten;
    zustand.pairing = await kopplungAnfragen(zustand.verbindung, { geraetName: $("geraetename").value, faehigkeiten: f });
    $("kopplung-code").hidden = false;
    // K3 laesst sich im Browser nicht einhalten: die Seite sieht das Zertifikat nicht. Der Wert ist
    // zum Vergleich mit der Startausgabe des Servers, durch den Menschen.
    const s = zustand.pairing.schluessel_fingerabdruck;
    $("kopplung-fingerabdruck").textContent = s
      ? tx("koppeln.schluessel_laut_server", { schluessel: s })
      : "";
    $("kopplung-schluessel").hidden = !s;
    $("code").value = "";
    $("code").focus();
    melde(tx("koppeln.angefragt", { bis: new Date(zustand.pairing.gueltig_bis).toLocaleTimeString(locale()) }));
  } catch (e) { zeigeFehler(e); }
}

async function bestaetigeKopplung() {
  melde("");
  if (!zustand.pairing) return;
  try {
    const r = await kopplungBestaetigen(zustand.verbindung, zustand.pairing.id, $("code").value);
    zustand.pairing = null;
    uebernimmToken({ token: r.token, tokenId: r.token_id, geraetId: r.geraet_id, rechte: r.rechte,
      schluessel: r.schluessel_fingerabdruck });
    melde(tx("koppeln.gekoppelt", { rechte: (r.rechte || []).join(", ") }));
  } catch (e) {
    if (e instanceof ProtokollFehler && (e.status === 410 || e.status === 404)) {
      zustand.pairing = null;
      $("kopplung-code").hidden = true;
    }
    zeigeFehler(e);
  }
}

function uebernimmToken(daten, ziel = "#/") {
  const g = { basis: zustand.verbindung.basis, ...daten };
  zustand.gespeichert = g; zustand.rechte = null;
  zustand.verbindung.token = g.token;
  Object.assign(kopplungWache, { aus: false, keinRecht: false });
  speichereVerbindung(g);
  stand();
  ladeProfile();
  if (ziel === "#/") {
    location.hash = "#/";
    zeigeListe(true);
  } else {
    history.replaceState(null, "", ziel);
    oeffneNachAdresse();
  }
}

async function entkopple() {
  try { await entkoppeln(zustand.verbindung, zustand.gespeichert?.tokenId); } catch (e) { melde(fehlerText(e), "warnung"); }
  beendeWiedergabe();
  vergissVerbindung();
  zustand.gespeichert = null; zustand.rechte = null;
  zustand.verbindung.token = null;
  Object.assign(kopplungWache, { liste: [], aus: false, keinRecht: false });
  zeichneKopplungen();
  stand();
  zeigeKoppeln();
}

// MARK: 3. Liste (S1, G5, G8)

let suchZeitgeber = null;

async function ladeListe({ neu = false } = {}) {
  const l = zustand.liste;
  if (neu) { l.eintraege = []; l.weiter = null; l.gesamt = null; }
  l.abbruch?.abort();
  const abbruch = new AbortController();
  l.abbruch = abbruch;
  l.laedt = true;
  $("liste-stand").textContent = tx("allg.laedt");
  try {
    // Merkliste: eigene Liste des Kontos (S49), Suche, Genre und Reihenfolge gelten dort nicht.
    const d = l.nurGemerkt
      ? await zustand.verbindung.anfrage("GET", "/listen/merkliste",
        { abfrage: { nach: neu ? undefined : l.weiter, limit: 50 }, signal: abbruch.signal })
      : await zustand.verbindung.anfrage("GET", "/titel",
        { abfrage: { suche: l.suche || undefined, genre: l.genre || undefined, sortierung: l.sortierung || undefined,
          nach: neu ? undefined : l.weiter, limit: 50 }, signal: abbruch.signal });
    if (abbruch.signal.aborted) return;
    const eintraege = d.daten?.eintraege || [];
    l.eintraege.push(...(l.nurGemerkt
      ? eintraege.map((e) => ({ ...(e.titel || { id: e.titel_id, titel: e.titel_id }), gemerkt: true }))
      : eintraege));
    l.weiter = d.daten?.weiter || null;
    l.gesamt = d.daten?.gesamt ?? null;
    zeichneListe();
  } catch (e) {
    if (e?.name === "AbortError") return;
    zeigeFehler(e);
  } finally {
    if (l.abbruch === abbruch) l.laedt = false;
  }
}

// Zuordnungsstatus fuer Menschen: "offen" allein las sich wie "noch nicht gesehen" (Server-Sitzung 53)
const statusText = (s) => (["offen", "vorschlag", "bestaetigt"].includes(s) ? tx(`zuordnung.${s}`) : s);
// Status eines Auftrags (die Marke behaelt den Code als Klasse)
const auftragStatus = (s) => (["wartet", "laeuft", "fertig", "fehler", "abgebrochen"].includes(s) ? tx(`auftragstatus.${s}`) : s);
// Trenner nur fuer das Vorlesen: der Name eines Knopfs ist sein ganzer Text, ohne Trenner hiess er "Probe (2001)offen"
const trenner = () => el("span", { class: "nur-vorlesen" }, ", ");

function zeichneListe() {
  const l = zustand.liste;
  $("titelliste").replaceChildren(...l.eintraege.map((t) => el("li", {},
    el("button", { type: "button", "data-titel": t.id, onclick: () => { location.hash = `#/titel/${encodeURIComponent(t.id)}`; } },
      el("span", { class: "name" }, t.gemerkt ? el("span", { class: "gemerkt", title: tx("liste.auf_merkliste") },
        el("span", { "aria-hidden": "true" }, "★ "), el("span", { class: "nur-vorlesen" }, tx("liste.auf_merkliste_vorlesen"))) : null,
        t.titel, t.jahr ? el("span", { class: "dezent" }, ` (${t.jahr})`) : null),
      t.genres?.length ? [trenner(), el("span", { class: "dezent" }, t.genres.slice(0, 2).join(", "))] : null,
      t.serie ? [trenner(), el("span", { class: "dezent" }, tx("liste.staffel_folge", { staffel: t.serie.staffel, folge: t.serie.folge }))] : null,
      trefferHinweis(t.treffer_grund) ? [trenner(), el("span", { class: "dezent treffer" }, tx("liste.gefunden_in", { wo: trefferHinweis(t.treffer_grund) }))] : null,
      trenner(), el("span", { class: `marke ${t.status}` }, statusText(t.status)),
      t.verfuegbar === false ? [trenner(), el("span", { class: "marke" }, tx("liste.offline"))] : null,
    ))));
  const gesamt = l.gesamt != null ? tx("liste.von_gesamt", { gesamt: l.gesamt }) : "";
  $("liste-stand").textContent = l.nurGemerkt ? tx("liste.stand_merkliste", { anzahl: l.eintraege.length, gesamt })
    : l.suche ? tx("liste.stand_suche", { anzahl: l.eintraege.length, gesamt, suche: l.suche })
      : tx("liste.stand", { anzahl: l.eintraege.length, gesamt });
  $("mehr").hidden = !l.weiter;
}

function zeigeListe(neuLaden = false) {
  const vonTitel = zustand.ansicht === "titel" ? zustand.titel?.id : null;
  beendeWiedergabe();
  zeige("liste");
  if (neuLaden || !zustand.liste.eintraege.length) { ladeListe({ neu: true }); ladeGenres(); return; }
  // zurueck vom Titel: auf seinen Eintrag in der Liste, nicht an den Anfang (Tastatur, VoiceOver)
  if (vonTitel) document.querySelector(`#titelliste button[data-titel="${CSS.escape(vonTitel)}"]`)?.focus();
}

/** Auswahl der Genres mit Zaehlern (`GET /genres`); ohne Genres bleibt nur "alle". */
async function ladeGenres() {
  try {
    const g = genreAuswahl(await genresLesen(zustand.verbindung));
    const auswahl = $("genre"), jetzt = zustand.liste.genre;
    auswahl.replaceChildren(el("option", { value: "" }, tx("liste.alle")),
      ...g.map((x) => el("option", { value: x.wert }, x.text)));
    auswahl.value = g.some((x) => x.wert === jetzt) ? jetzt : "";
  } catch (e) { /* Liste geht auch ohne Genres */ }
}

// MARK: 3b. Pruefen (gleiche Filme)

async function zeigePruefen() {
  beendeWiedergabe();
  zeige("pruefen");
  $("pruefen-stand").textContent = tx("allg.laedt");
  $("gleiche-filme").replaceChildren();
  $("zuordnungen-stand").textContent = "";
  zeichneZuordnungen([]);
  try {
    const p = await pruefliste(zustand.verbindung, { limit: 20 });
    zustand.gleicheFilme = p.gleicheFilme;
    zeichneGleicheFilme();
    zeichneZuordnungen(p.eintraege, p.gesamt);
  } catch (e) { $("pruefen-stand").textContent = ""; zeigeFehler(e); }
}

/** Offene Zuordnungen mit Kandidaten (Bild, Jahr, Punkte, Gruende); Bilder ueber den Server, Blob-URLs der vorigen Liste frei. */
function zeichneZuordnungen(eintraege, gesamt) {
  for (const u of zustand.kandidatBilder || []) URL.revokeObjectURL(u);
  zustand.kandidatBilder = [];
  const liste = eintraege.filter((e) => e.kandidaten?.length);
  if (gesamt != null) {
    $("zuordnungen-stand").textContent = liste.length
      ? tx("pruefen.mit_kandidaten", { anzahl: liste.length, gesamt }) : tx("pruefen.keine_kandidaten");
  }
  const lauf = (zustand.zuordnungenLauf = (zustand.zuordnungenLauf || 0) + 1);
  $("zuordnungen").replaceChildren(...liste.map((e) => el("li", { class: "gruppe" },
    el("p", {}, el("a", { href: `#/titel/${encodeURIComponent(e.titel.id)}` }, e.titel.titel),
      el("span", { class: "dezent" }, [e.titel.jahr, e.titel.id].filter(Boolean).map((x) => ` · ${x}`).join("")),
      " ", el("span", { class: `marke ${e.titel.status}` }, statusText(e.titel.status))),
    el("p", { class: "dezent" }, feldtext(e, "grund")),
    el("ul", { class: "kandidaten" }, kandidatZeilen(e).map((k) => {
      const bild = el("img", { class: "kandidat-bild", alt: "", hidden: true });
      if (k.bild) {
        zustand.verbindung.bild(k.bild).then((blob) => {
          if (!blob || lauf !== zustand.zuordnungenLauf) return;
          const u = URL.createObjectURL(blob);
          zustand.kandidatBilder.push(u);
          bild.src = u;
          bild.hidden = false;
        }).catch(() => {});
      }
      return el("li", { class: "kandidat" }, bild,
        el("div", {},
          el("p", {}, el("strong", {}, k.titel), k.jahr ? ` (${k.jahr})` : ` (${tx("pruefen.jahr_unbekannt")})`,
            k.prozent != null ? ` · ${tx("pruefen.punkte", { prozent: k.prozent })}` : "",
            el("span", { class: "dezent" }, [k.originaltitel, k.quelle, k.kennung].filter(Boolean).map((x) => ` · ${x}`).join(""))),
          k.gruende.length ? el("p", { class: "dezent klein" }, k.gruende.join(" · ")) : ""));
    })))));
}

function zeichneGleicheFilme() {
  const g = zustand.gleicheFilme;
  if (g === null) { $("pruefen-stand").textContent = tx("pruefen.gleiche_fehlt"); return; }
  $("pruefen-stand").textContent = g.length ? tx("pruefen.gruppen", { anzahl: g.length }) : tx("pruefen.nichts");
  $("gleiche-filme").replaceChildren(...g.map((gruppe) => {
    const ids = gruppe.titel.map((t) => t.id);
    const knopf = (text, entscheidung) => el("button", { type: "button", "aria-label": knopfName("gruppe", text, gruppe),
      onclick: (e) => entscheide(ids, entscheidung, e.target) }, text);
    return el("li", { class: "gruppe" },
      el("p", { class: "dezent" }, feldtext(gruppe, "grund")),
      el("ul", {}, gruppe.titel.map((t, i) => el("li", {},
        el("a", { href: `#/titel/${encodeURIComponent(t.id)}` }, t.titel),
        el("span", { class: "dezent" }, [t.jahr, t.id, i === 0 ? tx("pruefen.bleibt") : null].filter(Boolean).map((x) => ` · ${x}`).join("")),
        el("span", { class: `marke ${t.status}` }, statusText(t.status))))),
      el("p", { class: "zeile" }, knopf(tx("pruefen.zusammenlegen"), "zusammenlegen"), knopf(tx("pruefen.verschieden"), "getrennt")));
  }));
}

async function entscheide(ids, entscheidung, knopf) {
  melde("");
  sperre(knopf);
  try {
    const r = await gleicheFilmeEntscheiden(zustand.verbindung, ids, entscheidung);
    melde(entscheidung === "zusammenlegen" ? tx("pruefen.zusammengelegt", { bleibt: r.bleibt, entfernt: (r.entfernt || []).join(", ") })
      : tx("pruefen.getrennt", { titel: ids.join(", ") }));
    zustand.liste.eintraege = [];
    await zeigePruefen();
  } catch (e) {
    sperre(knopf, false);
    if (e instanceof ProtokollFehler && e.status === 403) melde(tx("allg.recht_noetig", { recht: "pflegen" }), "warnung");
    else zeigeFehler(e);
  }
}

// MARK: 5. Verwaltung (Auftraege, Einstellungen, Quellen, Server)

/** 403: welches Recht fehlt, sonst der uebliche Fehler. */
function zeigeVerwaltungsfehler(e, recht) {
  if (e instanceof ProtokollFehler && e.status === 403) {
    melde(tx("allg.recht_noetig", { recht: e.detailWerte?.recht || recht }), "warnung");
  } else zeigeFehler(e);
}

function zeilenAlsListe(dl, zeilen) {
  dl.replaceChildren(...zeilen.flatMap(([k, w]) => [el("dt", {}, k), el("dd", {}, w ?? "–")]));
}

async function zeigeAuftraege() {
  melde("");
  beendeWiedergabe();
  zeige("auftraege");
  zustand.auftraege = { status: $("auftraege-status").value, art: $("auftraege-art").value, eintraege: [], weiter: null, uebersicht: null,
    einreihung: null, spuren: {} };
  sperre($("einreihen-los"));
  $("einreihung").hidden = true;
  await Promise.all([ladeUebersicht(), ladeAuftraege()]);
}

async function ladeUebersicht() {
  try {
    zustand.auftraege.uebersicht = await auftraegeUebersicht(zustand.verbindung);
    zeilenAlsListe($("uebersicht"), uebersichtZeilen(zustand.auftraege.uebersicht));
    // der naechste Schritt haengt an den Umwandlern der Uebersicht (fehlt: tesseract)
    if (zustand.auftraege.eintraege.length) zeichneAuftraege();
  } catch (e) { zeigeVerwaltungsfehler(e, "lesen"); }
}

async function ladeAuftraege({ weiter = false } = {}) {
  const a = zustand.auftraege;
  try {
    const s = await auftraegeSeite(zustand.verbindung, { status: a.status || undefined, art: a.art || undefined, nach: weiter ? a.weiter : undefined });
    a.eintraege = weiter ? a.eintraege.concat(s.eintraege) : s.eintraege;
    a.weiter = s.weiter;
    zeichneAuftraege();
    ladeErkannteSpuren();
  } catch (e) { zeigeVerwaltungsfehler(e, "lesen"); }
}

function zeichneAuftraege() {
  const a = zustand.auftraege;
  $("auftraege").replaceChildren(...(a.eintraege.length ? a.eintraege.map((x) => {
    const z = auftragZeile(x);
    const knoepfe = [];
    if (wiederholbar(x)) knoepfe.push(el("button", { type: "button", class: "leise", "aria-label": knopfName("auftrag", tx("auftraege.wiederholen"), x),
      onclick: (e) => wiederhole(x.id, e.target) }, tx("auftraege.wiederholen")));
    if (x.status === "wartet" || x.status === "laeuft") knoepfe.push(el("button", { type: "button", class: "leise",
      "aria-label": knopfName("auftrag", tx("auftraege.abbrechen"), x), onclick: (e) => brichAb(x.id, e.target) }, tx("auftraege.abbrechen")));
    const schritt = naechsterSchritt(x, a.uebersicht);
    const spur = z.ergebnis ? erkannteSpur(x, a.spuren[x.datei_id]) : null;
    return el("li", { "data-auftrag": x.id, "data-art": x.art },
      el("span", { class: `marke ${x.status}` }, auftragStatus(x.status)),
      el("span", { class: "was" }, `${x.id} · ${z.was}`),
      z.stand ? el("span", { class: "dezent" }, z.stand) : null,
      ...knoepfe,
      z.meldung ? el("span", { class: "meldungstext" }, z.meldung) : null,
      z.ergebnis ? el("span", { class: "meldungstext", "data-ergebnis": "" }, spur
        ? tx("auftraege.ergebnis_spur", { spur: spur.spur, sprache: spur.sprache || "und", datei: x.datei_id })
        : tx("auftraege.ergebnis_datei", { ergebnis: z.ergebnis })) : null,
      schritt ? el("span", { class: "meldungstext naechster", "data-schritt": "" }, tx("auftraege.naechster_schritt", { schritt })) : null);
  }) : [el("li", { class: "dezent" }, tx("auftraege.keine"))]));
  $("auftraege-mehr").hidden = !a.weiter;
}

/** Fuer fertige `untertitel_erkennen`: die Spuren der Datei, um das Ergebnis als Spur ab 10001 zu nennen. */
async function ladeErkannteSpuren() {
  const a = zustand.auftraege;
  const dateien = [...new Set(a.eintraege.filter((x) => erkannteDatei(x) && x.datei_id && !(x.datei_id in a.spuren)).map((x) => x.datei_id))];
  if (!dateien.length) return;
  await Promise.all(dateien.slice(0, 10).map(async (d) => { a.spuren[d] = await untertitelSpuren(zustand.verbindung, d).catch(() => []); }));
  if (zustand.auftraege === a) zeichneAuftraege();
}

async function wiederhole(id, knopf) {
  melde("");
  sperre(knopf);
  try {
    const r = await auftragWiederholen(zustand.verbindung, id);
    melde(r.neu ? tx("auftraege.neu_angelegt", { id, neu: r.auftrag.id }) : tx("auftraege.schon_offen", { id: r.auftrag.id, status: auftragStatus(r.auftrag.status) }));
    await Promise.all([ladeUebersicht(), ladeAuftraege()]);
  } catch (e) { sperre(knopf, false); zeigeVerwaltungsfehler(e, "pflegen"); }
}

async function brichAb(id, knopf) {
  if (!window.confirm(tx("auftraege.abbrechen_frage", { id }))) return;
  melde("");
  sperre(knopf);
  try {
    await auftragAbbrechen(zustand.verbindung, id);
    melde(tx("auftraege.abgebrochen", { id }));
    await Promise.all([ladeUebersicht(), ladeAuftraege()]);
  } catch (e) { sperre(knopf, false); zeigeVerwaltungsfehler(e, "pflegen"); }
}

function einreihenWerte() {
  const g = Number($("einreihen-grenze").value);
  return { grenze: Number.isInteger(g) && g >= 1 && g <= 500 ? g : undefined, vorschaubilder: $("einreihen-vorschaubilder").checked };
}

async function einreihenVorschau() {
  melde("");
  sperre($("einreihen-los"));
  try {
    const r = await einreihen(zustand.verbindung, { ...einreihenWerte(), probe: true });
    zustand.auftraege.einreihung = r;
    zeigeEinreihung(r);
    sperre($("einreihen-los"), !(r.neu > 0));
    // Tastatur: Ergebnis vorlesen, dann steht der Fokus auf "Einreihen" (Enter fragt nach, Escape verwirft)
    sage(einreihungZeilen(r).kopf);
    if (r.neu > 0) $("einreihen-los").focus();
  } catch (e) { zeigeVerwaltungsfehler(e, "pflegen"); }
}

async function einreihenLos() {
  const p = zustand.auftraege.einreihung;
  if (!p || !window.confirm(tx("auftraege.einreihen_frage", { anzahl: p.neu }))) return;
  melde("");
  sperre($("einreihen-los"));
  try {
    const r = await einreihen(zustand.verbindung, einreihenWerte());
    zustand.auftraege.einreihung = null;
    zeigeEinreihung(r);
    melde(feldtext(r, "meldung"));
    await Promise.all([ladeUebersicht(), ladeAuftraege()]);
  } catch (e) { zeigeVerwaltungsfehler(e, "pflegen"); }
}

function zeigeEinreihung(r) {
  const z = einreihungZeilen(r);
  $("einreihung").hidden = false;
  $("einreihung").replaceChildren(...[el("p", {}, z.kopf),
    z.titel.length ? el("ol", {}, z.titel.map((t) => el("li", {}, t))) : null,
    z.gruende.length ? el("details", {}, el("summary", {}, tx("auftraege.nicht_dabei", { anzahl: z.gruende.length })), el("ul", {}, z.gruende.map((g) => el("li", {}, g)))) : null].filter(Boolean));
}

// MARK: Standbilder (Server-Sitzung 73, Auftrag 68): offene Standbilder ansehen, freigeben oder verwerfen (Recht verwalten)

async function zeigeStandbilder() {
  melde("");
  beendeWiedergabe();
  zeige("standbilder");
  for (const u of zustand.standbildUrls || []) URL.revokeObjectURL(u);
  zustand.standbildUrls = [];
  let l;
  try {
    l = await zustand.verbindung.lies("/standbilder");
  } catch (e) { $("standbilder").replaceChildren(); $("standbilder-stand").textContent = ""; zeigeVerwaltungsfehler(e, "verwalten"); return; }
  $("standbilder-stand").textContent = [l.eintraege.length ? tx("standbilder.anzahl", { anzahl: l.eintraege.length }) : tx("standbilder.keine"),
    l.freigabe_noetig ? "" : tx("standbilder.ohne_freigabe")].filter(Boolean).join(" ");
  $("standbilder").replaceChildren(...l.eintraege.map(standbildKachel));
}

function standbildKachel(s) {
  const name = s.jahr ? `${s.titel} (${s.jahr})` : s.titel;
  const bild = el("img", { alt: tx("standbilder.bild_von", { titel: name }), loading: "lazy" });
  zustand.verbindung.bild(s.bild).then((blob) => {
    if (!blob) return;
    const u = URL.createObjectURL(blob);
    zustand.standbildUrls.push(u);
    bild.src = u;
  }).catch(() => {});
  const angaben = [s.sekunde != null && s.breite ? tx("standbilder.stelle", { minute: Math.round(s.sekunde / 60), breite: s.breite, hoehe: s.hoehe }) : null,
    s.verworfen ? tx("standbilder.schon_verworfen", { anzahl: s.verworfen }) : null].filter(Boolean).join(" · ");
  const frei = el("button", { type: "button" }, tx("standbilder.freigeben"));
  const weg = el("button", { type: "button", class: "leise" }, tx("standbilder.verwerfen"));
  frei.setAttribute("aria-label", `${tx("standbilder.freigeben")}: ${name}`);
  weg.setAttribute("aria-label", `${tx("standbilder.verwerfen")}: ${name}`);
  const li = el("li", {}, bild, el("div", { class: "unterschrift" }, el("a", { href: `#/titel/${encodeURIComponent(s.titel_id)}` }, name),
    angaben ? el("div", { class: "dezent" }, angaben) : null), el("div", { class: "knoepfe" }, frei, weg));
  frei.addEventListener("click", () => standbildEntscheiden(s, name, "freigeben", li));
  weg.addEventListener("click", () => standbildEntscheiden(s, name, "verwerfen", li));
  return li;
}

async function standbildEntscheiden(s, name, aktion, li) {
  if (aktion === "verwerfen" && !window.confirm(tx("standbilder.verwerfen_frage", { titel: name }))) return;
  try {
    const r = (await zustand.verbindung.anfrage("POST", `/standbilder/${encodeURIComponent(s.titel_id)}/${aktion}`)).daten;
    const text = aktion === "freigeben" ? tx("standbilder.freigegeben", { titel: name })
      : r.auftrag ? tx("standbilder.verworfen_neu", { titel: name, auftrag: r.auftrag.id }) : tx("standbilder.verworfen_ohne", { titel: name, grund: r.grund || "?" });
    // Fokus auf die naechste Kachel (oder die Ueberschrift), bevor diese verschwindet
    const naechste = li.nextElementSibling || li.previousElementSibling;
    li.remove();
    (naechste?.querySelector("button") || document.querySelector("#ansicht-standbilder h2")).focus();
    const rest = $("standbilder").children.length;
    $("standbilder-stand").textContent = rest ? tx("standbilder.anzahl", { anzahl: rest }) : tx("standbilder.keine");
    melde(text);
    sage(text);
  } catch (e) { zeigeVerwaltungsfehler(e, "verwalten"); }
}

async function zeigeEinstellungen() {
  melde("");
  beendeWiedergabe();
  zeige("einstellungen");
  try {
    zeichneEinstellungen(await einstellungenLesen(zustand.verbindung));
  } catch (e) { zustand.einstellungen = null; zeigeVerwaltungsfehler(e, "verwalten"); }
}

function zeichneEinstellungen(e) {
  zustand.einstellungen = e;
  const f = einstellungsFormular(e);
  for (const [k, w] of Object.entries(f)) $(`e-${k}`).value = w;
  for (const s of document.querySelectorAll("#form-einstellungen .herkunft")) {
    s.classList.remove("feldfehler");
    const h = e?.herkunft?.[s.dataset.feld];
    s.textContent = ["standard", "konfiguration", "api"].includes(h) ? tx(`einstellungen.herkunft_${h}`) : "";
  }
  $("sicherung-letzte").textContent = sicherungZeile(e);
  // TMDB nur bei Servern, die das Feld kennen (Server-Sitzung 65); das Feld bleibt leer, der Schluessel kommt nie zurueck
  const tmdb = tmdbStand(e);
  $("tmdb").hidden = tmdb === null;
  $("tmdb-stand").textContent = tmdb || "";
  $("tmdb-stand").classList.remove("feldfehler");
  $("e-tmdb_schluessel").value = "";
  $("tmdb-ausschalten").disabled = !e?.tmdb_schluessel_gesetzt;
  // Felder, die der Server nicht kennt, nicht zeigen (aeltere Server: Ordner nur in konfiguration.json)
  for (const k of ["sicherung_ordner", "sicherung_behalten"]) {
    const da = !!e && k in e;
    for (const x of [$(`e-${k}`), $(`e-${k}`).labels?.[0], document.querySelector(`#form-einstellungen .herkunft[data-feld="${k}"]`)]) if (x) x.hidden = !da;
    $(`e-${k}`).disabled = !da;
  }
  if (e && "sicherung_ordner" in e) {
    laufwerkeLesen(zustand.verbindung).then((lw) => {
      $("e-sicherung_orte").replaceChildren(...sicherungsVorschlaege(lw, e).map((x) => el("option", { value: x.pfad }, x.text)));
    }).catch(() => {});
  }
}

async function speichereEinstellungen() {
  melde("");
  const formular = Object.fromEntries(new FormData($("form-einstellungen")).entries());
  const { werte, fehler } = einstellungsWerte(formular);
  for (const s of document.querySelectorAll("#form-einstellungen .herkunft")) {
    if (fehler[s.dataset.feld]) { s.textContent = fehler[s.dataset.feld]; s.classList.add("feldfehler"); }
  }
  if (Object.keys(fehler).length) { melde(tx("einstellungen.felder_pruefen"), "warnung"); return; }
  const aenderung = einstellungsAenderung(zustand.einstellungen, werte);
  if (!Object.keys(aenderung).length) { melde(tx("einstellungen.nichts_geaendert")); return; }
  try {
    zeichneEinstellungen(await einstellungenAendern(zustand.verbindung, aenderung));
    melde(tx("einstellungen.gespeichert", { felder: Object.keys(aenderung).join(", ") }));
  } catch (e) { zeigeVerwaltungsfehler(e, "verwalten"); }
}

async function speichereTmdb() {
  melde("");
  const { aenderung, fehler } = tmdbAenderung($("e-tmdb_schluessel").value);
  if (fehler) { $("tmdb-stand").textContent = fehler; $("tmdb-stand").classList.add("feldfehler"); return; }
  try {
    zeichneEinstellungen(await einstellungenAendern(zustand.verbindung, aenderung));
    melde(tx("tmdb.gespeichert"));
  } catch (e) { zeigeVerwaltungsfehler(e, "verwalten"); }
}

async function tmdbAusschalten() {
  if (!window.confirm(tx("tmdb.ausschalten_frage"))) return;
  melde("");
  try {
    zeichneEinstellungen(await einstellungenAendern(zustand.verbindung, { tmdb_schluessel: null }));
    melde(tx("tmdb.ausgeschaltet"));
  } catch (e) { zeigeVerwaltungsfehler(e, "verwalten"); }
}

async function einstellungenZuruecksetzen() {
  if (!window.confirm(tx("einstellungen.verwerfen_frage"))) return;
  melde("");
  try {
    zeichneEinstellungen(await einstellungenAendern(zustand.verbindung, { zuruecksetzen: true }));
    melde(tx("einstellungen.verworfen"));
  } catch (e) { zeigeVerwaltungsfehler(e, "verwalten"); }
}

async function zeigeQuellen(id) {
  melde("");
  beendeWiedergabe();
  zeige("quellen");
  $("quelle").hidden = true;
  zustand.quelle = null;
  try {
    const q = await quellen(zustand.verbindung);
    $("quellen").replaceChildren(...(q.length ? q.map((x) => el("li", {},
      el("a", { href: `#/quellen/${encodeURIComponent(x.id)}` }, x.name || x.id),
      el("span", { class: "dezent" }, [x.id, x.art, tx("quellen.dateien", { anzahl: x.dateien ?? "?" }), x.zuletzt_gescannt ? tx("quellen.gelesen", { wann: zeitpunktText(x.zuletzt_gescannt) }) : null].filter(Boolean).join(" · ")),
      el("span", { class: `marke ${x.erreichbar ? "fertig" : "fehler"}` }, tx(x.erreichbar ? "quellen.erreichbar" : "quellen.nicht_erreichbar")),
      x.nicht_lesbar ? el("span", { class: "marke fehler", title: tx("quellen.nicht_lesbar_hilfe") }, tx("quellen.nicht_lesbar", { anzahl: x.nicht_lesbar })) : null))
      : [el("li", { class: "dezent" }, tx("quellen.keine"))]));
    if (id) {
      await zeigeQuelle(id);
      // Tastatur: auf die geoeffnete Quelle (sonst stuende der Fokus noch auf ihrem Verweis in der Liste)
      $("quelle-name").focus();
    } else if (zustand.quelleZurueck) {
      // mit Escape geschlossen: zurueck auf ihren Verweis
      document.querySelector(`#quellen a[href="#/quellen/${encodeURIComponent(zustand.quelleZurueck)}"]`)?.focus();
    }
    zustand.quelleZurueck = null;
  } catch (e) { zeigeVerwaltungsfehler(e, "lesen"); }
}

async function zeigeQuelle(id) {
  const q = await quelle(zustand.verbindung, id);
  zustand.quelle = { daten: q, probe: null };
  $("quelle").hidden = false;
  $("quelle-name").textContent = q.name || q.id;
  $("quelle-stand").textContent = [q.id, q.wurzel, tx("quellen.dateien", { anzahl: q.dateien ?? "?" }), tx(q.erreichbar ? "quellen.erreichbar" : "quellen.nicht_erreichbar")].filter(Boolean).join(" · ");
  const links = q.links || [];
  $("quelle-links-teil").hidden = !links.length;
  $("quelle-links").replaceChildren(...links.map((l) => {
    const z = linkZeile(l);
    return el("li", {}, el("span", { class: "pfad" }, z.pfad), el("span", { class: z.warnung ? "marke fehler" : "dezent" }, z.text));
  }));
  const v = q.verwaiste_sidecars || [];
  $("verwaist").replaceChildren(...(v.length ? v.map((s) => {
    const z = verwaistZeile(s);
    return el("li", {}, el("span", { class: "pfad" }, z.pfad), el("span", { class: "dezent" }, [z.groesse, z.seit ? tx("quellen.fehlt_seit", { seit: z.seit }) : null].filter(Boolean).join(" · ")),
      ...z.titel.map((t) => el("span", { class: "titel" }, t)));
  }) : [el("li", { class: "dezent" }, tx("allg.keine_punkt"))]));
  sperre($("aufraeumen-vorschau"), !v.length);
  sperre($("aufraeumen-los"));
  $("aufraeumen-ergebnis").hidden = true;
  $("inhalt").replaceChildren();
  $("inhalt-mehr").hidden = true;
  $("befunde").replaceChildren();
  $("befunde-stand").textContent = "";
  sperre($("befunde-laden"), !v.length);
}

/** "Befunde zeigen": `GET /quellen/{id}/befunde`, je Befund Kandidat und Vorschlag (nur lesend). */
async function befundeZeigen() {
  const q = zustand.quelle?.daten;
  if (!q) return;
  melde("");
  sperre($("befunde-laden"));
  $("befunde-stand").textContent = tx("allg.liest");
  try {
    const r = await quelleBefunde(zustand.verbindung, q.id);
    $("befunde-stand").textContent = befundeKopf(r);
    $("befunde").replaceChildren(...((r.befunde || []).length ? r.befunde.map((b) => {
      const z = befundZeile(b);
      return el("li", z.warnung ? { class: "warnung" } : {}, el("span", { class: "pfad" }, z.pfad), el("span", { class: "dezent" }, z.kopf),
        ...z.titel.map((t) => el("span", { class: "titel" }, t)), el("span", {}, z.kandidat), el("strong", {}, z.vorschlagText));
    }) : [el("li", { class: "dezent" }, tx("allg.keine_punkt"))]));
  } catch (e) {
    $("befunde-stand").textContent = "";
    zeigeVerwaltungsfehler(e, "verwalten");
  } finally { sperre($("befunde-laden"), false); }
}

/** "Jetzt einlesen": Scan anlegen und seinen Auftrag verfolgen, bis er fertig ist. */
async function scannenLos() {
  const q = zustand.quelle?.daten;
  if (!q) return;
  melde("");
  const stand = $("scannen-stand");
  sperre($("scannen-los"));
  try {
    let a;
    try {
      a = await scannen(zustand.verbindung, q.id, { pfad: $("scannen-pfad").value.trim() || undefined, pruefsummen: $("scannen-pruefsummen").checked });
    } catch (e) {
      // Schon einer offen: den verfolgen
      if (e instanceof ProtokollFehler && e.status === 409 && e.auftragId) a = await auftragLesen(zustand.verbindung, e.auftragId);
      else throw e;
    }
    stand.hidden = false;
    // Mit Pruefsummen liest der Server jede Datei ganz (Stunden), dann bis zu einem Tag verfolgen
    const grenze = a.parameter?.pruefsummen ? 86400 : 1800;
    for (let i = 0; i < grenze && offen(a) && zustand.quelle?.daten.id === q.id; i++) {
      stand.textContent = `${a.id}: ${feldtext(a, "meldung") || auftragStatus(a.status)}`;
      sageStand(`scan-${a.id}`, a.status, tx("einlesen.stand", { text: feldtext(a, "meldung") || auftragStatus(a.status) }));
      await new Promise((r) => setTimeout(r, 1000));
      a = await auftragLesen(zustand.verbindung, a.id);
    }
    stand.textContent = `${a.id}: ${a.status === "fertig" ? "" : auftragStatus(a.status) + ", "}${feldtext(a, "meldung") || ""}`;
    sageStand(`scan-${a.id}`, a.status, tx(`einlesen.ende_${a.status === "fertig" ? "fertig" : "anders"}`, { status: auftragStatus(a.status) }) + (feldtext(a, "meldung") ? `: ${feldtext(a, "meldung")}` : ""));
    if (zustand.quelle?.daten.id === q.id && !offen(a)) {
      zustand.liste.eintraege = [];
      await zeigeQuelle(q.id);
    }
  } catch (e) { zeigeVerwaltungsfehler(e, "pflegen"); }
  finally { sperre($("scannen-los"), false); }
}

/** Dateien der Quelle (`GET /quellen/{id}/inhalt`), seitenweise mit "Mehr". */
async function zeigeInhalt({ weiter = false } = {}) {
  const q = zustand.quelle?.daten;
  if (!q) return;
  melde("");
  const filter = Object.fromEntries(new URLSearchParams($("inhalt-filter").value));
  try {
    const l = await quelleInhalt(zustand.verbindung, q.id, { ...filter, nach: weiter ? zustand.quelle.inhaltWeiter : undefined });
    zustand.quelle.inhaltWeiter = l.weiter;
    const zeilen = l.eintraege.map((e) => {
      const z = inhaltZeile(e);
      return el("li", z.warnung ? { class: "warnung" } : {}, el("span", { class: "pfad" }, z.pfad), el("span", { class: "dezent" }, z.text));
    });
    if (weiter) $("inhalt").append(...zeilen);
    else $("inhalt").replaceChildren(...(zeilen.length ? zeilen : [el("li", { class: "dezent" }, "Keine Dateien.")]));
    $("inhalt-mehr").hidden = !l.weiter;
  } catch (e) { zeigeVerwaltungsfehler(e, "verwalten"); }
}

async function aufraeumenVorschau() {
  const q = zustand.quelle?.daten;
  if (!q) return;
  melde("");
  try {
    const r = await aufraeumen(zustand.verbindung, q.id, { probe: true });
    zustand.quelle.probe = r;
    zeigeAufraeumen(r);
    sperre($("aufraeumen-los"), !(r.verschoben?.length > 0));
    sage(aufraeumenZeilen(r)[0]);
    if (r.verschoben?.length > 0) $("aufraeumen-los").focus();
  } catch (e) { zeigeVerwaltungsfehler(e, "pflegen"); }
}

async function aufraeumenLos() {
  const q = zustand.quelle?.daten, p = zustand.quelle?.probe;
  if (!q || !p) return;
  if (!window.confirm(tx("aufraeumen.frage", { anzahl: p.verschoben.length, ziel: p.ziel, titel: p.titel_entfernt.length }))) return;
  melde("");
  sperre($("aufraeumen-los"));
  try {
    const r = await aufraeumen(zustand.verbindung, q.id);
    melde(feldtext(r, "meldung"));
    zustand.liste.eintraege = [];
    await zeigeQuelle(q.id);
    zeigeAufraeumen(r);
  } catch (e) { zeigeVerwaltungsfehler(e, "pflegen"); }
}

function zeigeAufraeumen(r) {
  const [kopf, ...rest] = aufraeumenZeilen(r);
  $("aufraeumen-ergebnis").hidden = false;
  $("aufraeumen-ergebnis").replaceChildren(...[el("p", {}, kopf),
    r.verschoben?.length ? el("details", {}, el("summary", {}, tx(r.probe ? "aufraeumen.kaeme" : "aufraeumen.verschoben", { ziel: r.ziel, anzahl: r.verschoben.length })), el("ul", {}, r.verschoben.map((p) => el("li", {}, p)))) : null,
    rest.length ? el("ul", {}, rest.map((t) => el("li", {}, t))) : null].filter(Boolean));
}

async function zeigeServer() {
  melde("");
  beendeWiedergabe();
  zeige("server");
  try {
    const s = await serverStand(zustand.verbindung);
    zustand.auskunft = s.auskunft;
    zeilenAlsListe($("server-stand"), serverZeilen(s));
    zeigeFortschritt(s.gesundheit);
    zeigeAktualisierung();
    const voll = ausgelastet(s.auskunft?.last);
    $("server-last").hidden = !voll;
    $("server-last").textContent = voll ? tx("server.ausgelastet") : "";
  } catch (e) { zeigeFehler(e); }
}

// Fortschritt in einer Zeile (Server-Sitzung 45, Auftrag 39 Punkt 2): Einlesen, Technik, Sicherung, Pruefung, je mit
// Stand und naechstem Schritt; jeder Teil verweist auf seine Seite (Links, also mit Tab und Enter erreichbar). Waehrend
// eines Einlesens alle 3 s nachsehen, solange die Server-Seite offen ist; vorgelesen wird nur beim Wechsel (Ansager).
let fortschrittUhr = null;

async function zeigeFortschritt(gesundheit) {
  clearTimeout(fortschrittUhr);
  fortschrittUhr = null;
  let g = gesundheit;
  // `/einstellungen` braucht `verwalten`; ohne das Recht (oder an einem aelteren Server) bleiben nur die Teile aus /gesundheit
  const e = await einstellungenLesen(zustand.verbindung).catch(() => null);
  if (!g) g = (await serverStand(zustand.verbindung).catch(() => null))?.gesundheit;
  const f = fortschrittZeile({ einstellungen: e, gesundheit: g });
  const liste = $("fortschritt-zeile");
  liste.hidden = !f.teile.length;
  liste.replaceChildren(...f.teile.map((t) => el("li", { class: t.warnung ? "warnung" : null },
    el("a", { href: t.ziel }, t.name), `: ${t.stand}`, t.weiter && t.weiter !== "–" ? el("span", { class: "dezent" }, ` – ${t.weiter}`) : null)));
  if (f.teile.length) sageStand("fortschritt", f.zustand, tx("server.fortschritt_vorlesen", { text: f.text }));
  zustand.fortschrittZeile = { teile: f.teile.length, laeuft: f.laeuft, zustand: f.zustand };
  if (f.laeuft) {
    fortschrittUhr = setTimeout(() => {
      fortschrittUhr = null;
      if (!$("ansicht-server").hidden) zeigeFortschritt();
    }, 3000);
  }
}

// Aktualisierung (Server-Sitzung 32): nur mit `verwalten`; ohne das Recht (oder an einem aelteren Server)
// bleibt der Abschnitt verborgen. Waehrend eines Laufs alle 2 s nachsehen, auch ueber den Neustart hinweg.
let aktualisierungFolgen = false, aktualisierungUhr = null;

async function zeigeAktualisierung(stand) {
  let a = stand;
  if (!a) {
    try { a = await aktualisierungLesen(zustand.verbindung); } catch (e) {
      if (aktualisierungFolgen) return folgeAktualisierung();   // Server startet gerade neu
      $("aktualisierung").hidden = true;
      return;
    }
  }
  $("aktualisierung").hidden = false;
  zeilenAlsListe($("aktualisierung-stand"), aktualisierungZeilen(a));
  if (aktualisierungFolgen || a.zustand === "laeuft") {
    sageStand("aktualisierung", `${a.zustand}/${a.schritt || ""}`,
      `${tx("server.aktualisierung_kopf")}: ${aktualisierungZeilen(a).filter(([k]) => k === tx("vw.stand") || k === tx("akt.grund")).map(([, w]) => w).join(", ")}`);
  }
  const version = einspielbar(a);
  const knopf = $("aktualisierung-einspielen");
  knopf.hidden = !version;
  knopf.dataset.version = version || "";
  knopf.textContent = version ? tx("akt.version_einspielen", { version }) : tx("server.einspielen");
  // vergeblich auf das Ende eines Streams gewartet: ausdruecklich "trotzdem" anbieten
  const trotz = $("aktualisierung-trotz-stream");
  trotz.hidden = !(version && trotzStreamAngebot(a));
  trotz.dataset.version = version || "";
  sperre($("aktualisierung-pruefen"), !a.kanal || a.zustand === "laeuft");
  const angebot = kanalVertrauenAngebot(a);
  $("kanal-zertifikat-ansehen").hidden = !angebot.ansehen;
  $("kanal-vertrauen-entfernen").hidden = !angebot.entfernen;
  if (!angebot.ansehen) $("kanal-zertifikat").hidden = true;
  if (a.zustand === "laeuft") return folgeAktualisierung();
  if (aktualisierungFolgen) {
    aktualisierungFolgen = false;
    melde(a.zustand === "fertig" ? tx(a.neustart_noetig ? "akt.fertig_neustart" : "akt.fertig", { version: a.version })
      : tx("akt.zustand", { zustand: aktualisierungZustand(a.zustand) }), a.zustand === "fertig" ? "" : "warnung");
  }
}

function folgeAktualisierung() {
  if (aktualisierungUhr) return;
  aktualisierungUhr = setTimeout(() => {
    aktualisierungUhr = null;
    if (!$("ansicht-server").hidden) zeigeAktualisierung();
  }, 2000);
}

async function aktualisierungJetzt() {
  const knopf = $("aktualisierung-pruefen");
  sperre(knopf);
  try { await zeigeAktualisierung(await aktualisierungPruefen(zustand.verbindung)); }
  catch (e) { sperre(knopf, false); zeigeVerwaltungsfehler(e, "verwalten"); }
}

async function aktualisierungStarten(_, trotzStream = false) {
  const version = $("aktualisierung-einspielen").dataset.version;
  const frage = trotzStream
    ? tx("akt.trotz_frage", { version })
    : tx("akt.einspielen_frage", { version });
  if (!version || !window.confirm(frage)) return;
  try {
    const a = await aktualisierungEinspielen(zustand.verbindung, version, { trotzStream });
    aktualisierungFolgen = true;
    await zeigeAktualisierung(a);
  } catch (e) {
    // schon einmal vergeblich gewartet, und es laeuft noch ein Stream: der Knopf "trotzdem" steht jetzt da
    if (e instanceof ProtokollFehler && e.code === "stream_laeuft") { melde(e.message, "warnung"); return zeigeAktualisierung(); }
    zeigeVerwaltungsfehler(e, "verwalten");
  }
}

// Zertifikat des Kanals (Server-Sitzung 53): ansehen, Fingerabdruck vergleichen, bestaetigen. Bestaetigt wird genau der
// gezeigte Fingerabdruck; der Server liest das Zertifikat dabei erneut und speichert nur bei Gleichheit.
async function kanalZertifikatZeigen() {
  const knopf = $("kanal-zertifikat-ansehen");
  sperre(knopf);
  try {
    const z = await kanalZertifikatLesen(zustand.verbindung);
    const a = await aktualisierungLesen(zustand.verbindung).catch(() => null);
    zeilenAlsListe($("kanal-zertifikat-stand"), kanalZertifikatZeilen(z));
    const bestaetigen = $("kanal-vertrauen-bestaetigen");
    const offen = !z.system_vertraut && !z.vertraut && kanalVertrauenAngebot(a).bestaetigen;
    bestaetigen.hidden = !offen;
    bestaetigen.dataset.fingerabdruck = offen ? z.fingerabdruck : "";
    bestaetigen.dataset.rechner = `${z.rechner}:${z.port}`;
    $("kanal-zertifikat-hinweis").hidden = !offen;
    $("kanal-zertifikat").hidden = false;
    $("kanal-zertifikat").querySelector("h4").focus();
    sageStand("kanal-zertifikat", z.fingerabdruck, z.system_vertraut ? tx("kanal.system")
      : z.vertraut ? tx("kanal.vertraut") : tx("kanal.nicht_vertraut", { fingerabdruck: fingerabdruckGruppen(z.fingerabdruck) }));
  } catch (e) {
    zeigeVerwaltungsfehler(e, "verwalten");
  } finally {
    sperre(knopf, false);
  }
}

async function kanalVertrauenBestaetigen() {
  const knopf = $("kanal-vertrauen-bestaetigen");
  const f = knopf.dataset.fingerabdruck;
  if (!f || !window.confirm(tx("kanal.bestaetigen_frage", { fingerabdruck: fingerabdruckGruppen(f), rechner: knopf.dataset.rechner }))) return;
  sperre(knopf);
  try {
    const a = await kanalVertrauenSetzen(zustand.verbindung, f);
    $("kanal-zertifikat").hidden = true;
    await zeigeAktualisierung(a);
    melde(a.grund ? tx("kanal.gespeichert_nicht_lesbar", { grund: feldtext(a, "detail") || a.grund }) : tx("kanal.bestaetigt"),
      a.grund ? "warnung" : "");
  } catch (e) {
    zeigeVerwaltungsfehler(e, "verwalten");
  } finally {
    sperre(knopf, false);
  }
}

async function kanalVertrauenWeg() {
  if (!window.confirm(tx("kanal.entfernen_frage"))) return;
  try {
    await kanalVertrauenEntfernen(zustand.verbindung);
    $("kanal-zertifikat").hidden = true;
    // gleich neu nachsehen, damit der Grund zum jetzigen Vertrauen passt
    await zeigeAktualisierung(await aktualisierungPruefen(zustand.verbindung));
    melde(tx("kanal.entfernt"));
  } catch (e) { zeigeVerwaltungsfehler(e, "verwalten"); }
}

function markiereNavigation() {
  const ziel = location.hash.replace(/^#\/?/, "").split("/")[0];
  for (const a of document.querySelectorAll("#navigation a")) {
    const eigen = a.getAttribute("href").replace(/^#\/?/, "");
    if (eigen === ziel || (!eigen && (ziel === "" || ziel === "titel" || ziel === "pruefen"))) a.setAttribute("aria-current", "page");
    else a.removeAttribute("aria-current");
  }
}

// MARK: 4. Titel

function browserFaehigkeiten() {
  if (!zustand.browser) zustand.browser = faehigkeitenDesBrowsers();
  return zustand.browser;
}

async function zeigeTitel(id) {
  beendeWiedergabe();
  // vor dem Wechsel leeren: der Fokus springt auf diese Ueberschrift, und sie soll nicht den vorigen Titel nennen
  $("titel-name").textContent = tx("titel.laedt");
  zeige("titel");
  melde("");
  $("titel-zeile").textContent = "";
  $("metadaten").hidden = true;
  $("metadaten").replaceChildren();
  $("fassungen").replaceChildren();
  $("erkennen-bereich").hidden = true;
  $("erkennen-stand").textContent = "";
  $("angebot").hidden = true;
  $("player-bereich").hidden = true;
  $("fortsetzen-hinweis").textContent = "";
  $("merken").hidden = true;
  zeigeHintergrund(null);
  zeigePoster(null, null);
  try {
    const t = await titelLesen(zustand.verbindung, id);
    zustand.titel = t;
    const i = t.identitaet || {};
    $("titel-name").textContent = i.titel || t.id;
    // steht der Fokus noch auf der Ueberschrift, den geladenen Namen vorlesen (sie selbst ist keine Live-Region)
    if (document.activeElement === $("titel-name")) sage(i.titel || t.id);
    $("titel-zeile").textContent = [i.jahr, i.originaltitel && i.originaltitel !== i.titel ? i.originaltitel : null,
      i.laufzeit_soll ? zeit(i.laufzeit_soll) : null, statusText(i.status), t.id].filter(Boolean).join(" · ");
    const zeilen = metadatenZeilen(t.metadaten);
    $("metadaten").replaceChildren(...zeilen.flatMap(([k, w]) => [el("dt", {}, k), el("dd", {}, w)]));
    $("metadaten").hidden = !zeilen.length;
    $("fassungen").replaceChildren(fassungsTabelle(t.fassungen || []));
    zeigeErkennen(t);
    const f = await fortschrittLesen(zustand.verbindung, t.id).catch(() => null);
    if (f && !f.gesehen && f.position > 5) $("fortsetzen-hinweis").textContent = tx("titel.fortsetzen_bei", { zeit: zeit(f.position) });
    if (t.bilder?.hintergrund) ladeHintergrund(t);
    ladePoster(t);
    // Neuere Server nennen gemerkt in der Detailansicht, aeltere nur ueber GET /listen/merkliste/{id}
    const g = typeof t.gemerkt === "boolean" ? t.gemerkt : await istGemerkt(zustand.verbindung, t.id).catch(() => null);
    if (g !== null && zustand.titel?.id === t.id) zeigeMerken(g);
  } catch (e) { zeigeFehler(e); }
}

/** Querformat-Bild ueber dem Titel (`bilder.hintergrund`); die Blob-URL der vorigen Seite wird freigegeben. */
function zeigeHintergrund(blob) {
  const bild = $("hintergrund-bild");
  if (zustand.hintergrundUrl) URL.revokeObjectURL(zustand.hintergrundUrl);
  zustand.hintergrundUrl = blob ? URL.createObjectURL(blob) : null;
  if (zustand.hintergrundUrl) bild.src = zustand.hintergrundUrl; else bild.removeAttribute("src");
  $("hintergrund").hidden = !blob;
}

/**
 * Poster mit Bildnachweis unter dem Titel. `anzeige` aus `posterAnzeige`; eingepasst (Vorschaubild, Kandidatenbild)
 * wird das ganze Bild gezeigt, der Nachweis nennt Urheber, Lizenz und Quelle mit Links (nur https).
 */
function zeigePoster(blob, anzeige, name) {
  const bild = $("poster-bild");
  if (zustand.posterUrl) URL.revokeObjectURL(zustand.posterUrl);
  zustand.posterUrl = blob ? URL.createObjectURL(blob) : null;
  zustand.poster = blob && anzeige ? { herkunft: anzeige.herkunft, eingepasst: anzeige.eingepasst, nachweis: (anzeige.nachweis || []).map((n) => n.art) } : null;
  if (zustand.posterUrl) bild.src = zustand.posterUrl; else bild.removeAttribute("src");
  bild.alt = blob && name ? tx("bild.poster", { titel: name }) : "";
  $("poster").classList.toggle("eingepasst", !!(blob && anzeige?.eingepasst));
  const zeile = $("poster-nachweis");
  zeile.replaceChildren();
  if (blob && anzeige) {
    const ersatz = anzeige.herkunft === "kandidat" ? tx("bild.ersatz_kandidat") : anzeige.herkunft === "vorschaubild" ? tx("bild.ersatz_vorschaubild") : null;
    const teile = (anzeige.nachweis || []).map((n) => n.adresse
      ? el("a", { href: n.adresse, target: "_blank", rel: "noopener noreferrer" }, n.text) : n.text);
    if (teile.length) zeile.append(`${tx("bild.nachweis")} `, ...teile.flatMap((x, i) => (i ? [" · ", x] : [x])));
    if (ersatz) zeile.append(teile.length ? ` (${ersatz})` : ersatz);
  }
  $("poster").hidden = !blob;
}

async function ladePoster(t) {
  const anzeige = posterAnzeige(t.bilder);
  if (!anzeige) return;
  const blob = await zustand.verbindung.bild(anzeige.pfad).catch(() => null);
  if (zustand.titel?.id === t.id) zeigePoster(blob, anzeige, t.identitaet?.titel || t.id);
}

async function ladeHintergrund(t) {
  const blob = await zustand.verbindung.bild(t.bilder.hintergrund).catch(() => null);
  if (zustand.titel?.id === t.id) zeigeHintergrund(blob);
}

/** Knopf "Merken"/"Gemerkt"; versteckt, wenn der Server keine Merkliste kennt. */
function zeigeMerken(gemerkt) {
  const k = $("merken");
  k.hidden = false;
  k.replaceChildren(el("span", { "aria-hidden": "true" }, gemerkt ? "★ " : "☆ "), tx(gemerkt ? "titel.gemerkt" : "titel.merken"));
  // gleicher Name, Zustand ueber aria-pressed (VoiceOver: "Merken, Umschalttaste, ein")
  k.setAttribute("aria-label", tx("titel.merken"));
  k.setAttribute("aria-pressed", String(gemerkt));
}

async function merkenUmschalten() {
  const t = zustand.titel;
  if (!t) return;
  const war = $("merken").getAttribute("aria-pressed") === "true";
  try {
    if (war) await vergessen(zustand.verbindung, t.id); else await merken(zustand.verbindung, t.id);
    zeigeMerken(!war);
    const e = zustand.liste.eintraege.find((x) => x.id === t.id);
    if (e) e.gemerkt = !war;
    if (zustand.liste.nurGemerkt) zustand.liste.eintraege = [];
  } catch (e) { zeigeFehler(e); }
}

function fassungsTabelle(fassungen) {
  const zeilen = fassungen.map((d) => {
    const tk = d.technik || {};
    const v = tk.video;
    const video = v ? [v.codec, v.breite && v.hoehe ? `${v.breite}×${v.hoehe}` : null, v.bildrate ? `${v.bildrate} fps` : null,
      (v.hdr || []).join("/") || null, v.zeilensprung ? "interlaced" : null].filter(Boolean).join(", ") : "–";
    const ton = (tk.audio || []).map((a) => `${a.spur}: ${a.codec}${a.kern ? `(${a.kern})` : ""} ${a.kanaele ?? "?"}ch ${a.sprache ?? "?"}${a.standard ? " *" : ""}`);
    const ut = (tk.untertitel || []).map((u) => `${u.spur}: ${u.format} ${u.sprache ?? "?"}${u.erzwungen ? ` (${tx("spur.erzwungen")})` : ""}`);
    const orte = d.speicherorte || [];
    return el("tr", {},
      el("td", {}, d.bezeichnung || d.id, el("br"), el("span", { class: "dezent" }, [d.id, d.rolle, d.herkunft].filter(Boolean).join(" · "))),
      el("td", {}, d.art, el("br"), el("span", { class: "dezent" }, tk.container || "")),
      el("td", {}, gb(d.groesse), el("br"), el("span", { class: "dezent" }, zeit(tk.dauer))),
      el("td", {}, video, tk.kapitel_anzahl ? el("div", { class: "dezent" }, tx("titel.kapitel_anzahl", { anzahl: tk.kapitel_anzahl })) : null),
      el("td", {}, ton.length ? ton.map((x) => el("div", {}, x)) : "–"),
      el("td", {}, ut.length ? ut.map((x) => el("div", {}, x)) : "–"),
      el("td", {}, tx("titel.orte_erreichbar", { erreichbar: orte.filter((o) => o.erreichbar).length, alle: orte.length })),
    );
  });
  return el("div", { class: "tabelle-rahmen" }, el("table", { class: "tabelle" },
    el("thead", {}, el("tr", {}, ["fassung", "datei", "groesse", "video", "ton", "untertitel", "orte"].map((h) => el("th", {}, tx(`tabelle.${h}`))))),
    el("tbody", {}, zeilen)));
}

// MARK: Untertitel erkennen (Server-Sitzung 47, Auftrag 41 Punkt 2)

/** Rechte des Tokens: aus `GET /ich`, sonst aus der Kopplung. */
async function rechte() {
  if (!zustand.rechte) zustand.rechte = await eigeneRechte(zustand.verbindung).catch(() => null) || zustand.gespeichert?.rechte || [];
  return zustand.rechte;
}

/** Formular unter den Fassungen: jede Bildspur einer Datei (nicht im Abbild), nur mit `verwalten`. */
async function zeigeErkennen(t) {
  const spuren = (t.fassungen || []).flatMap((f) => erkennbareSpuren(f).map((u) => ({ dateiId: f.id, bezeichnung: f.bezeichnung, u })));
  zustand.erkennen = { titelId: t.id, spuren, angelegt: null };
  if (!spuren.length || !darfErkennen(await rechte()) || zustand.titel?.id !== t.id) return;
  $("erkennen-spur").replaceChildren(...spuren.map((x, i) => el("option", { value: String(i) },
    `${x.bezeichnung && x.bezeichnung !== x.dateiId ? `${x.bezeichnung} (${x.dateiId})` : x.dateiId} · Spur ${x.u.spur}: ${x.u.format} ${x.u.sprache || "und"}${x.u.erzwungen ? " (erzwungen)" : ""}`)));
  $("erkennen-sprache").value = "";
  sperre($("erkennen-los"), false);
  $("erkennen-bereich").hidden = false;
}

async function erkennenLos() {
  const e = zustand.erkennen;
  const x = e?.spuren[Number($("erkennen-spur").value)];
  if (!x) return;
  const sprache = $("erkennen-sprache").value.trim();
  if (!window.confirm(tx("erkennen.frage", { spur: x.u.spur, datei: x.dateiId }))) return;
  melde("");
  sperre($("erkennen-los"));
  try {
    const r = await untertitelErkennen(zustand.verbindung, x.dateiId, x.u.spur, { sprache: sprache || undefined });
    e.angelegt = r.auftrag;
    const u = await auftraegeUebersicht(zustand.verbindung).catch(() => null);
    const schritt = naechsterSchritt(r.auftrag, u);
    const text = (r.neu ? tx("erkennen.angelegt", { id: r.auftrag.id, status: auftragStatus(r.auftrag.status), sprache: r.auftrag.parameter?.sprache || tx("erkennen.der_spur") })
      : tx("erkennen.schon_offen", { id: r.auftrag.id, status: auftragStatus(r.auftrag.status) })) + " " + tx("erkennen.fortschritt")
      + (schritt ? " " + tx("auftraege.naechster_schritt", { schritt }) : "");
    // role=status liest das vor; nicht zusaetzlich ueber sage(), sonst zweimal
    $("erkennen-stand").textContent = text;
  } catch (err) {
    zeigeVerwaltungsfehler(err, "pflegen");
  } finally {
    sperre($("erkennen-los"), false);
  }
}

// MARK: Wiedergabe (W1 bis W8)

async function spieleAb() {
  const t = zustand.titel;
  if (!t) return;
  melde("");
  const b = browserFaehigkeiten();
  const sprachen = sprachenDesBrowsers();
  let antwort;
  try {
    antwort = await aushandeln(zustand.verbindung, {
      titelId: t.id, faehigkeiten: b.faehigkeiten, sprachen, geraetId: zustand.gespeichert?.geraetId,
    });
  } catch (e) { zeigeFehler(e); return; }
  zustand.antwort = antwort;
  const { angebot } = waehleAngebot(antwort, b);
  zeigeAngebot(antwort, angebot, b);
  if (!angebot) return;
  zustand.angebot = angebot;
  await starte(t, angebot, sprachen);
}

function zeigeAngebot(antwort, angebot, b) {
  const box = $("angebot");
  box.hidden = false;
  if (!angebot) {
    const gruende = erklaereAblehnung(antwort);
    const nurHls = (antwort.angebote || []).some((a) => a.protokoll === "hls") && !b.kannHls;
    box.replaceChildren(...[
      el("strong", {}, tx("abspielen.nicht")),
      el("p", {}, tx("abspielen.in_der_app")),
      nurHls ? el("p", {}, tx("abspielen.nur_hls")) : null,
      gruende.length ? el("ul", {}, gruende.map((g) => el("li", {}, g))) : el("p", {}, tx("abspielen.keine_gruende")),
      el("p", { class: "dezent" }, tx("abspielen.gemeldet", { container: b.faehigkeiten.container.join(", ") || "–",
        video: b.faehigkeiten.video.join(", ") || "–", ton: b.faehigkeiten.audio.join(", ") || "–" })),
    ].filter(Boolean));
    // der Fokus bleibt auf "Abspielen": ohne Ansage hoerte VoiceOver nach dem Druck nichts (Server-Sitzung 50)
    sage([tx("abspielen.nicht"), gruende[0] && `${gruende[0].replace(/[.!]$/, "")}.`, tx("abspielen.in_der_app_kurz")].filter(Boolean).join(" "));
    return;
  }
  const e = angebot.einschraenkungen || [];
  box.replaceChildren(...[
    el("div", {}, el("strong", {}, tx("abspielen.angebot", { rang: angebot.rang, art: angebot.art })),
      ` · ${angebot.protokoll} · ${angebot.container || "?"} · ${angebot.video_codec || "?"} · ${angebot.hdr_effektiv || "sdr"} · `,
      el("span", { class: `marke ${angebot.eignung === "voll" ? "bestaetigt" : "vorschlag"}` }, angebot.eignung)),
    e.length ? el("ul", {}, e.map((x) => el("li", {}, feldtext(x, "text") || x.code))) : null,
    el("div", { class: "dezent" }, tx("abspielen.ton_im_angebot", { ton: (angebot.audio || []).map((a) => `${a.spur} ${a.codec} ${a.sprache ?? "?"}`).join(", ") || "–" })),
  ].filter(Boolean));
}

/**
 * Versatz der Fassung (`/dateien/{id}/versatz`) anzeigen. Der Browser kann Ton nicht gegen das Bild
 * verschieben; die App wendet ihn an, das Referenz-Web zeigt nur, was gespeichert ist.
 */
async function zeigeVersatz(dateiId) {
  $("versatz-stand").textContent = "";
  if (!dateiId) return;
  const x = await versatzLesen(zustand.verbindung, dateiId).catch(() => null);
  const text = versatzText(x);
  if (text) $("versatz-stand").textContent = tx("titel.versatz", { text });
}

async function starte(t, angebot, sprachen) {
  const video = $("video");
  $("player-bereich").hidden = false;
  const stand = await fortschrittLesen(zustand.verbindung, t.id).catch(() => null);
  const ab = stand && !stand.gesehen && stand.position > 5 ? stand.position : 0;

  // K6: die Zugangs-URL nur ans Video geben, nicht anzeigen oder protokollieren.
  zustand.textwahl = { manuell: false, auto: false };
  video.src = zustand.verbindung.url(angebot.url);
  video.addEventListener("loadedmetadata", () => {
    if (ab > 0 && ab < (video.duration || Infinity) - 5) {
      video.currentTime = ab;
      $("fortsetzen-hinweis").textContent = tx("titel.fortgesetzt_bei", { zeit: zeit(ab) });
    }
    fuelleTonspuren(sprachen);
    fuelleUntertitel();
    ladeBildspuren(angebot);
  }, { once: true });

  const m = new FortschrittMelder({
    verbindung: zustand.verbindung, titelId: t.id, dateiId: angebot.datei_id,
    stand: () => ({ position: video.currentTime, dauer: video.duration }),
    beiMeldung: (r) => {
      $("fortschritt-stand").textContent = r.fehler
        ? tx("fortschritt.nicht_gespeichert", { fehler: fehlerText(r.fehler) })
        : r.veraltet ? tx("fortschritt.veraltet") : tx("fortschritt.gespeichert", { zeit: zeit(r.position) });
    },
  });
  zustand.melder = m;
  m.start();

  ladeKapitel(angebot);
  zeigeVersatz(angebot.datei_id);
  try { await video.play(); } catch { /* Autoplay gesperrt: Nutzer startet ueber die Steuerung */ }
}

function beendeWiedergabe() {
  stoppeBildtitel();
  zustand.bildtitel = { ...zustand.bildtitel, dateiId: null, spuren: [], spur: null, auto: false };
  const m = zustand.melder;
  if (m) { m.melde("verlassen", { erzwingen: true }); m.stop(); }
  zustand.melder = null;
  zustand.angebot = null;
  const video = $("video");
  if (video && video.getAttribute("src")) {
    video.pause();
    video.removeAttribute("src");
    video.load();
  }
}

function fuelleTonspuren(sprachen) {
  const video = $("video");
  const sel = $("tonspur");
  const spuren = video.audioTracks ? Array.from(video.audioTracks) : [];
  if (!spuren.length) {
    sel.replaceChildren(el("option", {}, tx("spur.nur_eine")));
    sel.disabled = true;
    return;
  }
  sel.disabled = false;
  // W8: nach Wunschsprache vorwaehlen, sonst die Standardspur der Playlist.
  const beste = besteSpur(spuren, sprachen);
  if (beste >= 0 && !spuren[beste].enabled) spuren.forEach((s, i) => { s.enabled = i === beste; });
  sel.replaceChildren(...spuren.map((s, i) => el("option", { value: String(i), selected: s.enabled },
    `${s.label || tx("erkennen.spur")}${s.language ? ` (${s.language})` : ""}`)));
}

/** Textspur `index` (in video.textTracks) zeigen, alle anderen aus; null: keine. */
function zeigeTextspur(index) {
  Array.from($("video").textTracks || []).forEach((t, i) => {
    if (["subtitles", "captions", "forced"].includes(t.kind)) t.mode = i === index ? "showing" : "disabled";
  });
}

/**
 * Vorgabe der Untertitel-Gruppe (W8 fuer Untertitel): solange der Nutzer in diesem Film nichts gewaehlt hat, die
 * gemerkte Sprache, sonst erzwungene Untertitel in der Tonsprache. Laeuft eine Bildspur, bleibt es dabei.
 */
function wendeTextVorgabeAn() {
  if (zustand.textwahl.manuell || zustand.bildtitel.spur !== null) return;
  const spuren = textspuren($("video").textTracks);
  if (!spuren.length) return;
  const v = vorgabeTextspur(spuren, { wahl: ladeUntertitelWahl(), tonSprache: tonSprache() });
  zeigeTextspur(v.index);
  zustand.textwahl = { manuell: false, auto: v.auto };
}

function fuelleUntertitel() {
  wendeTextVorgabeAn();
  const video = $("video");
  const sel = $("untertitel");
  const spuren = textspuren(video.textTracks);
  const bilder = zustand.bildtitel.spuren;
  const gewaehlt = zustand.bildtitel.spur;
  const liste = Array.from(video.textTracks || []);
  sel.replaceChildren(el("option", { value: "" }, tx(spuren.length || bilder.length ? "spur.aus" : "spur.keine_im_strom")),
    ...spuren.map((s) => el("option", { value: String(s.index), selected: liste[s.index]?.mode === "showing" && gewaehlt === null },
      textspurText(s) + (zustand.textwahl.auto && liste[s.index]?.mode === "showing" ? ` · ${tx("spur.automatisch")}` : ""))),
    ...bilder.map((b) => el("option", { value: `b:${b.spur}`, selected: gewaehlt === b.spur }, spurText(b))));
  sel.disabled = !spuren.length && !bilder.length;
}

// MARK: Bilduntertitel (W6)

/** Tonsprache fuer die Wahl der erzwungenen Spur: die aktive Spur des Browsers, sonst die erste im Angebot. */
function tonSprache() {
  const t = Array.from($("video").audioTracks || []).find((x) => x.enabled);
  return t?.language || zustand.angebot?.audio?.[0]?.sprache || sprachenDesBrowsers()[0] || null;
}

/**
 * Bildspuren der Fassung holen (eine Anfrage, bei einer Umwandlung ohne eigene hoechstens zwei mehr) und in die
 * Auswahl nehmen. Zeigt der Browser keine eigenen Untertitel, waehlt der Client die erzwungene Spur der Tonsprache.
 */
async function ladeBildspuren(angebot) {
  if (!(zustand.auskunft?.erweiterungen || []).includes("untertitel_bilder")) return;
  let r;
  try { r = await bildspurenFuerWiedergabe(zustand.verbindung, angebot.datei_id); } catch { return; }
  if (zustand.angebot !== angebot) return;
  zustand.bildtitel = { ...zustand.bildtitel, dateiId: r.dateiId, spuren: r.spuren };
  const textAn = Array.from($("video").textTracks || []).some((t) => t.mode === "showing");
  const auto = textAn ? null : erzwungeneSpur(r.spuren, tonSprache());
  if (auto !== null) waehleBildspur(auto, { auto: true });
  fuelleUntertitel();
}

function stoppeBildtitel() {
  const b = zustand.bildtitel;
  b.abbruch?.abort();
  b.lader?.stop();
  $("bildtitel").replaceChildren();
  $("bildtitel-stand").textContent = "";
  zustand.bildtitel = { ...b, spur: null, auto: false, plan: null, lader: null, abbruch: null, sichtbar: [], stand: null };
}

/** Spur waehlen: Zeitplan holen (bei 503 mit Fortschritt warten), dann ueber dem Video zeichnen. */
async function waehleBildspur(spur, { auto = false } = {}) {
  stoppeBildtitel();
  const b = zustand.bildtitel;
  const abbruch = new AbortController();
  const lader = new BildLader({
    holen: async (e, signal) => {
      const blob = await zustand.verbindung.bild(e.bild, { signal });
      return blob ? URL.createObjectURL(blob) : null;
    },
    freigeben: (url) => URL.revokeObjectURL(url),
    beiFertig: () => zeichneBildtitel(),
    beiFehler: (e, f) => { $("bildtitel-stand").textContent = tx("bildtitel.bild_fehlt", { nummer: e.nummer, fehler: fehlerText(f) }); },
  });
  zustand.bildtitel = { ...b, spur, auto, abbruch, lader, stand: "laedt" };
  $("bildtitel-stand").textContent = tx("bildtitel.laedt");
  try {
    const plan = await zeitplanAbwarten(zustand.verbindung, b.dateiId, spur, {
      signal: abbruch.signal,
      beiWarten: (w) => {
        zustand.bildtitel.stand = `wird_gelesen ${w.prozent}`;
        $("bildtitel-stand").textContent = tx(w.vor ? "bildtitel.liest_vor" : "bildtitel.liest", { prozent: Math.round(w.prozent), vor: w.vor, sekunden: w.sekunden });
      },
    });
    if (zustand.bildtitel.abbruch !== abbruch) return;
    zustand.bildtitel.plan = plan;
    zustand.bildtitel.stand = "bereit";
    $("bildtitel-stand").textContent = auto ? tx("bildtitel.erzwungen") : "";
    zeichneBildtitel();
  } catch (e) {
    if (e?.name === "AbortError") return;
    zustand.bildtitel.stand = "fehler";
    $("bildtitel-stand").textContent = tx("bildtitel.fehler", { fehler: fehlerText(e) });
  }
}

/** Sichtbare Bilder setzen und die naechsten vorladen; bei jeder Zeitaenderung und Groessenaenderung. */
function zeichneBildtitel() {
  const b = zustand.bildtitel;
  const ebene = $("bildtitel");
  if (!b.plan || !b.lader) return;
  const video = $("video");
  const t = video.currentTime;
  b.lader.wuensche(b.plan.vorrat(t));
  const r = inhaltsRechteck(video.clientWidth, video.clientHeight, video.videoWidth, video.videoHeight);
  const sichtbar = [];
  const kinder = [];
  for (const e of b.plan.aktive(t)) {
    const url = b.lader.wert(e.nummer);
    if (!url) continue;   // noch nicht geladen: lieber kurz nichts als ein falsches Bild
    const l = lage(e, b.plan.aufloesung, r);
    let img = ebene.querySelector(`img[data-nummer="${e.nummer}"]`);
    if (!img) img = el("img", { alt: "", "data-nummer": String(e.nummer), src: url });
    Object.assign(img.style, { left: `${l.x}px`, top: `${l.y}px`, width: `${l.breite}px`, height: `${l.hoehe}px` });
    kinder.push(img);
    sichtbar.push({ nummer: e.nummer, x: Math.round(l.x), y: Math.round(l.y), breite: Math.round(l.breite), hoehe: Math.round(l.hoehe) });
  }
  ebene.replaceChildren(...kinder);
  b.sichtbar = sichtbar;
}

async function ladeKapitel(angebot) {
  const liste = $("kapitel");
  const hinweis = $("kapitel-hinweis");
  liste.replaceChildren();
  hinweis.hidden = true;
  try {
    const k = await kapitelLesen(zustand.verbindung, angebot.datei_id);
    zustand.kapitel = k;
    if (k === null) {
      hinweis.textContent = tx("kapitel.unbekannt");
      hinweis.hidden = false;
      return;
    }
    if (!k.length) { hinweis.textContent = tx("kapitel.keine"); hinweis.hidden = false; return; }
    liste.replaceChildren(...k.map((x) => el("li", {}, el("button", { type: "button", onclick: () => {
      $("video").currentTime = x.start;
      $("video").play().catch(() => {});
    } }, `${x.titel || tx("kapitel.nummer", { nummer: x.nummer })} · ${zeit(x.start)}`))));
  } catch (e) {
    hinweis.textContent = tx("kapitel.fehler", { fehler: fehlerText(e) });
    hinweis.hidden = false;
  }
}

// MARK: Einrichtung (Server-Sitzung 31)

async function zeigeEinrichtung() {
  melde("");
  beendeWiedergabe();
  zeige("einrichtung");
  clearTimeout(zustand.einrichtung?.zeitgeber);
  clearTimeout(zustand.einrichtung?.einlesenUhr);
  zustand.einrichtung = { laufwerke: [], vorschlaege: [], kopplungen: [], erledigt: [], zeitgeber: null, einlesenUhr: null, einlesen: null };
  $("einrichtung-adresse").textContent = `${location.origin}${location.pathname}`;
  const mitToken = !!zustand.verbindung?.token;
  $("einrichtung-zugang").hidden = mitToken;
  $("einrichtung-weiter").hidden = !mitToken;
  $("einrichtung-quellen").hidden = true;
  $("einrichtung-einlesen").hidden = true;
  if (!mitToken) { $("einrichtung-name").focus(); return; }
  await ladeLaufwerke();
  try {
    const e = await einstellungenLesen(zustand.verbindung);
    zustand.einrichtung.einstellungen = e;
    zeilenAlsListe($("einrichtung-umwandler"), umwandlerZeilen(e));
    zeichneSicherungswahl();
  } catch (e) { zeilenAlsListe($("einrichtung-umwandler"), [[tx("nav.einstellungen"), fehlerText(e)]]); }
  ladeKopplungen();
}

async function richteEin() {
  melde("");
  try {
    const r = await einrichten(zustand.verbindung, $("einrichtung-name").value);
    const g = { basis: zustand.verbindung.basis, token: r.token, tokenId: r.token_id, rechte: r.rechte, schluessel: r.schluessel_fingerabdruck };
    zustand.gespeichert = g; zustand.rechte = null;
    zustand.verbindung.token = g.token;
    speichereVerbindung(g);
    zustand.auskunft = { ...zustand.auskunft, einrichtung: "fertig" };
    stand();
    ladeProfile();
    // ohne hashchange (der leerte die Meldung danach): Adresse setzen, Seite selbst zeigen
    history.replaceState(null, "", "#/einrichtung");
    markiereNavigation();
    await zeigeEinrichtung();
    melde(tx("einrichtung.zugang_angelegt"));
    // das Formular ist jetzt verborgen: weiter mit Schritt 2 (sonst fiele der Fokus an den Anfang der Seite)
    $("einrichtung-ordner").focus();
  } catch (e) {
    if (e instanceof ProtokollFehler && e.code === "schon_eingerichtet") {
      zustand.auskunft = { ...zustand.auskunft, einrichtung: "fertig" };
      zeigeKoppeln();
      melde(tx("einrichtung.schon_eingerichtet"), "warnung");
      return;
    }
    zeigeFehler(e);
  }
}

/** Einrichtung: Ordner der taeglichen Sicherung waehlen (Server-Sitzung 59; nur Server, die `sicherung_ordner` kennen). */
function zeichneSicherungswahl() {
  const e = zustand.einrichtung?.einstellungen;
  const vorschlaege = sicherungsVorschlaege(zustand.einrichtung?.laufwerke, e);
  $("einrichtung-sicherung").hidden = !vorschlaege.length;
  if (!vorschlaege.length) return;
  // vorgewaehlt: die erste Platte, solange noch keine Uhrzeit steht, sonst der jetzige Ordner
  const platte = vorschlaege.find((x) => !x.jetzt);
  const wahl = e.sicherung_taeglich || !platte ? vorschlaege[0].pfad : platte.pfad;
  $("einrichtung-sicherung-ordner").replaceChildren(...vorschlaege.map((x) => el("option", { value: x.pfad, selected: x.pfad === wahl }, x.text)));
  if (e.sicherung_taeglich) $("einrichtung-sicherung-zeit").value = e.sicherung_taeglich;
  const hinweis = $("einrichtung-sicherung-hinweis");
  hinweis.hidden = !!platte;
  hinweis.textContent = platte ? "" : tx("einrichtung.sicherung_keine_platte");
}

async function sicherungEinschalten() {
  melde("");
  const e = zustand.einrichtung?.einstellungen;
  const ordner = $("einrichtung-sicherung-ordner").value, zeit = $("einrichtung-sicherung-zeit").value;
  const { aenderung, fehler } = sicherungsAenderung(e, ordner, zeit);
  if (fehler) { melde(`${tx("einrichtung.sicherung_zeit")}: ${fehler}`, "warnung"); $("einrichtung-sicherung-zeit").focus(); return; }
  try {
    const neu = Object.keys(aenderung).length ? await einstellungenAendern(zustand.verbindung, aenderung) : e;
    zustand.einrichtung.einstellungen = neu;
    zeilenAlsListe($("einrichtung-umwandler"), umwandlerZeilen(neu));
    zeichneSicherungswahl();
    melde(tx("einrichtung.sicherung_eingeschaltet", { zeit: neu.sicherung_taeglich, pfad: neu.sicherung_ordner }));
  } catch (f) { zeigeVerwaltungsfehler(f, "verwalten"); }
}

async function ladeLaufwerke() {
  try {
    const lw = await laufwerkeLesen(zustand.verbindung);
    zustand.einrichtung.laufwerke = lw;
    zustand.einrichtung.vorschlaege = vorschlagsListe(lw);
    zeichneLaufwerke();
    if (zustand.einrichtung.einstellungen) zeichneSicherungswahl();
  } catch (e) { zeigeFehler(e); }
}

function zeichneLaufwerke() {
  const ul = $("einrichtung-laufwerke");
  const { laufwerke: lw, vorschlaege } = zustand.einrichtung;
  const gewaehlt = vorschlaege.filter((x) => x.gewaehlt).map((x) => x.pfad);
  if (!lw.length) {
    ul.replaceChildren(el("li", { class: "dezent" }, tx("einrichtung.keine_platte")));
    return;
  }
  ul.replaceChildren(...lw.map((l) => {
    const eigene = vorschlaege.filter((x) => x.laufwerk === l.pfad);
    const unter = eigene.length
      ? el("ul", {}, ...eigene.map((x) => {
        const zu = abgedeckt(x.pfad, gewaehlt);
        const box = el("input", { type: "checkbox", checked: x.gewaehlt || x.ist_quelle || zu, disabled: x.ist_quelle || zu,
          onchange: (e) => { x.gewaehlt = e.target.checked; zeichneLaufwerke(); } });
        return el("li", { class: zu ? "abgedeckt" : null },
          el("label", {}, box, x.pfad, el("span", { class: "dezent" }, ` ${tx(x.videos === 1 ? "einrichtung.ein_video" : "einrichtung.videos", { anzahl: x.videos })}${x.ist_quelle ? `, ${tx("einrichtung.schon_quelle")}` : ""}`)));
      }))
      : el("p", { class: "dezent" }, tx(l.ist_quelle ? "einrichtung.schon_quelle" : "einrichtung.keine_videos"));
    return el("li", {}, el("strong", {}, laufwerkZeile(l)), unter);
  }));
}

async function uebernimmQuellen() {
  melde("");
  const pfade = zustand.einrichtung.vorschlaege.filter((x) => x.gewaehlt && !x.ist_quelle).map((x) => x.pfad);
  if (!pfade.length) { melde(tx("einrichtung.ordner_ankreuzen"), "warnung"); return; }
  const knopf = $("einrichtung-uebernehmen");
  sperre(knopf);
  try {
    // Stand des Einlesens vorher: fertig ist es erst, wenn sich `zuletzt` danach aendert (kern/einrichtung.js)
    const vorher = (await einstellungenLesen(zustand.verbindung).catch(() => null))?.einlesen?.zuletzt ?? null;
    const r = await quellenAnlegen(zustand.verbindung, pfade);
    const box = $("einrichtung-quellen");
    box.replaceChildren(...[
      r.angelegt.length ? el("p", {}, tx("einrichtung.aufgenommen", { quellen: r.angelegt.map((q) => q.wurzel || q.name || q.id).join(", ") })) : null,
      r.fehler.length ? el("ul", {}, ...r.fehler.map((f) => el("li", {}, `${f.pfad}: ${fehlerText(f.fehler)}`))) : null].filter(Boolean));
    box.hidden = false;
    sage(box.textContent);
    await ladeLaufwerke();
    if (r.angelegt.length) folgeEinlesen(vorher);
  } finally { sperre(knopf, false); }
}

// Einlesen nach "Uebernehmen" beobachten (Server-Sitzung 53): bis es fertig ist alle 2 s, sichtbar unter dem Ergebnis
// und vorgelesen bei jedem Wechsel (Schritt, Ende); am Ende mit der Zahl der Titel und dem naechsten Schritt.
async function folgeEinlesen(vorher) {
  const e = zustand.einrichtung;
  if (zustand.ansicht !== "einrichtung" || !e) return;
  clearTimeout(e.einlesenUhr);
  const [einst, seite] = await Promise.all([einstellungenLesen(zustand.verbindung).catch(() => null),
    titelSeite(zustand.verbindung, { limit: 1 }).catch(() => null)]);
  if (zustand.einrichtung !== e) return;
  const s = einlesenStand(einst, { vorher, titel: seite?.gesamt ?? seite?.eintraege?.length ?? null });
  const zeile = $("einrichtung-einlesen");
  zeile.hidden = false;
  zeile.textContent = s.text;
  e.einlesen = s.zustand;
  sageStand("einrichtung-einlesen", s.zustand, s.text);
  if (!s.fertig) e.einlesenUhr = setTimeout(() => folgeEinlesen(vorher), 2000);
}

async function ladeKopplungen() {
  if (zustand.ansicht !== "einrichtung" || !zustand.einrichtung) return;
  try {
    const liste = await wartendeKopplungen(zustand.verbindung);
    for (const k of neueKopplungen(zustand.einrichtung.kopplungen.map((x) => x.id), liste)) {
      sage(tx("einrichtung.koppeln_vorlesen", { geraet: kopplungZeile(k).geraet, code: codeVorlesen(k.code) }));
    }
    // verschwundene: gekoppelt, abgelaufen oder verworfen? (sonst saehe der Einrichtende nur, dass der Code weg ist)
    for (const k of verschwundeneKopplungen(zustand.einrichtung.kopplungen, liste)) {
      const st = await zustand.verbindung.lies(`/pairing/${encodeURIComponent(k.id)}`).catch(() => null);
      const satz = kopplungEnde(k, st?.status);
      if (!satz) continue;
      zustand.einrichtung.erledigt.push({ satz, ok: st.status === "gekoppelt" });
      sage(satz);
    }
    zustand.einrichtung.kopplungen = liste;
    const ul = $("einrichtung-kopplungen");
    const erledigt = zustand.einrichtung.erledigt.map((x) => el("li", { class: x.ok ? null : "warnung" }, x.satz));
    ul.replaceChildren(...(liste.length ? liste.map((k) => {
      const z = kopplungZeile(k);
      return el("li", {}, el("span", {}, z.geraet), el("span", { class: "code" }, z.code), el("span", { class: "dezent" }, z.gueltig));
    }) : erledigt.length ? [] : [el("li", { class: "dezent" }, tx("einrichtung.kein_geraet"))]), ...erledigt);
  } catch (e) {
    if (e instanceof ProtokollFehler && (e.status === 401 || e.status === 403)) return zeigeFehler(e);
  }
  zustand.einrichtung.zeitgeber = setTimeout(ladeKopplungen, 3000);
}

// MARK: Kopplung anderer Geraete (Server-Sitzung 86): #/kopplung und Hinweis oben auf jeder Seite

const kopplungWache = { uhr: null, liste: [], gesehen: new Set(), aus: false };

/** Wartende Kopplungen alle 4 s, solange dieser Browser ein Token hat; ohne `verwalten` (403) einmal und dann nicht mehr. */
async function beobachteKopplungen() {
  clearTimeout(kopplungWache.uhr);
  if (!zustand.verbindung?.token || kopplungWache.aus) { zeichneKopplungen(); return; }
  try {
    const liste = await wartendeKopplungen(zustand.verbindung);
    for (const k of liste) {
      if (kopplungWache.gesehen.has(k.id)) continue;
      kopplungWache.gesehen.add(k.id);
      // die Einrichtung liest selbst vor (ladeKopplungen)
      if (zustand.ansicht !== "einrichtung") {
        sage(tx("kopplung.vorlesen", { geraet: kopplungZeile(k).geraet, code: codeVorlesen(k.code), kennung: k.kennung || "-" }));
      }
    }
    kopplungWache.liste = liste;
  } catch (e) {
    if (e instanceof ProtokollFehler && (e.status === 401 || e.status === 403)) {
      kopplungWache.aus = true;
      kopplungWache.liste = [];
      kopplungWache.keinRecht = e.status === 403;
      zeichneKopplungen();
      return;
    }
  }
  zeichneKopplungen();
  kopplungWache.uhr = setTimeout(beobachteKopplungen, 4000);
}

/** Ein Eintrag gross: Geraet, Code, Kennung und Restzeit, Knopf "Freigeben" (wenn der Server es kann). */
function kopplungEintrag(k) {
  const z = kopplungZeile(k);
  const frei = kannFreigeben(zustand.auskunft) && !k.freigegeben
    ? el("button", { type: "button", "aria-label": `${tx("kopplung.freigeben")}: ${z.geraet}`, onclick: (e) => freigeben(k, e.currentTarget) }, tx("kopplung.freigeben"))
    : null;
  return el("li", {},
    el("span", { class: "geraet" }, z.geraet),
    el("span", { class: "code", "aria-label": `${tx("koppeln.code")} ${codeVorlesen(k.code)}` }, z.code),
    el("span", {}, el("span", { class: "kennung", title: tx("kopplung.kennung_hilfe") }, k.kennung ? tx("kopplung.kennung", { kennung: k.kennung }) : ""),
      ` · ${z.gueltig}`, k.freigegeben ? ` · ${tx("kopplung.ist_freigegeben")}` : ""),
    el("span", { class: "knoepfe" }, frei));
}

function zeichneKopplungen() {
  const liste = zustand.verbindung?.token ? kopplungWache.liste : [];
  const eigeneSeite = zustand.ansicht === "kopplung" || zustand.ansicht === "einrichtung";
  const hinweis = $("kopplung-hinweis");
  hinweis.hidden = eigeneSeite || liste.length === 0;
  if (!hinweis.hidden) {
    $("kopplung-hinweis-liste").replaceChildren(...liste.map(kopplungEintrag),
      el("li", {}, el("a", { href: "#/kopplung" }, tx("kopplung.alle"))));
  }
  if (zustand.ansicht !== "kopplung") return;
  const mitToken = !!zustand.verbindung?.token;
  $("kopplung-ohne-zugang").hidden = mitToken && !kopplungWache.keinRecht;
  const ul = $("kopplung-liste");
  ul.hidden = !mitToken || kopplungWache.keinRecht;
  // nur neu zeichnen, wenn sich etwas geaendert hat (sonst verliert ein fokussierter Knopf alle 4 s den Fokus)
  const schluessel = JSON.stringify(liste.map((k) => [k.id, k.freigegeben, kopplungZeile(k).gueltig]));
  if (ul.dataset.stand === schluessel) return;
  const fokus = document.activeElement && ul.contains(document.activeElement) ? document.activeElement.getAttribute("aria-label") : null;
  ul.dataset.stand = schluessel;
  ul.replaceChildren(...(liste.length ? liste.map(kopplungEintrag) : [el("li", { class: "dezent" }, tx("kopplung.keins"))]));
  if (fokus) ul.querySelector(`[aria-label="${CSS.escape(fokus)}"]`)?.focus();
}

function zeigeKopplung() {
  melde("");
  beendeWiedergabe();
  zeige("kopplung");
  markiereNavigation();
  $("kopplung-liste").dataset.stand = "";
  if (kopplungWache.keinRecht) melde(ohneMarken(tx("kopplung.kein_recht")), "warnung");
  zeichneKopplungen();
}

async function freigeben(k, knopf) {
  melde("");
  sperre(knopf);
  try {
    await kopplungFreigeben(zustand.verbindung, k.id);
    melde(tx("kopplung.freigegeben", { geraet: kopplungZeile(k).geraet, code: codeVorlesen(k.code) }));
  } catch (e) { zeigeFehler(e); } finally { sperre(knopf, false); }
  beobachteKopplungen();
}

// MARK: Ablauf

function oeffneNachAdresse() {
  markiereNavigation();
  const m = location.hash.match(/^#\/titel\/(.+)$/);
  const q = location.hash.match(/^#\/quellen(?:\/(.+))?$/);
  if (m) zeigeTitel(decodeURIComponent(m[1]));
  else if (location.hash === "#/pruefen") zeigePruefen();
  else if (location.hash === "#/auftraege") zeigeAuftraege();
  else if (location.hash === "#/standbilder") zeigeStandbilder();
  else if (location.hash === "#/einstellungen") zeigeEinstellungen();
  else if (q) zeigeQuellen(q[1] ? decodeURIComponent(q[1]) : null);
  else if (location.hash === "#/server") zeigeServer();
  else if (location.hash === "#/einrichtung") zeigeEinrichtung();
  else if (istKopplungsAdresse(location.hash)) zeigeKopplung();
  else zeigeListe();
  beobachteKopplungen();
}

/** Escape (kern/tastatur.js `escapeZiel`): schliesst, was offen ist, von innen nach aussen; sonst nichts. */
function beiEscape(e) {
  if (e.key !== "Escape" || e.defaultPrevented || e.altKey || e.ctrlKey || e.metaKey || e.shiftKey) return;
  const a = document.activeElement;
  const offenDetails = a?.closest?.("details[open]");
  const lage = {
    feld: !!a?.matches?.('input[type="search"], select'),
    details: !!offenDetails,
    vorschau: zustand.ansicht === "auftraege" && !$("einreihung").hidden && !istGesperrt($("einreihen-los")) ? "einreihen"
      : zustand.ansicht === "quellen" && zustand.quelle?.probe && !istGesperrt($("aufraeumen-los")) ? "aufraeumen" : null,
    quelle: zustand.ansicht === "quellen" && !$("quelle").hidden ? zustand.quelle?.daten.id : null,
  };
  const z = escapeZiel(lage);
  if (!z) return;
  e.preventDefault();
  if (z.schliesse === "details") {
    offenDetails.open = false;
    offenDetails.querySelector("summary")?.focus();
  } else if (z.schliesse === "einreihung") {
    zustand.auftraege.einreihung = null;
    $(z.fokus).focus();   // erst den Fokus versetzen, dann sperren (sonst bliebe "Einreihen" per aria-disabled erreichbar)
    $("einreihung").hidden = true;
    sperre($("einreihen-los"));
    sage(tx("allg.vorschau_verworfen"));
  } else if (z.schliesse === "aufraeumen-ergebnis") {
    zustand.quelle.probe = null;
    $(z.fokus).focus();
    $("aufraeumen-ergebnis").hidden = true;
    sperre($("aufraeumen-los"));
    sage(tx("allg.vorschau_verworfen"));
  } else if (z.schliesse === "quelle") {
    zustand.quelleZurueck = z.fokus;
    location.hash = "#/quellen";
  }
}

/** Fuer den Ablauftest und zum Nachsehen (Konsole): was sich ohne Maus bedienen laesst, als Zahlen und Namen. */
function zugaenglichkeit() {
  const sichtbar = (e) => !!(e.offsetWidth || e.offsetHeight || e.getClientRects().length);
  const beschreibe = (e) => (e ? `${e.tagName.toLowerCase()}${e.id ? `#${e.id}` : ""}` : null);
  const name = (e) => {
    const l = e.getAttribute("aria-label");
    if (l) return l.trim();
    const lb = e.getAttribute("aria-labelledby");
    if (lb) return lb.split(/\s+/).map((i) => document.getElementById(i)?.textContent || "").join(" ").trim();
    if (e.labels?.length) return Array.from(e.labels).map((x) => x.textContent).join(" ").trim();
    return (e.matches("input, select, textarea") ? "" : e.textContent || e.getAttribute("title") || "").trim();
  };
  const alle = Array.from(document.querySelectorAll("a[href], button, input, select, textarea, summary, video[controls]"))
    .filter((e) => sichtbar(e) && !e.disabled && e.tabIndex >= 0);
  const f = document.activeElement;
  return {
    ansicht: zustand.ansicht,
    fokus: beschreibe(f),
    fokusText: (f?.textContent || "").trim().slice(0, 60),
    fokusInAnsicht: !!f?.closest?.(`#ansicht-${zustand.ansicht}`),
    bedienbar: alle.length,
    ohneName: alle.filter((e) => !name(e)).map(beschreibe),
    positiverTabindex: document.querySelectorAll("[tabindex]:not([tabindex='-1']):not([tabindex='0'])").length,
    vorlesen: $("vorlesen").textContent,
    vorlesenDringend: $("vorlesen-dringend").textContent,
  };
}

/**
 * Fokus nicht verlieren: verschwindet das Element mit dem Fokus (Ansicht oder Formular verborgen, Liste neu
 * gezeichnet), faellt der Fokus an den Anfang der Seite, und Tab beginnt wieder oben. Dann auf die Ueberschrift der
 * Ansicht. Ist es nur gesperrt (Knopf waehrend einer Anfrage), zurueck auf den Knopf, sobald er wieder geht.
 */
function fokusHalten(e) {
  const alt = e.target;
  if (e.relatedTarget || !(alt instanceof HTMLElement) || alt === document.body) return;
  setTimeout(() => {
    const jetzt = document.activeElement;
    if (jetzt && jetzt !== document.body && jetzt !== document.documentElement) return;
    const sichtbar = alt.isConnected && !!(alt.offsetWidth || alt.offsetHeight || alt.getClientRects().length);
    if (!sichtbar) { fokussiereAnsicht(zustand.ansicht); return; }
    if (!alt.disabled) return;   // Klick mit der Maus daneben: nichts tun
    const bis = Date.now() + 10000;
    const warte = () => {
      if (document.activeElement !== document.body) return;
      if (!alt.isConnected) return fokussiereAnsicht(zustand.ansicht);
      if (!alt.disabled) return alt.focus();
      if (Date.now() < bis) setTimeout(warte, 200);
    };
    warte();
  }, 0);
}

function verdrahte() {
  document.addEventListener("keydown", beiEscape);
  document.addEventListener("focusout", fokusHalten);
  document.addEventListener("click", gesperrterKlick, true);
  $("form-verbinden").addEventListener("submit", (e) => { e.preventDefault(); verbinde($("adresse").value); });
  $("form-anfragen").addEventListener("submit", (e) => { e.preventDefault(); frageKopplungAn(); });
  $("form-bestaetigen").addEventListener("submit", (e) => { e.preventDefault(); bestaetigeKopplung(); });
  $("form-token").addEventListener("submit", (e) => {
    e.preventDefault();
    const t = $("token").value.trim();
    if (!t) return;
    $("token").value = "";
    uebernimmToken({ token: t });
  });
  $("entkoppeln").addEventListener("click", entkopple);
  $("profil").addEventListener("change", profilGewaehlt);
  $("genre").addEventListener("change", () => { zustand.liste.genre = $("genre").value; ladeListe({ neu: true }); });
  $("sortierung").addEventListener("change", () => { zustand.liste.sortierung = $("sortierung").value; ladeListe({ neu: true }); });
  $("nur-gemerkt").addEventListener("change", () => { zustand.liste.nurGemerkt = $("nur-gemerkt").checked; ladeListe({ neu: true }); });
  $("merken").addEventListener("click", merkenUmschalten);
  $("suche").addEventListener("input", () => {
    clearTimeout(suchZeitgeber);
    // G8: hoechstens alle 150 ms waehrend des Tippens; 300 ms ist ruhiger.
    suchZeitgeber = setTimeout(() => { zustand.liste.suche = $("suche").value.trim(); ladeListe({ neu: true }); }, 300);
  });
  $("mehr").addEventListener("click", () => ladeListe());
  $("zurueck").addEventListener("click", () => { location.hash = "#/"; });
  $("abspielen").addEventListener("click", spieleAb);
  $("auftraege-neu-laden").addEventListener("click", zeigeAuftraege);
  $("standbilder-neu-laden").addEventListener("click", zeigeStandbilder);
  $("auftraege-status").addEventListener("change", () => { zustand.auftraege.status = $("auftraege-status").value; ladeAuftraege(); });
  $("auftraege-mehr").addEventListener("click", () => ladeAuftraege({ weiter: true }));
  $("auftraege-art").addEventListener("change", () => { zustand.auftraege.art = $("auftraege-art").value; ladeAuftraege(); });
  $("form-erkennen").addEventListener("submit", (e) => { e.preventDefault(); erkennenLos(); });
  $("form-einreihen").addEventListener("submit", (e) => { e.preventDefault(); einreihenVorschau(); });
  $("einreihen-grenze").addEventListener("input", () => { sperre($("einreihen-los")); });
  $("einreihen-vorschaubilder").addEventListener("change", () => { sperre($("einreihen-los")); });
  $("einreihen-los").addEventListener("click", einreihenLos);
  $("form-einstellungen").addEventListener("submit", (e) => { e.preventDefault(); speichereEinstellungen(); });
  $("einstellungen-zuruecksetzen").addEventListener("click", einstellungenZuruecksetzen);
  $("form-tmdb").addEventListener("submit", (e) => { e.preventDefault(); speichereTmdb(); });
  $("tmdb-ausschalten").addEventListener("click", tmdbAusschalten);
  $("aufraeumen-vorschau").addEventListener("click", aufraeumenVorschau);
  $("aufraeumen-los").addEventListener("click", aufraeumenLos);
  $("befunde-laden").addEventListener("click", befundeZeigen);
  $("scannen-los").addEventListener("click", scannenLos);
  $("inhalt-laden").addEventListener("click", () => zeigeInhalt());
  $("inhalt-mehr").addEventListener("click", () => zeigeInhalt({ weiter: true }));
  $("server-neu-laden").addEventListener("click", zeigeServer);
  $("aktualisierung-pruefen").addEventListener("click", aktualisierungJetzt);
  $("aktualisierung-einspielen").addEventListener("click", aktualisierungStarten);
  $("aktualisierung-trotz-stream").addEventListener("click", (e) => aktualisierungStarten(e, true));
  $("kanal-zertifikat-ansehen").addEventListener("click", kanalZertifikatZeigen);
  $("kanal-vertrauen-bestaetigen").addEventListener("click", kanalVertrauenBestaetigen);
  $("kanal-vertrauen-entfernen").addEventListener("click", kanalVertrauenWeg);
  $("form-einrichten").addEventListener("submit", (e) => { e.preventDefault(); richteEin(); });
  $("einrichtung-suchen").addEventListener("click", ladeLaufwerke);
  $("einrichtung-sicherung-an").addEventListener("click", sicherungEinschalten);
  $("einrichtung-uebernehmen").addEventListener("click", uebernimmQuellen);
  $("einrichtung-fertig").addEventListener("click", () => { location.hash = "#/"; });
  $("tonspur").addEventListener("change", (e) => {
    const spuren = Array.from($("video").audioTracks || []);
    const i = Number(e.target.value);
    spuren.forEach((s, j) => { s.enabled = j === i; });
    // erzwungene Untertitel folgen dem Ton, solange sie automatisch laufen
    if (zustand.textwahl.auto || (!zustand.textwahl.manuell && ladeUntertitelWahl()?.aus)) {
      const f = erzwungeneTextspur(textspuren($("video").textTracks), tonSprache());
      zeigeTextspur(f);
      zustand.textwahl = { manuell: false, auto: f !== null };
      fuelleUntertitel();
    }
  });
  $("untertitel").addEventListener("change", (e) => {
    const wert = e.target.value;
    const text = wert === "" || wert.startsWith("b:") ? null : Number(wert);
    zeigeTextspur(text);
    zustand.textwahl = { manuell: true, auto: false };
    // merken fuer den naechsten Film: Sprache und SDH oder "aus" (Bildspuren und erzwungene nicht)
    if (!wert.startsWith("b:")) {
      const w = wahlAus(text === null ? null : textspuren($("video").textTracks).find((s) => s.index === text));
      if (w) speichereUntertitelWahl(w);
    }
    if (wert.startsWith("b:")) waehleBildspur(Number(wert.slice(2)));
    else stoppeBildtitel();
  });
  const video = $("video");
  video.addEventListener("timeupdate", zeichneBildtitel);
  video.addEventListener("seeked", zeichneBildtitel);
  if (typeof ResizeObserver === "function") new ResizeObserver(zeichneBildtitel).observe(video);
  // genauer als timeupdate (4 je Sekunde): je Bild, wo der Browser es kann
  const jeBild = () => { zeichneBildtitel(); video.requestVideoFrameCallback(jeBild); };
  if (typeof video.requestVideoFrameCallback === "function") video.requestVideoFrameCallback(jeBild);
  video.addEventListener("play", () => { if (zustand.melder) zustand.melder.laeuft = true; });
  video.addEventListener("pause", () => { if (zustand.melder) { zustand.melder.laeuft = false; zustand.melder.melde("pause"); } });
  video.addEventListener("seeked", () => zustand.melder?.melde("sprung"));
  video.addEventListener("ended", () => zustand.melder?.melde("ende", { erzwingen: true }));
  video.audioTracks?.addEventListener?.("addtrack", () => fuelleTonspuren(sprachenDesBrowsers()));
  video.textTracks?.addEventListener?.("addtrack", fuelleUntertitel);
  document.addEventListener("visibilitychange", () => { if (document.visibilityState === "hidden") zustand.melder?.melde("verlassen", { erzwingen: true }); });
  window.addEventListener("hashchange", () => {
    if (zustand.verbindung?.token) oeffneNachAdresse();
    else if (zustand.verbindung && istKopplungsAdresse(location.hash)) zeigeKopplung();
    else if (zustand.verbindung && einmalLinkToken(location.hash)) verbinde(zustand.verbindung.basis);
  });
}

/** Zustand als Zahlen und Texte, fuer Tests und Fehlersuche (keine Tokens, keine Zugangs-URLs). */
function zustandFuerTests() {
  const v = $("video");
  return {
    ansicht: zustand.ansicht,
    meldung: zustand.letzteMeldung,
    neustartIn: zustand.neustartIn ?? null,
    server: zustand.auskunft ? { name: zustand.auskunft.name, erweiterungen: zustand.auskunft.erweiterungen } : null,
    gekoppelt: !!zustand.verbindung?.token,
    basis: zustand.verbindung?.basis ?? null,
    pairing: zustand.pairing ? { id: zustand.pairing.id, status: zustand.pairing.status } : null,
    liste: { anzahl: zustand.liste.eintraege.length, gesamt: zustand.liste.gesamt, weiter: !!zustand.liste.weiter, suche: zustand.liste.suche, nur_gemerkt: zustand.liste.nurGemerkt },
    titel: zustand.titel?.id ?? null,
    // Zahlen statt Bild: Herkunft, Einpassung, Teile des Nachweises, Mass des Bildes und der Flaeche
    poster: zustand.poster ? { ...zustand.poster, bild: [$("poster-bild").naturalWidth, $("poster-bild").naturalHeight],
      flaeche: [Math.round($("poster-bild").getBoundingClientRect().width), Math.round($("poster-bild").getBoundingClientRect().height)],
      einpassung: getComputedStyle($("poster-bild")).objectFit } : null,
    gleicheFilme: zustand.gleicheFilme === null ? null : zustand.gleicheFilme.map((g) => g.titel.length),
    browser: zustand.browser ? { ...zustand.browser.faehigkeiten, kannHls: zustand.browser.kannHls, kannMp4: zustand.browser.kannMp4 } : null,
    angebot: zustand.angebot ? { art: zustand.angebot.art, protokoll: zustand.angebot.protokoll, datei_id: zustand.angebot.datei_id, eignung: zustand.angebot.eignung } : null,
    angebote: zustand.antwort ? (zustand.antwort.angebote || []).length : null,
    textwahl: { ...zustand.textwahl },
    video: v ? {
      readyState: v.readyState, networkState: v.networkState, currentTime: v.currentTime, duration: v.duration,
      paused: v.paused, videoWidth: v.videoWidth, videoHeight: v.videoHeight, fehler: v.error ? { code: v.error.code, text: v.error.message } : null,
      gepuffert: v.buffered.length ? v.buffered.end(v.buffered.length - 1) : 0,
      ton: v.audioTracks ? Array.from(v.audioTracks).map((t) => ({ language: t.language, label: t.label, enabled: t.enabled })) : null,
      text: Array.from(v.textTracks || []).map((t) => ({ kind: t.kind, language: t.language, label: t.label, mode: t.mode })),
    } : null,
    fortschrittZeile: zustand.fortschrittZeile ?? null,
    fortschritt: zustand.melder ? { meldungen: zustand.melder.meldungen, fehler: zustand.melder.fehler ? fehlerText(zustand.melder.fehler) : null } : null,
    kapitel: zustand.kapitel === null ? null : zustand.kapitel?.length ?? 0,
    bildtitel: {
      datei_id: zustand.bildtitel.dateiId, spuren: zustand.bildtitel.spuren.map((x) => x.spur), spur: zustand.bildtitel.spur,
      auto: zustand.bildtitel.auto, stand: zustand.bildtitel.stand, eintraege: zustand.bildtitel.plan?.eintraege.length ?? null,
      erster: zustand.bildtitel.plan?.eintraege[0]?.start ?? null,
      aufloesung: zustand.bildtitel.plan?.aufloesung ?? null, sichtbar: zustand.bildtitel.sichtbar,
      im_flug: zustand.bildtitel.lader?.imFlug ?? 0, angefragt: zustand.bildtitel.lader?.angefragt ?? 0,
      ebene: (() => { const e = $("bildtitel").getBoundingClientRect(); return { breite: Math.round(e.width), hoehe: Math.round(e.height) }; })(),
    },
    erkennen: zustand.erkennen ? { spuren: zustand.erkennen.spuren.length, sichtbar: !$("erkennen-bereich").hidden,
      angelegt: zustand.erkennen.angelegt?.id ?? null } : null,
    profil: zustand.profile ? { aktiv: zustand.profile.aktiv, anzahl: zustand.profile.profile.length } : null,
    auftraege: zustand.auftraege ? { anzahl: zustand.auftraege.eintraege.length, weiter: !!zustand.auftraege.weiter,
      status: zustand.auftraege.eintraege.map((a) => a.status), uebersicht: !!zustand.auftraege.uebersicht,
      arten: zustand.auftraege.eintraege.map((a) => a.art), art: zustand.auftraege.art || null,
      schritte: zustand.auftraege.eintraege.filter((a) => naechsterSchritt(a, zustand.auftraege.uebersicht)).length,
      vorschau: zustand.auftraege.einreihung ? zustand.auftraege.einreihung.neu : null } : null,
    einstellungen: zustand.einstellungen ? Object.fromEntries(Object.entries(einstellungsFormular(zustand.einstellungen))) : null,
    einrichtung: zustand.einrichtung ? { offen: einrichtungOffen(zustand.auskunft), laufwerke: zustand.einrichtung.laufwerke.length,
      vorschlaege: zustand.einrichtung.vorschlaege.length, gewaehlt: zustand.einrichtung.vorschlaege.filter((x) => x.gewaehlt).length,
      kopplungen: zustand.einrichtung.kopplungen.length } : null,
    sprache: { aktiv: sprache(), lang: document.documentElement.lang, gewaehlt: $("sprache").value || null },
    quelle: zustand.quelle ? { id: zustand.quelle.daten.id, verwaist: (zustand.quelle.daten.verwaiste_sidecars || []).length,
      vorschau: zustand.quelle.probe ? zustand.quelle.probe.verschoben.length : null } : null,
  };
}

// MARK: Sprache (Server-Sitzung 55): Texte aus kern/texte.js; Umschalter im Kopf, Wahl in localStorage

/** `{code:x}` und `{a:#/ziel|Text}` im Text eines `data-t` als Knoten, der Rest als Text (nie innerHTML). */
function textKnoten(text) {
  const teile = [];
  let rest = text;
  for (let m = rest.match(/\{(code|a):([^}]*)\}/); m; m = rest.match(/\{(code|a):([^}]*)\}/)) {
    if (m.index) teile.push(rest.slice(0, m.index));
    if (m[1] === "code") teile.push(el("code", {}, m[2]));
    else { const [ziel, name] = m[2].split("|"); teile.push(el("a", { href: ziel }, name)); }
    rest = rest.slice(m.index + m[0].length);
  }
  if (rest) teile.push(rest);
  return teile;
}

/** Alle festen Texte der Seite in der Sprache der Oberflaeche; `lang` am Dokument, damit VoiceOver richtig vorliest. */
function uebersetzeSeite() {
  document.documentElement.lang = sprache();
  document.title = tx("seite.titel");
  for (const e of document.querySelectorAll("[data-t]")) e.replaceChildren(...textKnoten(tx(e.dataset.t)));
  for (const [attr, name] of [["data-t-placeholder", "placeholder"], ["data-t-aria-label", "aria-label"], ["data-t-title", "title"]]) {
    for (const e of document.querySelectorAll(`[${attr}]`)) e.setAttribute(name, tx(e.getAttribute(attr)));
  }
  const wahl = $("sprache");
  const gemerkt = ladeSprache();
  wahl.replaceChildren(el("option", { value: "" }, tx("kopf.sprache_browser")),
    ...SPRACHEN.map((s) => el("option", { value: s, lang: s }, SPRACHNAMEN[s] || s)));
  wahl.value = gemerkt && SPRACHEN.includes(gemerkt) ? gemerkt : "";
}

// Namen der Sprachen in ihrer eigenen Sprache (so findet sie auch, wer die andere nicht liest)
const SPRACHNAMEN = { de: "Deutsch", en: "English" };

function spracheGewaehlt() {
  const s = $("sprache").value || null;
  speichereSprache(s);
  setzeSprache(s);
  ansager.vergiss?.();
  uebersetzeSeite();
  stand();
  // die offene Ansicht neu zeichnen (ihre Texte setzt app.js beim Zeichnen)
  if (zustand.verbindung?.token) oeffneNachAdresse();
  else if (zustand.ansicht === "koppeln") zeigeKoppeln();
  sage(tx("kopf.sprache_gewechselt"));
  $("sprache").focus();
}

function start() {
  setzeSprache(ladeSprache());
  uebersetzeSeite();
  verdrahte();
  $("sprache").addEventListener("change", spracheGewaehlt);
  window.referenzWeb = { zustand: zustandFuerTests, zugaenglichkeit };
  stand();
  zeige("verbinden");
  const g = zustand.gespeichert;
  $("adresse").value = g?.basis || "";
  // Wird die Seite vom Server selbst ausgeliefert (spaeter /web), ist "" der Server.
  if (g || location.pathname.startsWith("/web")) verbinde($("adresse").value);
}

start();
