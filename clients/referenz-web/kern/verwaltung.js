// Verwaltung (Server-Sitzung 25): Auftraege, Einstellungen, Quellen und Server-Stand. Ohne DOM, laeuft
// im Browser und unter Node (Tests). Die Rechte stehen je Funktion; fehlt eines, wirft der Server 403 und
// `ProtokollFehler.detailWerte.recht` nennt es. Texte des Servers kommen ueber `feldtext` (de/en).

import { feldtext, meldungstext } from "./meldungen.js";
import { t, dezimal, codeText, locale } from "./sprache.js";

// MARK: Auftraege

export const AUFTRAGSSTATUS = ["wartet", "laeuft", "fertig", "fehler", "abgebrochen"];

/** `GET /auftraege` (Recht `lesen`), neueste zuerst; weiter mit `nach` = `weiter` der vorigen Seite. */
export async function auftraegeSeite(v, { status, art, nach, limit = 50 } = {}) {
  const d = await v.lies("/auftraege", { status, art, nach, limit });
  return { eintraege: d?.eintraege || [], weiter: d?.weiter || null };
}

/** `GET /auftraege/uebersicht` (Recht `lesen`). */
export async function auftraegeUebersicht(v) {
  return v.lies("/auftraege/uebersicht");
}

/**
 * `POST /auftraege/einreihen` (Recht `pflegen`): `probe` zaehlt nur (Vorschau), sonst werden bis zu
 * `grenze` Auftraege `video_umwandeln` angelegt.
 */
export async function einreihen(v, { grenze, probe = false, vorschaubilder } = {}) {
  const json = {};
  if (grenze != null) json.grenze = grenze;
  if (vorschaubilder) json.vorschaubilder = true;
  const r = await v.anfrage("POST", "/auftraege/einreihen", { json, abfrage: probe ? { probe: "1" } : undefined });
  return r.daten;
}

/**
 * Ergebnis von `einreihen` als Texte: Kopfzeile (Meldung des Servers), je Titel eine Zeile, und je
 * abgelehntem oder uebersprungenem Titel der Grund (de/en ueber `grund_code`).
 */
export function einreihungZeilen(r, { sprache } = {}) {
  if (!r) return { kopf: "", titel: [], gruende: [] };
  const titel = (r.titel || []).map((x) => [x.titel, x.jahr,
    x.staffel != null ? `S${String(x.staffel).padStart(2, "0")}E${String(x.folge ?? 0).padStart(2, "0")}` : null,
    Number.isFinite(x.dauer) ? dauerKurz(x.dauer) : null, x.auftrag_id, x.platz ? t("vw.platz", { platz: x.platz }) : null].filter((x) => x != null && x !== "").join(" · "));
  const gruende = [...(r.abgelehnt || []), ...(r.uebersprungen || [])]
    .map((g) => `${g.titel_id || g.pfad || ""}: ${feldtext(g, "grund", sprache)}`);
  return { kopf: feldtext(r, "meldung", sprache), titel, gruende };
}

/** Nur fuer `fehler` und `abgebrochen` (sonst antwortet der Server 409). */
export function wiederholbar(a) {
  return a?.status === "fehler" || a?.status === "abgebrochen";
}

/** `POST /auftraege/{id}/wiederholen` (Recht `pflegen`): `neu` false, wenn ein gleicher schon offen ist (200). */
export async function auftragWiederholen(v, id) {
  const r = await v.anfrage("POST", `/auftraege/${encodeURIComponent(id)}/wiederholen`);
  return { auftrag: r.daten, neu: r.status === 201 };
}

/** `DELETE /auftraege/{id}` (Recht `pflegen`), nur `wartet` und `laeuft`. */
export async function auftragAbbrechen(v, id) {
  return (await v.anfrage("DELETE", `/auftraege/${encodeURIComponent(id)}`)).daten;
}


/**
 * Zeilen [Bezeichnung, Wert] fuer die Uebersicht: Meldung des Servers in der Sprache, dann laufend seit,
 * naechster fertig, naechster Start, Ende etwa, belegter und freier Platz.
 */
export function uebersichtZeilen(u, { sprache, jetzt = new Date() } = {}) {
  if (!u) return [];
  const z = [[t("vw.stand"), feldtext(u, "meldung", sprache)]];
  if (u.laeuft_seit) z.push([t("vw.laeuft_seit"), zeitpunktText(u.laeuft_seit, jetzt)]);
  if (u.naechster_fertig) z.push([t("vw.naechster_fertig"), zeitpunktText(u.naechster_fertig, jetzt)]);
  if (u.naechster_start) z.push([t("vw.naechster_start"), zeitpunktText(u.naechster_start, jetzt) + (u.wartet_auf ? `, ${t("vw.wartet", { worauf: codeText("vw.wartet_auf_", u.wartet_auf) })}` : "")]);
  if (u.nachtfenster) z.push([t("einstellungen.nachtfenster"), `${u.nachtfenster} (${t(u.nachtfenster_offen ? "vw.offen" : "vw.zu")})`]);
  if (u.je_tag != null) z.push([t("vw.heute_begonnen"), t("vw.von", { teil: u.heute_begonnen, ganz: u.je_tag })]);
  if (u.fertig_etwa) z.push([t("vw.alle_fertig"), zeitpunktText(u.fertig_etwa, jetzt)]);
  // Begleitton (Auftrag Server 70): "n von m Fassungen haben Begleitton", Schlange an/aus und warum sie steht
  const b = u.begleitton;
  if (b && b.betroffen > 0) {
    const teile = [t("vw.begleitton_wert", { mit: b.mit, betroffen: b.betroffen })];
    if (b.laeuft) teile.push(t("vw.begleitton_laeuft"));
    if (b.ungueltig) teile.push(t("vw.begleitton_ungueltig", { anzahl: b.ungueltig }));
    if (b.fehler) teile.push(t("vw.begleitton_fehler", { anzahl: b.fehler }));
    if (b.angehalten) teile.push(codeText("vw.begleitton_angehalten_", b.angehalten));
    z.push([t("vw.begleitton"), teile.join(", ")]);
  }
  if (Number.isFinite(u.belegt)) z.push([t("vw.belegt"), t("vw.belegt_wert", { belegt: bytesText(u.belegt), video: bytesText(u.belegt_video) })]);
  if (Number.isFinite(u.platz_geschaetzt)) z.push([t("vw.platz_offen"), t("vw.etwa", { wert: bytesText(u.platz_geschaetzt) })]);
  for (const f of u.frei || []) z.push([t("vw.frei_auf", { quelle: f.quelle_id }), bytesText(f.frei)]);
  // Umwandler der letzten 15 Minuten (Server-Sitzung 33); fehlt ihm ffmpeg, steht das vorn
  // Fehlt nur tesseract (Server-Sitzung 46), nimmt er die anderen Arten, nur untertitel_erkennen nicht
  for (const w of u.umwandler || []) {
    const wer = t("vw.umwandler", { name: w.name }) + (w.umwandler?.version ? ` (${w.umwandler.version})` : "");
    const zuletzt = t("vw.zuletzt", { wann: zeitpunktText(w.zuletzt, jetzt) });
    const arten = w.arten || [];
    const fehlt = w.fehlt || [];
    if (fehlt.length && !arten.length) {
      z.push([wer, t("vw.umwandler_nichts", { fehlt: fehlt.join(", "), installieren: fehlt.map((x) => INSTALLIEREN[x] || x).join("; "), zuletzt })]);
    } else if (fehlt.length) {
      z.push([wer, t("vw.umwandler_teils", { arten: arten.join(", "), fehlt: fehlt.join(", "), kein: fehlt.includes("tesseract") ? "untertitel_erkennen" : fehlt.join(", "),
        installieren: fehlt.map((x) => INSTALLIEREN[x] || x).join("; "), zuletzt })]);
    } else {
      z.push([wer, t("vw.umwandler_bereit", { arten: arten.join(", ") || t("vw.nichts"), zuletzt })]);
    }
  }
  return z;
}

