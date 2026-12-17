// Pairing, Katalog, Kapitel, Fortschritt. Ohne DOM.

import { CLIENT, ProtokollFehler, jetztRFC3339 } from "./verbindung.js";
import { feldtext, dezimal } from "./meldungen.js";
import { t as tx, sprache, locale } from "./sprache.js";

// MARK: Kopplung (K2, K5)

/** `POST /pairing`. Der Code erscheint am Server (Web-Oberflaeche, Startausgabe, Log). */
export async function kopplungAnfragen(v, { geraetName, faehigkeiten } = {}) {
  const anfrage = {
    geraet_name: (geraetName || "Browser").slice(0, 64),
    geraet_art: "web",
    plattform: "web",
    client: CLIENT,
  };
  if (faehigkeiten) anfrage.faehigkeiten = faehigkeiten;
  return (await v.anfrage("POST", "/pairing", { json: anfrage, ohneToken: true })).daten;
}

/** `POST /pairing/{id}/bestaetigen`. Liefert PairingErgebnis mit Token (nur dieses eine Mal). */
export async function kopplungBestaetigen(v, pairingId, code) {
  const c = String(code || "").replace(/\D/g, "");
  return (await v.anfrage("POST", `/pairing/${encodeURIComponent(pairingId)}/bestaetigen`,
    { json: { code: c }, ohneToken: true })).daten;
}

/** K5: eigenes Token widerrufen. Ein schon ungueltiges Token zaehlt als erledigt. */
export async function entkoppeln(v, tokenId) {
  if (!tokenId) return false;
  try {
    await v.anfrage("DELETE", `/tokens/${encodeURIComponent(tokenId)}`);
    return true;
  } catch (e) {
    if (e instanceof ProtokollFehler && (e.status === 401 || e.status === 404)) return true;
    throw e;
  }
}

// MARK: Katalog (S1, G5)

/** Eine Seite `GET /titel`. `weiter` ist der Cursor fuer die naechste (G5: nie annehmen, es sei alles). */
export async function titelSeite(v, { suche, nach, limit = 50, status, art, genre, sortierung, fsk, jahr_von, jahr_bis } = {}) {
  const d = await v.lies("/titel", { suche, nach, limit, status, art, genre, sortierung, fsk, jahr_von, jahr_bis });
  return { eintraege: d?.eintraege || [], weiter: d?.weiter || null, gesamt: d?.gesamt ?? null };
}

export async function titel(v, id, { sprache } = {}) {
  return v.lies(`/titel/${encodeURIComponent(id)}`, { sprache });
}

/**
 * Auswahl fuer den Filter aus `GET /genres`: je Genre-Familie eine Option (Wert ist die `id` der
 * Familie), unter "Sonstiges" zusaetzlich die Genres ohne Familie einzeln (Wert ist die Q-ID).
 * Aeltere Server liefern Genres ohne `genres` darin; dann eine Option je Genre.
 */
export function genreAuswahl(eintraege) {
  const r = [];
  for (const g of eintraege || []) {
    r.push({ wert: g.id, text: `${g.name} (${g.anzahl})` });
    if (g.id === "sonstiges") for (const x of g.genres || []) r.push({ wert: x.id, text: `\u00a0\u00a0${x.name} (${x.anzahl})` });
  }
  return r;
}

/** `GET /genres`: Familien `[{id, name, anzahl, genres}]`; `[]`, wenn der Server den Pfad nicht kennt (aelterer Server). */
export async function genres(v, { sprache } = {}) {
  try {
    return (await v.lies("/genres", { sprache }))?.eintraege || [];
  } catch (e) {
    if (e instanceof ProtokollFehler && e.status === 404 && e.pfadFehlt) return [];
    throw e;
  }
}

/**
 * Kurzer Hinweis, warum ein Titel in der Suche steht (`treffer_grund`, Server-Sitzung 30). Treffer im
 * Titel brauchen keinen; die anderen nennen den Ort, unbekannte Werte (neuere Server) bleiben still.
 */
