// Einrichtung eines frischen Servers im Browser (Server-Sitzung 31, Auftrag 25 Punkt 2): fuer Kunden
// ohne Kommandozeile. Ohne DOM, laeuft im Browser und unter Node (Tests).
//
// Ablauf: `GET /server` nennt `einrichtung: offen` -> `POST /einrichtung` (ohne Token, nur aus dem
// eigenen Netz) legt den ersten Zugang mit `verwalten` an -> `GET /einrichtung/laufwerke` zeigt Platten
// mit Ordnern, in denen Videos liegen -> `POST /quellen` je gewaehltem Ordner -> Geraete koppeln, die
// Codes zeigt `GET /pairing`. Die Einstellungen des Umwandlers haben Vorgaben; die Seite zeigt sie nur.

import { bytesText } from "./verwaltung.js";
import { t as tx } from "./sprache.js";

/** Der Server wartet auf seine Einrichtung (`einrichtung` in `/server` oder `/gesundheit`). */
export function einrichtungOffen(auskunft) {
  return auskunft?.einrichtung === "offen";
}

/**
 * `POST /einrichtung` ohne Token: erster Zugang. Liefert das Ergebnis (`token`, `token_id`, `rechte`,
 * `schluessel_fingerabdruck`). Fehler: `403 nur_lokales_netz`, `409 schon_eingerichtet`.
 */
export async function einrichten(v, name) {
  const n = String(name ?? "").trim();
  if (!n) throw new Error(tx("ein.name_fehlt"));
  return (await v.anfrage("POST", "/einrichtung", { json: { name: n.slice(0, 64) }, ohneToken: true })).daten;
}

/** `GET /einrichtung/laufwerke` (Recht `verwalten`). */
export async function laufwerke(v) {
  return (await v.lies("/einrichtung/laufwerke"))?.eintraege || [];
}

/** Eine Zeile je Laufwerk: Pfad, Groesse, frei, Dateisystem. */
export function laufwerkZeile(l) {
  const teile = [l.pfad];
  if (Number.isFinite(l.groesse)) teile.push(`${bytesText(l.groesse)}${Number.isFinite(l.frei) ? `, ${bytesText(l.frei)} frei` : ""}`);
  if (l.dateisystem && l.dateisystem !== "ordner") teile.push(l.dateisystem);
  return teile.join(" · ");
}

/**
 * Vorschlaege aller Laufwerke als Liste zum Ankreuzen: `pfad`, `videos`, `laufwerk`, `ist_quelle`,
 * `gewaehlt`. Vorgewaehlt ist je Laufwerk der erste Vorschlag (der Server stellt den Ordner mit allen
 * Videos des Laufwerks nach vorn), ausser er ist schon Quelle oder liegt in einer.
 */
export function vorschlagsListe(lw) {
  const liste = [];
  for (const l of lw || []) {
    (l.vorschlaege || []).forEach((v, i) => {
      liste.push({ pfad: v.pfad, videos: v.videos, laufwerk: l.pfad, ist_quelle: !!v.ist_quelle,
        gewaehlt: i === 0 && !v.ist_quelle && !l.ist_quelle });
    });
  }
  return liste;
}

function liegtIn(pfad, ordner) {
  return pfad === ordner || ordner === "/" || pfad.startsWith(ordner.endsWith("/") ? ordner : ordner + "/");
}

/**
 * Gewaehlte Pfade ohne Ueberschneidung: ein Ordner in einem anderen gewaehlten faellt weg (der Server
 * lehnte ihn mit `409 quelle_ueberschneidung` ab). Reihenfolge bleibt.
 */
export function auswahlBereinigen(pfade) {
  const eindeutig = [...new Set(pfade)];
  return eindeutig.filter((p) => !eindeutig.some((q) => q !== p && liegtIn(p, q)));
}

/** Ist dieser Vorschlag durch einen anderen gewaehlten abgedeckt (zum Ausgrauen)? */
export function abgedeckt(pfad, gewaehlt) {
  return gewaehlt.some((q) => q !== pfad && liegtIn(pfad, q));
}

/**
 * `POST /quellen` je Pfad (Recht `verwalten`), nacheinander. Liefert `{ angelegt: [Quelle], fehler:
 * [{ pfad, fehler }] }`; ein Fehler haelt die anderen nicht auf.
 */
export async function quellenAnlegen(v, pfade) {
  const angelegt = [], fehler = [];
  for (const pfad of auswahlBereinigen(pfade)) {
    try {
      angelegt.push((await v.anfrage("POST", "/quellen", { json: { pfad } })).daten);
    } catch (e) {
      fehler.push({ pfad, fehler: e });
    }
  }
  return { angelegt, fehler };
}

/** `GET /pairing` (Recht `verwalten`): wartende Kopplungen mit Code, neueste zuerst. */
export async function wartendeKopplungen(v) {
  return (await v.lies("/pairing"))?.eintraege || [];
}

const ART = ["tv", "telefon", "tablet", "rechner", "web", "skript"];