/** Eine Zeile je Auftrag: Status, Art, Ziel, Fortschritt oder Platz, Meldung. */
export function auftragZeile(a, { sprache, jetzt = new Date() } = {}) {
  const teile = [a.art, a.titel_id, a.datei_id, spurText(a)].filter(Boolean);
  let stand = "";
  if (a.status === "laeuft") {
    stand = [Number.isFinite(a.fortschritt) ? `${Math.round(a.fortschritt * 100)} %` : null,
      Number.isFinite(a.restzeit) ? t("vw.noch", { wert: dauerKurz(a.restzeit) }) : null,
      a.begonnen_am ? t("vw.seit", { wann: zeitpunktText(a.begonnen_am, jetzt) }) : null].filter(Boolean).join(", ");
  } else if (a.status === "wartet") {
    stand = a.platz ? t("vw.platz", { platz: a.platz }) : "";
  } else if (a.beendet_am) {
    stand = zeitpunktText(a.beendet_am, jetzt);
  }
  return { id: a.id, status: a.status, was: teile.join(" · "), stand, meldung: feldtext(a, "meldung", sprache),
    ergebnis: erkannteDatei(a) };
}

// MARK: Untertitel erkennen (Server-Sitzung 47, Auftrag 41 Punkt 2; docs/umwandler.md 11)

/** Werkzeug, ohne das ein Umwandler die Art nicht bekommt (`fehlt` in der Uebersicht). */
export function werkzeugFuer(art) {
  return art === "untertitel_erkennen" ? "tesseract" : "ffmpeg";
}

const INSTALLIEREN = {
  tesseract: "sudo apt install tesseract-ocr tesseract-ocr-deu tesseract-ocr-eng (macOS: brew install tesseract tesseract-lang)",
  ffmpeg: "sudo apt install ffmpeg",
};

/** "Spur 5 (pgs, ger)" fuer `untertitel_erkennen`, sonst null. */
export function spurText(a) {
  if (a?.art !== "untertitel_erkennen") return null;
  const p = a.parameter || {};
  const wie = [p.format, p.sprache].filter(Boolean).join(", ");
  return `${t("vw.spur", { spur: p.spur ?? "?" })}${wie ? ` (${wie})` : ""}`;
}

/**
 * Name der erkannten Datei beim Abschluss: `meldung_werte.datei` zu `meldung_code: untertitel_erkannt` (Server ab
 * Sitzung 47), sonst aus dem Text ("Untertitel erkannt: Film (2001).de.ocr.vtt", Server-Sitzung 46). null, solange
 * der Auftrag nicht fertig ist.
 */
export function erkannteDatei(a) {
  if (a?.art !== "untertitel_erkennen" || a.status !== "fertig") return null;
  if (a.meldung_code === "untertitel_erkannt" && typeof a.meldung_werte?.datei === "string") return a.meldung_werte.datei;
  const m = /^Untertitel erkannt: (.+)$/.exec(a.meldung || "");
  return m ? m[1] : null;
}

/**
 * Die Spur ab 10001, zu der das Ergebnis geworden ist, aus `GET /dateien/{id}/untertitel` (Feld `datei`); ohne
 * passenden Namen die erste erkannte (`.ocr.vtt`, `.ocr-2.vtt` ...). null, wenn keine da ist.
 */
export function erkannteSpur(a, spuren) {
  const ext = (spuren || []).filter((s) => s.spur >= 10001 && s.datei);
  const name = erkannteDatei(a);
  const endet = (s, n) => s.datei === n || s.datei.endsWith("/" + n);
  return (name && ext.find((s) => endet(s, name))) || ext.find((s) => /\.ocr(-\d+)?\.vtt$/.test(s.datei)) || null;
}

/**
 * Naechster Schritt fuer einen Auftrag, den sonst keiner vergibt oder der gescheitert ist, mit dem Code aus der
 * Uebersicht (`fehlt: tesseract`); null, wenn nichts zu tun ist. `u`: Antwort von `GET /auftraege/uebersicht`.
 */
export function naechsterSchritt(a, u) {
  if (!a || !["wartet", "fehler"].includes(a.status)) return null;
  const werkzeug = werkzeugFuer(a.art);
  const umwandler = u?.umwandler || [];
  const koennen = umwandler.filter((w) => (w.arten || []).includes(a.art));
  const ohne = umwandler.filter((w) => (w.fehlt || []).includes(werkzeug));
  const meldetFehlen = a.status === "fehler" && new RegExp(`${werkzeug}\\b`).test(a.meldung || "") && /(braucht|fehlt|not found|nicht gefunden)/i.test(a.meldung || "");
  if (!koennen.length && (ohne.length || meldetFehlen)) {
    const wer = ohne.map((w) => w.name).join(", ");
    return t(a.status === "fehler" ? "vw.fehlt_werkzeug_fehler" : "vw.fehlt_werkzeug", { werkzeug, wer: wer ? ` (${t("vw.umwandler", { name: wer })})` : "",
      installieren: INSTALLIEREN[werkzeug] });
  }
  if (a.status === "wartet" && u && !umwandler.length) {
    return t("vw.kein_umwandler");
  }
  if (a.status === "fehler" && a.art === "untertitel_erkennen") {
    return /kein Text erkannt/.test(a.meldung || "")
      ? t("vw.kein_text")
      : t("vw.wiederholen_neu");
  }
  return null;
}

