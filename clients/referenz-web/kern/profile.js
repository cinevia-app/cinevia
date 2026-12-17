// Profile je Server (openapi.yaml /profile, PATCH /ich). Merkliste, Fortschritt und Altersfreigabe
// haengen am aktiven Profil; die Wahl gilt fuer dieses Token (oder sein Geraet).
import { ProtokollFehler } from "./verbindung.js";

/** Profile und aktives Profil; null, wenn der Server keine Profile kennt (alter Server). */
export async function profileLaden(v) {
  let liste;
  try {
    liste = (await v.anfrage("GET", "/profile")).daten;
  } catch (e) {
    if (e instanceof ProtokollFehler && e.status === 404) return null;
    throw e;
  }
  const ich = (await v.anfrage("GET", "/ich")).daten;
  const profile = liste?.eintraege || [];
  const aktiv = ich?.profil_id ?? profile.find((p) => p.standard)?.id ?? null;
  return { profile, aktiv };
}

/** Anzeige im Auswahlfeld: Name, Freigabe, ob eine PIN noetig ist. */
export function profilText(p) {
  const teile = [];
  if (p.fsk !== undefined && p.fsk !== null) teile.push(`ab ${p.fsk}`);
  if (p.pin_gesetzt) teile.push("PIN");
  return teile.length ? `${p.name} (${teile.join(", ")})` : p.name;
}

/** `PATCH /ich`; gibt das neue `Ich` zurueck. Falsche PIN: ProtokollFehler mit code pin_falsch. */
export async function profilWechseln(v, profilId, pin) {
  const json = pin ? { profil_id: profilId, pin } : { profil_id: profilId };
  return (await v.anfrage("PATCH", "/ich", { json })).daten;
}