/** Zeile je wartender Kopplung: Geraet, Art, Code in Dreiergruppen, gueltig bis. */
export function kopplungZeile(k, { jetzt = new Date() } = {}) {
  const code = String(k.code || "");
  const gruppiert = code.length === 6 ? `${code.slice(0, 3)} ${code.slice(3)}` : code;
  const rest = Math.max(0, Math.round((new Date(k.gueltig_bis) - jetzt) / 60000));
  const art = ART.includes(k.geraet_art) ? tx(`ein.art_${k.geraet_art}`) : (k.geraet_art || "");
  const name = k.geraet_name || tx("ein.geraet");
  // "Browser (Chrome)" ist schon als Browser erkennbar: kein zweites "(Browser)"
  const mitArt = art && !name.toLowerCase().includes(art.toLowerCase());
  return { geraet: [name, mitArt && `(${art})`].filter(Boolean).join(" "), code: gruppiert,
    gueltig: Number.isFinite(rest) ? tx("ein.noch_min", { min: rest }) : "" };
}

/**
 * Einstellungen des Umwandlers, die fuer den Anfang zaehlen, als Zeilen [Bezeichnung, Wert]. Die
 * Vorgaben passen fuer einen Pi; aendern geht spaeter unter Einstellungen.
 */
export function umwandlerZeilen(e) {
  if (!e) return [];
  // fehlende Felder heissen "aus" (openapi Einstellungen)
  const z = [[tx("ein.nur_nachts"), e.umwandlung_nachtfenster || tx("ein.jederzeit")]];
  if (e.umwandlung_gleichzeitig != null) z.push([tx("ein.gleichzeitig"), String(e.umwandlung_gleichzeitig)]);
  z.push([tx("ein.je_tag"), e.umwandlung_je_tag == null ? tx("ein.unbegrenzt") : String(e.umwandlung_je_tag)]);
  z.push([tx("ein.sicherung"), e.sicherung_taeglich ? tx("ein.sicherung_um", { zeit: e.sicherung_taeglich }) : tx("ein.nein")]);
  if (e.sicherung_taeglich && e.sicherung_ordner) {
    z.push([tx("ein.sicherung_ordner"), tx("ein.sicherung_staende", { pfad: e.sicherung_ordner, anzahl: e.sicherung_behalten ?? 7 })]);
  }
  return z;
}

// MARK: Taegliche Sicherung (Server-Sitzung 59)

/** Orte, an denen der Server Sicherungen ueber die API annimmt (sonst `sicherung_ordner_ort`). */
const SICHERUNGSORTE = ["/srv/", "/mnt/", "/media/", "/run/media/", "/Volumes/"];
export const SICHERUNGSNAME = ".cinevia-sicherung";

/**
 * Ordner fuer die taegliche Sicherung zur Auswahl: der jetzige zuerst, dann je Laufwerk `<pfad>/.cinevia-sicherung`,
 * das mit dem meisten freien Platz vorn (die Karte des Pi faellt am ehesten aus, also eine Platte). Leer, wenn der Server
 * `sicherung_ordner` nicht kennt (aeltere Server: Ordner nur in konfiguration.json). Eintraege `{ pfad, text, jetzt }`.
 */
export function sicherungsVorschlaege(lw, e) {
  if (!e || !("sicherung_ordner" in e)) return [];
  const liste = [];
  if (e.sicherung_ordner) liste.push({ pfad: e.sicherung_ordner, text: tx("ein.sicherung_jetzt", { pfad: e.sicherung_ordner }), jetzt: true });
  const platten = [...(lw || [])]
    .filter((l) => SICHERUNGSORTE.some((o) => l.pfad.startsWith(o)))
    .sort((a, b) => (b.frei ?? -1) - (a.frei ?? -1));
  for (const l of platten) {
    const pfad = `${l.pfad.replace(/\/+$/, "")}/${SICHERUNGSNAME}`;
    if (liste.some((x) => x.pfad === pfad)) continue;
    const frei = Number.isFinite(l.frei) ? `, ${bytesText(l.frei)} frei` : "";
    liste.push({ pfad, text: `${pfad}${frei}`, jetzt: false });
  }
  return liste;
}

/** `PATCH /einstellungen` fuer "Sicherung einschalten": Ordner (nur wenn anders) und Uhrzeit. */
export function sicherungsAenderung(e, ordner, zeit) {
  const a = {};
  if (ordner && ordner !== e?.sicherung_ordner) a.sicherung_ordner = ordner;
  const z = String(zeit || "").trim();
  if (!/^([01]\d|2[0-3]):[0-5]\d$/.test(z)) return { fehler: "HH:MM" };
  if (z !== e?.sicherung_taeglich) a.sicherung_taeglich = z;
  return { aenderung: a };
}

// MARK: Einlesen und Kopplung waehrend der Einrichtung (Server-Sitzung 53, Auftrag 47 Punkt 2)