/** Bildspuren einer Fassung, die sich erkennen lassen: PGS und VobSub einer Datei (nicht in einem Abbild). */
export function erkennbareSpuren(fassung) {
  const tk = fassung?.technik || {};
  if (["iso", "img"].includes(tk.container)) return [];
  return (tk.untertitel || []).filter((u) => u.format === "pgs" || u.format === "vobsub");
}

/** Recht fuer das Anlegen aus der Detailseite: der Knopf erscheint nur mit `verwalten` (der Server verlangt `pflegen`). */
export function darfErkennen(rechte) {
  return Array.isArray(rechte) && rechte.includes("verwalten");
}

/** `GET /ich` (jedes Token): die Rechte des eigenen Tokens; null, wenn der Server sie nicht nennt. */
export async function eigeneRechte(v) {
  const ich = await v.lies("/ich");
  return Array.isArray(ich?.rechte) ? ich.rechte : null;
}

/**
 * `POST /auftraege` mit `art: untertitel_erkennen` (Recht `pflegen`): `neu` false, wenn fuer dieselbe Spur schon einer
 * offen ist (200). Ohne `sprache` nimmt der Server die der Spur.
 */
export async function untertitelErkennen(v, dateiId, spur, { sprache } = {}) {
  const parameter = { spur };
  if (sprache) parameter.sprache = sprache;
  const r = await v.anfrage("POST", "/auftraege", { json: { art: "untertitel_erkennen", datei_id: dateiId, parameter } });
  return { auftrag: r.daten, neu: r.status === 201 };
}

// MARK: Einstellungen

export const EINSTELLUNGSFELDER = ["umwandlung_nachtfenster", "umwandlung_reihenfolge", "umwandlung_gleichzeitig", "umwandlung_je_tag", "sicherung_taeglich",
  "untertitel_automatisch", "untertitel_je_tag", "sicherung_ordner", "sicherung_behalten", "begleitton_automatisch"];
/** Felder, die erst Server ab Sitzung 59 kennen: nur senden, wenn die GET-Antwort sie nennt. */
const UNTERTITELFELDER = ["untertitel_automatisch", "untertitel_je_tag"];
const SICHERUNGSFELDER = ["sicherung_ordner", "sicherung_behalten"];
/** Begleitton-Schlange (Auftrag Server 70): nur an Server senden, die das Feld nennen. */
const BEGLEITTONFELDER = ["begleitton_automatisch"];

/** `GET /einstellungen` (Recht `verwalten`). */
export async function einstellungenLesen(v) {
  return v.lies("/einstellungen");
}

/** `PATCH /einstellungen` (Recht `verwalten`); `aenderung` aus `einstellungsAenderung`. */
export async function einstellungenAendern(v, aenderung) {
  return (await v.anfrage("PATCH", "/einstellungen", { json: aenderung })).daten;
}

const NACHTFENSTER = /^([01]\d|2[0-3]):[0-5]\d-([01]\d|2[0-3]):[0-5]\d$/;
const UHRZEIT = /^([01]\d|2[0-3]):[0-5]\d$/;

/** Formularwerte (Texte wie aus `<input>`) als Werte der API; leer heisst `null` (aus). */
export function einstellungsWerte(formular) {
  const fehler = {};
  const text = (k) => String(formular[k] ?? "").trim();
  const ganz = (k, von, bis) => {
    const roh = text(k);
    if (!roh) return null;
    const n = Number(roh);
    if (!Number.isInteger(n) || n < von || n > bis) { fehler[k] = t("vw.ganze_zahl", { von, bis }); return undefined; }
    return n;
  };
  const w = {};
  const nf = text("umwandlung_nachtfenster");
  if (nf && !NACHTFENSTER.test(nf)) fehler.umwandlung_nachtfenster = t("vw.nachtfenster_form");
  else w.umwandlung_nachtfenster = nf || null;
  const r = text("umwandlung_reihenfolge");
  if (!["weiterschauen", "angelegt"].includes(r)) fehler.umwandlung_reihenfolge = t("vw.reihenfolge_form");
  else w.umwandlung_reihenfolge = r;
  const g = ganz("umwandlung_gleichzeitig", 1, 16);
  if (g !== undefined) w.umwandlung_gleichzeitig = g;
  const j = ganz("umwandlung_je_tag", 1, 1000);
  if (j !== undefined) w.umwandlung_je_tag = j;
  const s = text("sicherung_taeglich");
  if (s && !UHRZEIT.test(s)) fehler.sicherung_taeglich = "HH:MM, leer = aus";
  else w.sicherung_taeglich = s || null;
  // Untertitel nachts von selbst erkennen (Server-Sitzung 59): an/aus und Grenze je Nacht (leer = ohne Grenze)
  const ua = text("untertitel_automatisch");
  if (ua) {
    if (!["an", "aus"].includes(ua)) fehler.untertitel_automatisch = "an, aus";
    else w.untertitel_automatisch = ua === "an";
  }
  if ("untertitel_je_tag" in formular) {
    const uj = ganz("untertitel_je_tag", 1, 1000);
    if (uj !== undefined) w.untertitel_je_tag = uj;
  }
  // Ordner und Staende der Sicherung (Server-Sitzung 59): leer = wieder aus konfiguration.json
  if ("sicherung_ordner" in formular) {
    const o = text("sicherung_ordner");
    if (o && (!o.startsWith("/") || o.split("/").some((t) => t === "." || t === ".."))) fehler.sicherung_ordner = t("vw.ordner_absolut");
    else w.sicherung_ordner = o || null;
  }
  if ("sicherung_behalten" in formular) {
    const b = ganz("sicherung_behalten", 3, 90);
    if (b !== undefined) w.sicherung_behalten = b;
  }
  const ba = text("begleitton_automatisch");
  if (ba) {
    if (!["an", "aus"].includes(ba)) fehler.begleitton_automatisch = "an, aus";
    else w.begleitton_automatisch = ba === "an";
  }
  return { werte: w, fehler };
}

/**
 * Eigener TMDB-Schluessel (Server-Sitzung 65): `{ aenderung }` fuer `PATCH /einstellungen` oder `{ fehler }`. Wie der
 * Server: 16 bis 1024 sichtbare ASCII-Zeichen ohne Leerzeichen (v3-Schluessel oder v4-Lese-Token).
 */
export function tmdbAenderung(text) {
  const s = String(text ?? "").trim();
  if (!s) return { fehler: t("tmdb.leer") };
  if (s.length < 16 || s.length > 1024 || !/^[!-~]+$/.test(s)) return { fehler: t("tmdb.format") };
  return { aenderung: { tmdb_schluessel: s } };
}