export function trefferHinweis(grund) {
  return ["originaltitel", "serie", "besetzung", "regie", "tippfehler", "inhalt"].includes(grund) ? tx(`kat.treffer_${grund}`) : null;
}

/** Sekunden als "1 h 52 min" bzw. "48 min". */
export function dauerText(s) {
  if (!(s > 0)) return null;
  const m = Math.round(s / 60);
  return m >= 60 ? `${Math.floor(m / 60)} h ${m % 60} min` : `${m} min`;
}

/** "1997-09-07" -> "7.9.1997" (Englisch "7 September 1997"), "1997" bleibt. */
export function datumText(d) {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(d || "");
  if (!m) return d || null;
  if (sprache() === "de") return `${Number(m[3])}.${Number(m[2])}.${m[1]}`;
  return new Date(Date.UTC(Number(m[1]), Number(m[2]) - 1, Number(m[3]))).toLocaleDateString(locale(), { day: "numeric", month: "long", year: "numeric", timeZone: "UTC" });
}

/** Metadaten eines Titels als Zeilen [Bezeichnung, Text] fuer die Detailseite; leere Felder fehlen. */
export function metadatenZeilen(m) {
  if (!m) return [];
  const liste = (a) => (Array.isArray(a) && a.length ? a.join(", ") : null);
  return [
    [tx("kat.folge"), m.folgentitel],
    [tx("kat.inhalt"), m.folgenbeschreibung],
    [tx("kat.handlung"), m.inhalt],
    [tx("kat.beschreibung"), m.beschreibung],
    [tx("kat.genres"), m.familien?.length ? liste(m.familien.filter((f) => f.id !== "sonstiges").map((f) => f.name)) ?? liste(m.genres) : liste(m.genres)],
    [tx("kat.genres_wikidata"), m.familien?.length ? liste(m.genres) : null],
    [tx("kat.regie"), liste(m.regie)],
    [tx("kat.besetzung"), liste(m.besetzung)],
    [tx("kat.laufzeit"), dauerText(m.laufzeit)],
    [tx("kat.erschienen"), datumText(m.erscheinungsdatum)],
    [tx("kat.originaltitel"), m.originaltitel],
    [tx("kat.fsk"), m.fsk != null ? (m.fsk === 0 ? tx("kat.fsk_0") : tx("kat.fsk_ab", { fsk: m.fsk })) : null],
    [tx("kat.bewertung"), m.bewertung != null ? `${dezimal(m.bewertung)} / 10 (TMDB)` : null],
    ["IMDb", m.imdb_id],
    [tx("kat.quellen"), liste(m.quellen)],
  ].filter(([, w]) => w != null && w !== "");
}

/** W7: Kapitel; `null`, wenn der Server den Pfad nicht kennt, `[]` ohne Kapitel. */
export async function kapitel(v, dateiId, playlist) {
  try {
    const d = await v.lies(`/dateien/${encodeURIComponent(dateiId)}/kapitel`, { playlist });
    return d?.eintraege || [];
  } catch (e) {
    if (e instanceof ProtokollFehler && e.status === 404) return e.pfadFehlt ? null : [];
    throw e;
  }
}

// MARK: Fortschritt

/** `GET /fortschritt/{titel_id}`; `null`, wenn noch nie abgespielt. */
export async function fortschrittLesen(v, titelId) {
  try {
    return await v.lies(`/fortschritt/${encodeURIComponent(titelId)}`);
  } catch (e) {
    if (e instanceof ProtokollFehler && e.status === 404) return null;
    throw e;
  }
}

/**
 * `PUT /fortschritt/{titel_id}`. Ist der Stand am Server juenger, antwortet er `409` mit `aktuell`;
 * dann gilt dieser (Rueckgabe `{ veraltet: true, stand }`).
 */
