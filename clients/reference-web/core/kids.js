// Kids area from the browser (openapi.yaml /kids): a forgotten parent PIN and switching off, with permission manage.
// Children and releases are managed in the app. No DOM.

import { t as tx } from "./language.js";

/** `{ enabled }`, or null if the server knows no kids area. */
export async function kidsArea(v) {
  return v.get("/kids");
}

/** `PATCH /kids`; the manager of the server needs no old PIN. */
export async function setParentPin(v, pin) {
  const p = String(pin ?? "").trim();
  if (!/^[0-9]{4,8}$/.test(p)) throw new Error(tx("kids.pin_digits"));
  return (await v.request("PATCH", "/kids", { json: { pin: p } })).data;
}

export async function switchKidsOff(v) {
  return (await v.request("PATCH", "/kids", { json: { enabled: false } })).data;
}

/** Whether switching from the active profile to `target` takes the parent PIN: out of a child profile, unless the target has its own PIN. */
export function needsParentPin(profiles, active, target) {
  return !!profiles.find((p) => p.id === active)?.child && target.id !== active && (!!target.child || !target.pin_set);
}