/** Stand des TMDB-Schluessels aus `GET /einstellungen`; `null` bei Servern ohne das Feld (Bereich ausblenden). */
export function tmdbStand(e) {
  if (!e || typeof e.tmdb_schluessel_gesetzt !== "boolean") return null;
  if (!e.tmdb_schluessel_gesetzt) return t("tmdb.aus");
  const h = e.herkunft?.tmdb_schluessel;
  return t(h === "konfiguration" ? "tmdb.an_konfiguration" : "tmdb.an");
}

/**
 * Nur die geaenderten Felder fuer `PATCH /einstellungen` (fehlende bleiben am Server, wie sie sind).
 * `bisher` ist die GET-Antwort; ein dort fehlendes Feld gilt als `null`. Nur neue Namen.
 */
export function einstellungsAenderung(bisher, werte) {
  const a = {};
  for (const k of EINSTELLUNGSFELDER) {
    if (!(k in werte)) continue;
    if (UNTERTITELFELDER.includes(k) && !(bisher && "untertitel_automatisch" in bisher)) continue;
    if (SICHERUNGSFELDER.includes(k) && !(bisher && "sicherung_ordner" in bisher)) continue;
    if (BEGLEITTONFELDER.includes(k) && !(bisher && "begleitton_automatisch" in bisher)) continue;
    const alt = bisher?.[k] ?? (k === "umwandlung_je_tag" ? bisher?.umwandlungen_je_tag ?? null : null);
    if (werte[k] !== alt) a[k] = werte[k];
  }
  return a;
}

/** Formularwerte aus der GET-Antwort (leere Texte fuer fehlende Felder). */
export function einstellungsFormular(e) {
  const f = {};
  for (const k of EINSTELLUNGSFELDER) {
    const w = e?.[k] ?? (k === "umwandlung_je_tag" ? e?.umwandlungen_je_tag : undefined);
    f[k] = w == null ? "" : typeof w === "boolean" ? (w ? "an" : "aus") : String(w);
  }
  if (!f.untertitel_automatisch) f.untertitel_automatisch = "an";
  if (!f.begleitton_automatisch) f.begleitton_automatisch = "aus";
  if (!f.umwandlung_reihenfolge) f.umwandlung_reihenfolge = "weiterschauen";
  return f;
}

// MARK: Quellen

/** `GET /quellen` (Recht `lesen`). */
export async function quellen(v) {
  return (await v.lies("/quellen"))?.eintraege || [];
}

/** `GET /quellen/{id}` (Recht `lesen`), mit `verwaiste_sidecars`. */
export async function quelle(v, id) {
  return v.lies(`/quellen/${encodeURIComponent(id)}`);
}

/** `POST /quellen/{id}/aufraeumen` (Recht `pflegen`); `probe` zeigt nur, was geschaehe. */
export async function aufraeumen(v, id, { probe = false } = {}) {
  return (await v.anfrage("POST", `/quellen/${encodeURIComponent(id)}/aufraeumen`, { abfrage: probe ? { probe: "1" } : undefined })).daten;
}

/** `POST /quellen/{id}/scannen` (Recht `pflegen`): legt einen Scan an (`202`, Auftrag `art: scan`); `pfad` nur
 * dieser Ordner, `pruefsummen` danach SHA-256 fuer Dateien ohne. `409 scan_laeuft` wirft `ProtokollFehler` mit
 * `auftrag_id` des laufenden. */
export async function scannen(v, id, { pfad, pruefsummen } = {}) {
  const json = pfad || pruefsummen ? { ...(pfad ? { pfad } : {}), ...(pruefsummen ? { pruefsummen: true } : {}) } : undefined;
  return (await v.anfrage("POST", `/quellen/${encodeURIComponent(id)}/scannen`, { json })).daten;
}

/** `GET /auftraege/{id}` (Recht `lesen`), etwa um einen Scan bis `fertig` zu verfolgen. */
export async function auftragLesen(v, id) {
  return v.lies(`/auftraege/${encodeURIComponent(id)}`);
}

/** Ob ein Auftrag noch offen ist (`wartet`, `laeuft`). */
export function offen(a) { return a?.status === "wartet" || a?.status === "laeuft"; }

/** `GET /quellen/{id}/inhalt` (Recht `verwalten`): eine Seite der Dateien, Filter `pfad`, `medienart`, `sidecar`. */
export async function quelleInhalt(v, id, { pfad, medienart, sidecar, nach, limit = 100 } = {}) {
  const abfrage = {};
  if (pfad) abfrage.pfad = pfad;
  if (medienart) abfrage.medienart = medienart;
  if (sidecar) abfrage.sidecar = sidecar;
  if (nach) abfrage.nach = nach;
  abfrage.limit = String(limit);
  const d = await v.lies(`/quellen/${encodeURIComponent(id)}/inhalt`, abfrage);
  return { eintraege: d?.eintraege || [], weiter: d?.weiter || null };
}


/** Eine Zeile je Datei aus `quelleInhalt`: Pfad, Art und Groesse, Fassungen, Sidecar, Grund. `warnung`, wenn
 * etwas zu tun sein koennte (verwaist, Video ohne Titel, wird kopiert). */
export function inhaltZeile(e) {
  const zugeordnet = e.datei_ids?.length ? e.datei_ids.join(", ") : null;
  const medien = e.medienart === "video" || e.medienart === "abbild";
  const teile = [e.medienart, bytesText(e.groesse), zugeordnet || (medien ? t("vw.keinem_titel") : null),
    e.sidecar ? codeText("vw.sidecar_", e.sidecar) : null, e.verfuegbar_grund ? codeText("vw.grund_", e.verfuegbar_grund) : null,
    e.sha256 ? `SHA-256 ${e.sha256.slice(0, 12)}…` : null];
  return { pfad: e.pfad, text: teile.filter(Boolean).join(" · "),
    warnung: e.sidecar === "verwaist" || !!e.verfuegbar_grund || (medien && !zugeordnet) };
}

/** Eine Zeile je verwaister Sidecar: Pfad, Groesse, seit wann, Titel, woran sie haengt. */
export function verwaistZeile(s, { jetzt = new Date() } = {}) {
  const titel = (s.titel || []).map((x) => [x.titel, x.jahr, x.im_katalog ? x.id : t("vw.nicht_im_katalog"),
    x.haengt?.length ? t("vw.haengt_an", { titel: x.haengt.join(t("vw.und")) }) : null].filter(Boolean).join(" · "));
  return { pfad: s.pfad, groesse: Number.isFinite(s.groesse) ? bytesText(s.groesse) : "", seit: s.fehlt_seit ? zeitpunktText(s.fehlt_seit, jetzt) : "", titel };
}