export async function fortschrittSetzen(v, titelId, { position, dauer, dateiId, gesehen, zeit = new Date() }) {
  const meldung = { position: Math.max(0, Math.round(position * 10) / 10), geaendert_am: jetztRFC3339(zeit) };
  if (Number.isFinite(dauer) && dauer > 0) meldung.dauer = Math.round(dauer * 10) / 10;
  if (dateiId) meldung.datei_id = dateiId;
  if (gesehen !== undefined) meldung.gesehen = gesehen;
  try {
    const d = (await v.anfrage("PUT", `/fortschritt/${encodeURIComponent(titelId)}`, { json: meldung })).daten;
    return { veraltet: false, stand: d };
  } catch (e) {
    if (e instanceof ProtokollFehler && e.status === 409) return { veraltet: true, stand: e.aktuell };
    throw e;
  }
}

// MARK: Merkliste

/**
 * `GET /listen/merkliste`: Seite der Merkliste des Kontos (neueste zuerst, mit `titel` als Kurzform).
 * `null`, wenn der Server keine Listen kennt (aelterer Server, `404`).
 */
export async function merklisteLesen(v, { nach, limit = 50 } = {}) {
  try {
    return await v.lies("/listen/merkliste", { nach, limit });
  } catch (e) {
    if (e instanceof ProtokollFehler && e.status === 404) return null;
    throw e;
  }
}

/** `GET /listen/merkliste/{titel_id}`: steht der Titel auf der Merkliste? (`404 nicht_auf_liste` heisst nein.) */
export async function istGemerkt(v, titelId) {
  try {
    await v.lies(`/listen/merkliste/${encodeURIComponent(titelId)}`);
    return true;
  } catch (e) {
    if (e instanceof ProtokollFehler && e.status === 404) return false;
    throw e;
  }
}

/** `PUT /listen/merkliste/{titel_id}` (Recht `abspielen`); doppelt merken aendert nichts. */
export async function merken(v, titelId) {
  return (await v.anfrage("PUT", `/listen/merkliste/${encodeURIComponent(titelId)}`)).daten;
}

/** `DELETE /listen/merkliste/{titel_id}`; stand der Titel nicht auf der Liste, ist das auch recht. */
export async function vergessen(v, titelId) {
  await v.anfrage("DELETE", `/listen/merkliste/${encodeURIComponent(titelId)}`);
}

// MARK: Versatz

/**
 * `GET /dateien/{datei_id}/versatz`: Ton- und Untertitel-Versatz der Fassung (fuer alle Geraete
 * gemeinsam). `null`, wenn der Server den Pfad nicht kennt oder die Datei fehlt.
 */
export async function versatzLesen(v, dateiId) {
  try {
    return await v.lies(`/dateien/${encodeURIComponent(dateiId)}/versatz`);
  } catch (e) {
    if (e instanceof ProtokollFehler && e.status === 404) return null;
    throw e;
  }
}

/** Anzeige des Versatzes, nur die Werte ungleich 0 ("Ton −120 ms · Untertitel +500 ms"); sonst "". */
export function versatzText(x) {
  if (!x) return "";
  const ms = (n) => `${n > 0 ? "+" : "−"}${Math.abs(n)} ms`;
  return [x.ton_ms ? tx("kat.versatz_ton", { ms: ms(x.ton_ms) }) : null, x.untertitel_ms ? tx("kat.versatz_untertitel", { ms: ms(x.untertitel_ms) }) : null]
    .filter(Boolean).join(" · ");
}

// MARK: Pruefen (Pflege)

/** `GET /pruefen`: Pruefliste; `gleiche_filme` sind Gruppen, die moeglicherweise ein Film sind. */
export async function pruefliste(v, { titel, nach, limit = 50 } = {}) {
  const d = await v.lies("/pruefen", { titel, nach, limit });
  return { eintraege: d?.eintraege || [], weiter: d?.weiter || null, gesamt: d?.gesamt ?? null,
    gleicheFilme: d?.gleiche_filme ?? null };
}

/**
 * Kandidaten eines Eintrags der Pruefliste fuer die Anzeige: Titel, Jahr, Punkte in Prozent, Quelle, Bild
 * (Adresse beim Server, `kandidaten[].bild`, nie TMDB oder Wikidata direkt) und Gruende als Texte. Am Fernseher
 * sind Kandidaten nur mit Bild und Jahr zu unterscheiden; aeltere Server ohne `bild`/`gruende` geben `null` bzw. [].
 */
