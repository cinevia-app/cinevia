// Profiles per server (openapi.yaml /profiles, PATCH /me). Watchlist, progress and age rating depend on
// the active profile; the choice applies to this token (or its device).
import { ProtocolError } from "./connection.js";
import { t as tx } from "./language.js";

/** Profiles and the active profile; null if the server knows no profiles (old server). */
export async function loadProfiles(v) {
  let list;
  try {
    list = (await v.request("GET", "/profiles")).data;
  } catch (e) {
    if (e instanceof ProtocolError && e.status === 404) return null;
    throw e;
  }
  const me = (await v.request("GET", "/me")).data;
  const profiles = list?.items || [];
  const active = me?.profile_id ?? profiles.find((p) => p.standard)?.id ?? null;
  return { profiles, active };
}

/** Display in the selection field: name, age rating, whether a PIN is needed. */
export function profileText(p) {
  const parts = [];
  if (p.fsk !== undefined && p.fsk !== null) parts.push(tx("catalog.fsk_from", { fsk: p.fsk }));
  if (p.pin_set) parts.push("PIN");
  return parts.length ? `${p.name} (${parts.join(", ")})` : p.name;
}

/** `PATCH /me`; returns the new `Me`. Wrong PIN: ProtocolError with code pin_wrong. */
export async function switchProfile(v, profileId, pin) {
  const json = pin ? { profile_id: profileId, pin } : { profile_id: profileId };
  return (await v.request("PATCH", "/me", { json })).data;
}