/** Eine Zeile je Link der Quelle (`Quelle.links`): Pfad, Ziel (nur mit `pflegen`), Art, verfolgt oder warum nicht. */
export function linkZeile(l) {
  const stand = l.verfolgt ? t("vw.link_verfolgt") : [t("vw.link_nicht_verfolgt"), l.grund ? codeText("vw.linkgrund_", l.grund) : null].filter(Boolean).join(": ");
  return { pfad: l.ziel ? `${l.pfad} → ${l.ziel}` : l.pfad, text: [codeText("vw.link_", l.art), stand].join(" · "), warnung: !l.verfolgt };
}

/** `GET /quellen/{id}/befunde` (Recht `verwalten`, nur lesend): verwaiste Sidecars mit Grund, Kandidat und Vorschlag. */
export async function quelleBefunde(v, id) {
  return v.lies(`/quellen/${encodeURIComponent(id)}/befunde`);
}


/** Eine Zeile je Befund: Pfad, Grund und Groesse, Titel, Kandidat (wo, woran er passt), Vorschlag als Text.
 * `warnung`, wenn ein Kandidat da ist (dann lohnt sich ein Blick, bevor man aufraeumt). */
export function befundZeile(b, { sprache, jetzt = new Date() } = {}) {
  const titel = (b.titel || []).map((x) => [x.titel, x.jahr, x.im_katalog ? x.id : t("vw.nicht_im_katalog"),
    x.haengt?.length ? t("vw.haengt_an", { titel: x.haengt.join(t("vw.und")) }) : null].filter(Boolean).join(" · "));
  const k = b.kandidat;
  const kandidat = k ? t("vw.kandidat", { ort: `${k.quelle_id}:${k.pfad}`, groesse: bytesText(k.groesse), passt: codeText("vw.passt_", k.passt) })
    + (b.kandidaten > 1 ? t("vw.weitere", { anzahl: b.kandidaten - 1 }) : "") : t("vw.kein_kandidat");
  return {
    pfad: b.pfad,
    kopf: [codeText("vw.befund_", b.grund), Number.isFinite(b.groesse) ? bytesText(b.groesse) : null,
      b.fehlt_seit ? t("quellen.fehlt_seit", { seit: zeitpunktText(b.fehlt_seit, jetzt) }) : null].filter(Boolean).join(" · "),
    titel, kandidat, vorschlag: b.vorschlag,
    vorschlagText: meldungstext(b.vorschlag_code, b.vorschlag_werte, b.vorschlag_text, sprache),
    warnung: !!k,
  };
}

/** Kopfzeile der Befunde: Zahlen und Vorschlaege. */
export function befundeKopf(r) {
  if (!r) return "";
  const v = Object.entries(r.vorschlaege || {}).sort(([a], [b]) => a.localeCompare(b)).map(([n, z]) => `${z} ${n}`).join(", ");
  return t("vw.befunde_kopf", { anzahl: r.befunde?.length ?? 0, abbild: r.abbild_fehlt, sidecar: r.sidecar_verwaist, katalog: r.titel_im_katalog,
    kandidat: r.mit_kandidat }) + (v ? t("vw.vorschlaege", { liste: v }) : "");
}

/** Ergebnis von `aufraeumen` als Zeilen: Meldung, dann je bleibende Sidecar ihr Grund, dann Fehler. */
export function aufraeumenZeilen(r, { sprache } = {}) {
  if (!r) return [];
  return [feldtext(r, "meldung", sprache),
    ...(r.bleibt || []).map((b) => `${b.pfad}: ${feldtext(b, "grund", sprache)}`),
    ...(r.fehler || []).map((f) => t("vw.nicht_verschoben", { fehler: f }))];
}

// MARK: Server

/** `GET /server` und `GET /gesundheit` (beide ohne Recht) zusammen. */
export async function serverStand(v) {
  const [auskunft, gesundheit] = await Promise.all([
    v.anfrage("GET", "/server", { ohneToken: true }).then((r) => r.daten),
    v.anfrage("GET", "/gesundheit", { ohneToken: true }).then((r) => r.daten),
  ]);
  return { auskunft, gesundheit };
}

// MARK: Aktualisierung (Server-Sitzung 32)

/** `GET /aktualisierung` (Recht `verwalten`): Stand der Selbstaktualisierung. */
export async function aktualisierungLesen(v) {
  return (await v.anfrage("GET", "/aktualisierung")).daten;
}

/** `POST /aktualisierung/pruefen` (`verwalten`): Freigabeliste jetzt lesen; Antwort der neue Stand. */
export async function aktualisierungPruefen(v) {
  return (await v.anfrage("POST", "/aktualisierung/pruefen")).daten;
}

/** `POST /aktualisierung/einspielen` (`verwalten`) mit der erwarteten Fassung; `202` mit `zustand: laeuft`,
 * `409 keine_aktualisierung`, `409 aktualisierung_laeuft` oder `409 stream_laeuft` als `ProtokollFehler`.
 * Laeuft ein Stream, wartet der Server bis zu zehn Minuten (`schritt: warten`); `trotzStream` spielt sofort ein,
 * der Neustart wird den Zuschauern angekuendigt (Server-Sitzung 42). */
export async function aktualisierungEinspielen(v, version, { trotzStream = false } = {}) {
  const json = version ? { version } : {};
  if (trotzStream) json.trotz_stream = true;
  return (await v.anfrage("POST", "/aktualisierung/einspielen", { json })).daten;
}

/** Zustand einer Aktualisierung fuer Menschen ("aktuell", "neue Fassung verfügbar", ...). */
export const aktualisierungZustand = (z) => codeText("akt.zustand_", z);