/**
 * Stand des ersten Einlesens nach "Uebernehmen", aus `GET /einstellungen` (`einlesen`) und der Zahl der Titel
 * (`gesamt` von `GET /titel`). `vorher` ist `einlesen.zuletzt` vor dem Uebernehmen: fertig ist das Einlesen erst,
 * wenn keines laeuft und `zuletzt` sich danach geaendert hat (sonst hiesse ein Abruf vor dem Start schon "fertig").
 * Liefert `{ text, fertig, zustand }`; `zustand` wechselt nur mit Schritt und Ende (zum Vorlesen beim Wechsel).
 * Ein aelterer Server ohne `einlesen` gilt nach dem ersten Abruf mit Titeln als fertig.
 */
export function einlesenStand(einstellungen, { vorher = null, titel = null } = {}) {
  const ein = einstellungen?.einlesen;
  const anzahl = Number.isFinite(titel) ? tx("ein.anzahl_titel", { anzahl: titel }) : null;
  if (ein?.laeuft_seit) {
    const schritt = ["dateien", "technik", "abschluss"].includes(ein.schritt) ? tx(`ein.schritt_${ein.schritt}`) : tx("ein.schritt_sonst");
    const technik = ein.schritt === "technik" && Number.isFinite(ein.technik_gesamt) ? tx("ein.technik_von", { fertig: ein.technik_fertig ?? 0, gesamt: ein.technik_gesamt }) : "";
    return { text: tx("ein.einlesen_laeuft", { schritt, technik, bisher: titel > 0 ? tx("ein.bisher", { anzahl }) : "" }),
      fertig: false, zustand: `laeuft/${ein.schritt || ""}` };
  }
  const neu = ein ? (ein.zuletzt && ein.zuletzt !== vorher) : Number.isFinite(titel) && titel > 0;
  if (!neu) return { text: tx("ein.einlesen_gleich"), fertig: false, zustand: "wartet" };
  if (titel === 0) {
    return { text: tx("ein.einlesen_leer"),
      fertig: true, zustand: "fertig/leer" };
  }
  return { text: tx("ein.einlesen_fertig", { anzahl: anzahl ?? tx("ein.die_filme") }),
    fertig: true, zustand: "fertig" };
}

/**
 * Kopplungen, die seit dem letzten Abruf aus `GET /pairing` verschwunden sind: `ids` der Vorgaenger, `liste` die neue.
 * Ihr Stand kommt danach aus `GET /pairing/{id}` (`gekoppelt`, `abgelaufen`, `verworfen`).
 */
export function verschwundeneKopplungen(vorher, liste) {
  const jetzt = new Set((liste || []).map((k) => k.id));
  return (vorher || []).filter((k) => !jetzt.has(k.id));
}

/** Satz zum Ende einer Kopplung waehrend der Einrichtung (vorgelesen und in der Liste). */
export function kopplungEnde(k, status) {
  const g = kopplungZeile(k).geraet;
  if (status === "gekoppelt") return tx("ein.gekoppelt", { geraet: g });
  if (status === "abgelaufen") return tx("ein.abgelaufen", { geraet: g });
  if (status === "verworfen") return tx("ein.verworfen", { geraet: g });
  return null;
}

// MARK: Kopplung anderer Geraete und Einmal-Link (Server-Sitzung 86)

/** Adressen der Seite "Geraet koppeln": `#/kopplung` (Knopf der App), dazu `#koppeln` und `#/koppeln`. */
export function istKopplungsAdresse(hash) {
  return ["#/kopplung", "#kopplung", "#/koppeln", "#koppeln"].includes(hash || "");
}

/** Token aus `#/anmelden/<token>` (Link von `cinevia-server web-link`), sonst null. */
export function einmalLinkToken(hash) {
  const m = (hash || "").match(/^#\/anmelden\/(mh1_[A-Za-z0-9_-]{16,})$/);
  return m ? m[1] : null;
}

/**
 * Einmal-Link gegen einen eigenen Zugang tauschen: mit dem Link-Token (15 Minuten gueltig) ein neues, unbefristetes
 * Token mit denselben Rechten anlegen und das Link-Token widerrufen, damit der Link kein zweites Mal geht. `v.token`
 * ist das Link-Token; Ergebnis wie beim Koppeln.
 */
export async function einmalLinkTauschen(v, name) {
  const ich = (await v.anfrage("GET", "/ich")).daten;
  const neu = (await v.anfrage("POST", "/tokens", { json: { name, rechte: ich.rechte } })).daten;
  const alt = ich.token_id;
  v.token = neu.token;
  // mit dem neuen Token widerrufen (verwalten): scheitert es, laeuft das alte nach 15 Minuten ab
  await v.anfrage("DELETE", `/tokens/${encodeURIComponent(alt)}`).catch(() => {});
  return { token: neu.token, tokenId: neu.id, rechte: neu.rechte || ich.rechte };
}

/** `POST /pairing/{id}/freigeben` (Recht `verwalten`, Erweiterung `pairing_freigabe`). */
export async function kopplungFreigeben(v, id) {
  return (await v.anfrage("POST", `/pairing/${encodeURIComponent(id)}/freigeben`)).daten;
}

/** Kann der Server freigeben? Sonst bleibt es beim Eintippen am Geraet. */
export function kannFreigeben(auskunft) {
  return (auskunft?.erweiterungen || []).includes("pairing_freigabe");
}