export function kandidatZeilen(eintrag, sprache) {
  return (eintrag?.kandidaten || []).map((k) => ({
    titel: k.titel,
    jahr: k.jahr ?? null,
    originaltitel: k.originaltitel && k.originaltitel !== k.titel ? k.originaltitel : null,
    prozent: typeof k.punkte === "number" ? Math.round(k.punkte * 100) : null,
    quelle: k.quelle || (k.wikidata_id ? "wikidata" : k.tmdb_id ? "tmdb" : null),
    kennung: k.wikidata_id || (k.tmdb_id ? `tmdb ${k.tmdb_id}` : null),
    bild: k.bild || null,
    gruende: (k.gruende || []).map((g) => feldtext(g, "text", sprache)),
  }));
}

/** Nur `https:`-Adressen werden zu Links; alles andere (auch `javascript:`) bleibt Text. */
function sichereAdresse(u) {
  return typeof u === "string" && /^https:\/\/[^\s"'<>]+$/.test(u) ? u : null;
}

/**
 * Bildnachweis (`BildNachweis`, seit Server-Sitzung 60) als Teile fuer eine Zeile: Urheber, Lizenz (mit Link auf
 * den Lizenztext), Quelle (mit Link auf die Seite des Bildes). Freie Lizenzen verlangen diesen Hinweis beim Zeigen.
 * Fehlen Urheber und Lizenz, bleibt die Quelle mit der Seite, auf der alles steht. `null` ohne Nachweis.
 */
export function bildNachweis(n) {
  if (!n || typeof n !== "object") return null;
  const teile = [];
  if (typeof n.urheber === "string" && n.urheber.trim()) teile.push({ art: "urheber", text: n.urheber.trim(), adresse: null });
  if (typeof n.lizenz === "string" && n.lizenz.trim()) teile.push({ art: "lizenz", text: n.lizenz.trim(), adresse: sichereAdresse(n.lizenz_url) });
  const namen = { commons: "Wikimedia Commons", tmdb: "TMDB", umwandler: tx("bild.quelle_umwandler") };
  const quelle = typeof n.quelle === "string" && n.quelle ? (namen[n.quelle] || n.quelle) : null;
  const seite = sichereAdresse(n.seite);
  if (quelle || seite) teile.push({ art: "quelle", text: quelle || tx("bild.quelle_seite"), adresse: seite });
  // Satz, den die Quelle verlangt (TMDB, seit Server-Sitzung 65): wie er ist, nie als Link
  if (typeof n.nennung === "string" && n.nennung.trim()) teile.push({ art: "nennung", text: n.nennung.trim(), adresse: null });
  return teile.length ? teile : null;
}

/**
 * Poster der Detailseite aus `Titel.bilder`: Pfad, Herkunft und ob das Bild ganz gezeigt wird. `vorschaubild` (Bild
 * aus dem Film) und `kandidat` (meist Logo oder Standbild) sind quer oder freigestellt: eingepasst statt hochkant
 * beschnitten. Unbekannte Herkunft (offene Werteliste) und aeltere Server ohne das Feld: wie ein Plakat. `null` ohne Poster.
 */
export function posterAnzeige(bilder) {
  if (!bilder || typeof bilder.poster !== "string" || !bilder.poster) return null;
  const herkunft = typeof bilder.poster_herkunft === "string" ? bilder.poster_herkunft : null;
  return { pfad: bilder.poster, herkunft, eingepasst: herkunft === "kandidat" || herkunft === "vorschaubild",
    nachweis: bildNachweis(bilder.poster_nachweis) };
}

/**
 * `POST /pruefen/gleiche-filme` (Recht `pflegen`). `entscheidung`: `zusammenlegen` (ein Titel mit
 * allen Fassungen, der erste bleibt) oder `getrennt` (verschiedene Filme, nicht mehr vorschlagen).
 */
export async function gleicheFilmeEntscheiden(v, titelIds, entscheidung) {
  return (await v.anfrage("POST", "/pruefen/gleiche-filme", { json: { titel: titelIds, entscheidung } })).daten;
}