/** Zeilen [Bezeichnung, Wert] fuer den Abschnitt Aktualisierung. */
export function aktualisierungZeilen(a, { jetzt = new Date(), sprache } = {}) {
  if (!a) return [];
  const z = [[t("akt.laufende_fassung"), a.version]];
  if (!a.kanal) { z.push([t("akt.kanal"), t("akt.kanal_aus")]); return z; }
  z.push([t("akt.kanal"), a.kanal]);
  z.push([t("akt.zuletzt_nachgesehen"), a.zuletzt_geprueft ? zeitpunktText(a.zuletzt_geprueft, jetzt) : t("akt.noch_nicht")]);
  if (a.verfuegbar) z.push([t("akt.verfuegbar"), [a.verfuegbar.version, a.verfuegbar.datum, a.verfuegbar.hinweis].filter(Boolean).join(" · ")]);
  let stand = aktualisierungZustand(a.zustand);
  if (a.zustand === "laeuft") stand += `: ${codeText("akt.schritt_", a.schritt) || "…"}${Number.isFinite(a.prozent) ? ` ${a.prozent} %` : ""}`;
  if (a.zustand === "laeuft" && a.schritt === "warten" && a.wartet_bis) stand += ` (${t("akt.hoechstens_bis", { zeit: uhrzeit(a.wartet_bis) })})`;
  if (a.zustand === "laeuft" && a.neustart_um && (a.schritt === "ankuendigung" || a.schritt === "einspielen")) stand += ` (${t("akt.ab", { zeit: uhrzeit(a.neustart_um) })})`;
  if (a.zustand === "fertig" && a.neustart_noetig) stand += `, ${t("akt.neustart_noetig")}`;
  z.push([t("vw.stand"), stand]);
  // detail_code (Server-Sitzung 53): Text in der Sprache des Browsers, mit naechstem Schritt (etwa Zertifikat des Kanals)
  const detail = feldtext(a, "detail", sprache);
  if (a.grund) z.push([t("akt.grund"), codeText("akt.grund_", a.grund) + (detail ? ` (${detail})` : "")]);
  if (a.kanal_vertrauen) z.push([t("akt.vertrauen"), kanalVertrauenText(a.kanal_vertrauen, { jetzt })]);
  z.push([t("akt.weg"), codeText("akt.weg_", a.weg)]);
  if (a.hinweis) z.push([t("akt.hinweis"), a.hinweis]);
  return z;
}

// MARK: Vertrauen in den Kanal (Server-Sitzung 53)

/** `GET /aktualisierung/kanal/zertifikat` (`verwalten`): Zertifikat, das der Kanal jetzt zeigt. `409 kanal_ohne_tls`,
 * `409 keine_aktualisierung`, `502 kanal_nicht_erreichbar` als `ProtokollFehler`. */
export async function kanalZertifikatLesen(v) {
  return (await v.anfrage("GET", "/aktualisierung/kanal/zertifikat")).daten;
}

/** `PUT /aktualisierung/kanal/vertrauen` mit genau dem gezeigten Fingerabdruck; der Server liest das Zertifikat erneut
 * und speichert nur bei Gleichheit (`409 kanal_fingerabdruck_passt_nicht`). Antwort: neuer Stand der Aktualisierung. */
export async function kanalVertrauenSetzen(v, fingerabdruck) {
  return (await v.anfrage("PUT", "/aktualisierung/kanal/vertrauen", { json: { fingerabdruck } })).daten;
}

/** `DELETE /aktualisierung/kanal/vertrauen`: im Web-Client bestaetigten Fingerabdruck vergessen. */
export async function kanalVertrauenEntfernen(v) {
  return (await v.anfrage("DELETE", "/aktualisierung/kanal/vertrauen")).daten;
}

/** Fingerabdruck in Vierergruppen, zum Vergleichen mit dem, den der Betreiber nennt (Base64, 44 Zeichen). */
export function fingerabdruckGruppen(f) {
  return String(f || "").match(/.{1,4}/g)?.join(" ") || "";
}

/** Wie der Server dem Kanal traut. */
export function kanalVertrauenText(k, { jetzt = new Date() } = {}) {
  if (!k) return "";
  // vorgabe (Server-Sitzung 59): im Server festgenagelt fuer seinen Vorgabe-Kanal
  const quelle = t(k.quelle === "konfiguration" ? "kanal.in_konfiguration" : k.quelle === "vorgabe" ? "kanal.vorgabe" : "kanal.im_web_bestaetigt");
  if (k.art === "fingerabdruck") {
    return `${t("kanal.fingerabdruck", { fingerabdruck: fingerabdruckGruppen(k.fingerabdruck) })}, ${quelle}${k.gesetzt_am ? ` ${zeitpunktText(k.gesetzt_am, jetzt)}` : ""}`;
  }
  if (k.art === "ca_datei") return `${t("kanal.ca_datei", { datei: k.ca_datei })}, ${quelle}`;
  return t("kanal.system_zertifikate");
}

/** Was der Abschnitt zum Zertifikat des Kanals anbietet: ansehen (nur https), entfernen (nur im Web-Client gesetzt);
 * steht das Vertrauen in der Konfiguration, aendert es nur die Konfiguration. */
export function kanalVertrauenAngebot(a) {
  const https = !!a?.kanal && /^https:/i.test(a.kanal);
  // ohne eigenes Vertrauen meldet der Server `art: system` (Quelle Konfiguration): bestaetigen geht dann
  const konfiguration = a?.kanal_vertrauen?.quelle === "konfiguration" && a.kanal_vertrauen.art !== "system";
  return { ansehen: https, bestaetigen: https && !konfiguration, entfernen: https && a?.kanal_vertrauen?.quelle === "web" };
}

/** Zeilen [Bezeichnung, Wert] zum Zertifikat des Kanals. */
export function kanalZertifikatZeilen(z, { jetzt = new Date() } = {}) {
  if (!z) return [];
  const r = [[t("kanal.rechner"), `${z.rechner}:${z.port}`], [t("kanal.fingerabdruck_kopf"), fingerabdruckGruppen(z.fingerabdruck)]];
  if (z.betreff) r.push([t("kanal.ausgestellt_fuer"), z.betreff]);
  if (z.aussteller) r.push([t("kanal.ausgestellt_von"), z.selbst_signiert ? `${z.aussteller} (${t("kanal.selbst_signiert")})` : z.aussteller]);
  if (z.gueltig_bis) {   // mit Jahr: Zertifikate gelten oft Jahre
    const d = new Date(z.gueltig_bis);
    r.push([t("kanal.gueltig_bis"), Number.isNaN(d.getTime()) ? z.gueltig_bis
      : d.toLocaleDateString(locale(), { day: "2-digit", month: "2-digit", year: "numeric" }) + (d < jetzt ? `, ${t("kanal.abgelaufen")}` : "")]);
  }
  r.push([t("vw.stand"), t(z.system_vertraut ? "kanal.stand_system" : z.vertraut ? "kanal.stand_vertraut" : "kanal.stand_nicht")]);
  r.push([t("kanal.sha256"), z.zertifikat_sha256]);
  return r;
}

function uhrzeit(iso) {
  const d = new Date(iso);
  return Number.isNaN(d.getTime()) ? iso : d.toLocaleTimeString(locale(), { hour: "2-digit", minute: "2-digit" });
}

/** Der letzte Lauf hat vergeblich auf das Ende der Streams gewartet: "trotzdem einspielen" anbieten. */
export function trotzStreamAngebot(a) {
  return !!a && a.zustand === "fehlgeschlagen" && a.grund === "stream_laeuft" && !!a.verfuegbar;
}

/** Fassung, die sich jetzt einspielen laesst (Knopf), sonst `null`. */
export function einspielbar(a) {
  if (!a?.kanal || !a.verfuegbar || a.zustand === "laeuft") return null;
  return a.zustand === "verfuegbar" || a.zustand === "fehlgeschlagen" ? a.verfuegbar.version : null;
}

/** Zeilen [Bezeichnung, Wert] fuer die Server-Seite. */

/**
 * `sicherung_geprueft` (Server-Sitzung 44) als Text: Ergebnis, Stand, wann geprueft, Befund. Fehlt das Feld (aeltere
 * Server, noch keine Sicherung), `null`.
 */
export function sicherungGeprueftText(g, { jetzt = new Date() } = {}) {
  if (!g?.ergebnis) return null;
  const was = g.ergebnis === "ok" ? t("vw.wiederherstellbar") : g.ergebnis === "fehler" ? t("vw.nicht_wiederherstellbar") : g.ergebnis;
  const wann = [g.stand ? t("vw.stand_vom", { wann: zeitpunktText(g.stand, jetzt) }) : null, g.am ? t("vw.geprueft", { wann: zeitpunktText(g.am, jetzt) }) : null].filter(Boolean).join(", ");
  return `${was}${wann ? ` (${wann})` : ""}${g.befund ? `: ${g.befund}` : ""}`;
}

export function serverZeilen({ auskunft: a, gesundheit: g } = {}) {
  const z = [];
  if (a) {
    z.push([t("auskunft.name"), a.name]);
    z.push([t("auskunft.software"), [a.software?.name, a.software?.version].filter(Boolean).join(" ")]);
    z.push([t("auskunft.protokoll"), a.protokoll_version + (a.protokoll_versionen?.length > 1 ? ` (${t("vw.auch", { liste: a.protokoll_versionen.filter((x) => x !== a.protokoll_version).join(", ") })})` : "")]);
    if (a.erweiterungen?.length) z.push([t("auskunft.erweiterungen"), a.erweiterungen.join(", ")]);
    if (a.aktualisierung_verfuegbar) z.push([t("server.aktualisierung_kopf"), t("vw.verfuegbar", { version: a.aktualisierung_verfuegbar })]);
  }
  if (g) {
    z.push([t("vw.gesundheit"), `${g.status}, ${t(g.katalog_bereit ? "vw.katalog_bereit" : "vw.katalog_liest")}`]);
    // Selbstschutz (Server-Sitzung 31): warum eingeschraenkt
    if (g.gruende?.length) z.push([t("vw.eingeschraenkt"), g.gruende.map((x) => codeText("vw.gesundheit_", x)).join("; ")]);
    z.push([t("vw.laeuft_seit"), dauerKurz(g.laufzeit_sekunden)]);
  }
  // Trockenlauf der Wiederherstellung (Server-Sitzung 44); /gesundheit und /server nennen dasselbe
  const sg = sicherungGeprueftText(g?.sicherung_geprueft ?? a?.sicherung_geprueft);
  if (sg) z.push([t("vw.sicherung_geprueft"), sg]);
  const l = a?.last;
  if (l) {
    if (l.loadavg) z.push([t("vw.last"), l.loadavg.map((x) => dezimal(x, 2)).join(" / ") + (l.kerne ? ` ${t("vw.bei_kernen", { kerne: l.kerne })}` : "")]);
    if (Number.isFinite(l.iowait_prozent)) z.push([t("vw.iowait"), `${dezimal(l.iowait_prozent)} %`]);
    if (Number.isFinite(l.katalog_ms)) z.push([t("vw.katalogabfrage"), `${l.katalog_ms} ms`]);
    if (l.stream_laeuft != null) z.push([t("vw.stream"), t(l.stream_laeuft ? "vw.stream_laeuft" : "vw.stream_keiner")]);
  }
  return z;
}

/** Ausgelastet, wenn die Last ueber 1 Minute ueber der Zahl der Kerne liegt. */
export function ausgelastet(last) {
  return !!(last?.loadavg && last.kerne && last.loadavg[0] > last.kerne);
}

// MARK: Texte

export function bytesText(b) {
  if (!Number.isFinite(b)) return "–";
  if (b >= 1e12) return `${dezimal(b / 1e12, 2)} TB`;
  if (b >= 1e9) return `${dezimal(b / 1e9)} GB`;
  if (b >= 1e6) return `${dezimal(b / 1e6)} MB`;
  return `${Math.round(b / 1e3)} kB`;
}

/** Dauer in Sekunden kurz: `45 s`, `12 min`, `3 h 05 min`, `2 d 4 h`. */
export function dauerKurz(s) {
  if (!Number.isFinite(s)) return "–";
  const t = Math.max(0, Math.round(s));
  if (t < 60) return `${t} s`;
  if (t < 3600) return `${Math.round(t / 60)} min`;
  if (t < 86400) return `${Math.floor(t / 3600)} h ${String(Math.floor((t % 3600) / 60)).padStart(2, "0")} min`;
  return `${Math.floor(t / 86400)} d ${Math.floor((t % 86400) / 3600)} h`;
}

/**
 * Zeile unter "Sicherung taeglich": letzte und naechste Sicherung, Nachtfenster und, nach einem Neuaufsetzen
 * (`sicherung_wiederhergestellt`, Server-Sitzung 38), aus welchem Stand der Server zurueckgespielt wurde. Aeltere
 * Server kennen das Feld nicht; dann fehlt der Teil.
 */
export function sicherungZeile(e, { jetzt = new Date() } = {}) {
  const w = e?.sicherung_wiederhergestellt;
  const teile = [
    w?.stand ? t("vw.wiederhergestellt", { stand: zeitpunktText(w.stand, jetzt) }) + (w.am ? `, ${t("vw.eingespielt", { wann: zeitpunktText(w.am, jetzt) })}` : "") : null,
    e?.sicherung_geprueft?.ergebnis === "fehler" ? t("vw.neueste_nicht", { befund: e.sicherung_geprueft.befund ?? t("vw.siehe_server") }) : null,
    e?.sicherung_letzte ? t("vw.letzte_sicherung", { wann: e.sicherung_letzte }) : null,
    e?.naechste_sicherung ? t("vw.naechste", { wann: zeitpunktText(e.naechste_sicherung, jetzt) }) : null,
    e?.nachtfenster_offen != null && e?.umwandlung_nachtfenster ? t(e.nachtfenster_offen ? "vw.nachtfenster_offen" : "vw.nachtfenster_zu") : null,
  ];
  return teile.filter(Boolean).join(" · ");
}

// MARK: Fortschritt in einer Zeile (Server-Sitzung 45)


/**
 * Einlesen, Technik, Sicherung und ihre Pruefung in einer Zeile, je mit Stand und naechstem Schritt (Auftrag 39 Punkt 2).
 * Aus `einstellungen` (`GET /einstellungen`, Recht `verwalten`: `einlesen`, `sicherung_*`, `naechste_sicherung`) und
 * `gesundheit` (`katalog_bereit`, `sicherung_geprueft` auch ohne Token). Fehlt etwas (aelterer Server, kein Recht), fehlt
 * nur dieser Teil. Rueckgabe:
 * - `teile`: `[{ art, name, stand, weiter, ziel, warnung }]` mit `ziel` als Seite (`#/quellen`, `#/einstellungen`)
 * - `text`: alles in einer Zeile zum Vorlesen
 * - `zustand`: nur die Wechsel (laeuft/Schritt/Ergebnis der Pruefung/letzte Sicherung), ohne fortlaufende Zahlen, damit
 *   `Ansager.stand` bei Technik 12 von 40 nicht jede Sekunde vorliest
 * - `laeuft`: ein Einlesen laeuft (dann nachsehen, etwa alle 3 s)
 */
export function fortschrittZeile({ einstellungen: e, gesundheit: g } = {}, { jetzt = new Date() } = {}) {
  const teile = [];
  const ein = e?.einlesen;
  const seit = (iso) => dauerKurz((jetzt.getTime() - new Date(iso).getTime()) / 1000);
  if (ein?.laeuft_seit) {
    teile.push({ art: "einlesen", name: t("fz.einlesen"), stand: `${t("fz.laeuft_seit", { dauer: seit(ein.laeuft_seit) })}, ${codeText("fz.schritt_", ein.schritt) || t("fz.liest")}`,
      weiter: codeText("fz.danach_", ein.schritt) || t("fz.danach_fertig"), ziel: "#/quellen" });
    if (ein.schritt === "technik" && Number.isFinite(ein.technik_gesamt)) {
      teile.push({ art: "technik", name: t("fz.technik"), stand: t("fz.von_dateien", { fertig: ein.technik_fertig ?? 0, gesamt: ein.technik_gesamt })
        + (ein.bremse ? ` (${codeText("fz.bremse_", ein.bremse)})` : ""),
        weiter: t("fz.noch_dateien", { anzahl: Math.max(0, ein.technik_gesamt - (ein.technik_fertig ?? 0)) }), ziel: "#/quellen" });
    } else {
      teile.push({ art: "technik", name: t("fz.technik"), stand: t(ein.schritt === "dateien" ? "fz.wartet_liste" : "fz.gelesen"),
        weiter: ein.schritt === "dateien" ? t("fz.liest_gleich") : "–", ziel: "#/quellen" });
    }
  } else if (ein?.zuletzt) {
    teile.push({ art: "einlesen", name: t("fz.einlesen"), stand: t("fz.fertig", { wann: zeitpunktText(ein.zuletzt, jetzt) }), weiter: t("fz.wieder"), ziel: "#/quellen" });
    teile.push({ art: "technik", name: t("fz.technik"), stand: ein.zuletzt_technik ? t("fz.dateien_gelesen", { anzahl: ein.zuletzt_technik }) : t("fz.nichts_neues"),
      weiter: t("fz.bei_neuen"), ziel: "#/quellen" });
  } else if (g && g.katalog_bereit === false) {
    teile.push({ art: "einlesen", name: t("fz.einlesen"), stand: t("fz.liest_katalog"), weiter: t("fz.danach_dateien"), ziel: "#/quellen" });
  } else if (ein) {
    teile.push({ art: "einlesen", name: t("fz.einlesen"), stand: t("fz.noch_keines"), weiter: t("fz.wieder"), ziel: "#/quellen" });
  }
  if (e) {
    const an = !!e.sicherung_taeglich;
    const letzte = e.sicherung_letzte ? String(e.sicherung_letzte).split(" ")[0] : null;
    teile.push({ art: "sicherung", name: t("fz.sicherung"), ziel: "#/einstellungen",
      stand: !an ? t("fz.aus") : letzte ? t("vw.zuletzt", { wann: zeitpunktText(letzte, jetzt) }) : t("fz.noch_keine_seit_start"),
      weiter: !an ? t("fz.einschalten") : e.naechste_sicherung ? t("fz.naechste", { wann: zeitpunktText(e.naechste_sicherung, jetzt) }) : t("fz.taeglich_um", { zeit: e.sicherung_taeglich }) });
  }
  const gp = g?.sicherung_geprueft ?? e?.sicherung_geprueft;
  if (gp?.ergebnis) {
    const ok = gp.ergebnis === "ok";
    teile.push({ art: "pruefung", name: t("fz.pruefung"), ziel: "#/server", warnung: !ok,
      stand: `${t(ok ? "vw.wiederherstellbar" : "vw.nicht_wiederherstellbar")}${gp.am ? `, ${t("vw.geprueft", { wann: zeitpunktText(gp.am, jetzt) })}` : ""}${!ok && gp.befund ? `: ${gp.befund}` : ""}`,
      weiter: t(ok ? "fz.nach_naechster" : "fz.nach_naechster_erneut") });
  } else if (e) {
    teile.push({ art: "pruefung", name: t("fz.pruefung"), ziel: "#/server",
      stand: t("fz.noch_keine"), weiter: t(e.sicherung_taeglich ? "fz.nach_erster" : "fz.erst_mit") });
  }
  const text = teile.map((x) => `${x.name}: ${x.stand}${x.weiter && x.weiter !== "–" ? `; ${x.weiter}` : ""}`).join(" · ");
  const zustand = [ein?.laeuft_seit ? `laeuft/${ein.schritt || ""}/${ein.bremse || ""}` : "ruhe", e?.sicherung_letzte || "", gp?.ergebnis || "", gp?.am || ""].join("|");
  return { teile, text, zustand, laeuft: !!ein?.laeuft_seit };
}

/** Zeitpunkt in Ortszeit mit Abstand zu `jetzt`: `10.11. 22:00 (in 3 h 05 min)` oder `(vor 12 min)`. */
export function zeitpunktText(iso, jetzt = new Date()) {
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return String(iso ?? "");
  const zwei = (n) => String(n).padStart(2, "0");
  const wann = `${zwei(d.getDate())}.${zwei(d.getMonth() + 1)}. ${zwei(d.getHours())}:${zwei(d.getMinutes())}`;
  const ds = (d.getTime() - jetzt.getTime()) / 1000;
  if (Math.abs(ds) < 30) return `${wann} (${t("zeit.jetzt")})`;
  return `${wann} (${t(ds > 0 ? "zeit.in" : "zeit.vor", { dauer: dauerKurz(Math.abs(ds)) })})`;
}
