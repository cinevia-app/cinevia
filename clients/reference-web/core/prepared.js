// Changes an assistant has prepared (MCP tool prepare_action): the link opens this page, the person reads what would happen and
// confirms with their own access. Nothing happens by opening the link. No DOM.
//
//   #/confirm?action=add_source&path=/srv/films

import { changeAway } from "./away.js";
import { invite } from "./invitations.js";
import { t as tx } from "./language.js";

const FIELDS = {
  add_source: ["path"],
  create_profile: ["name", "fsk"],
  rename_device: ["device_id", "name"],
  remove_device: ["device_id"],
  invite: ["name", "days"],
  remote_access: ["enabled"],
};

export function isPreparedAddress(hash) {
  return /^#\/confirm(\?|$)/.test(hash || "");
}

/** The change from the address, or null if it is unknown or incomplete. Unknown fields are dropped, so nothing hidden is carried out. */
export function preparedAction(hash) {
  const q = new URLSearchParams((hash || "").split("?").slice(1).join("?"));
  const action = q.get("action");
  if (!Object.hasOwn(FIELDS, action ?? "")) return null;
  const a = { action };
  for (const f of FIELDS[action]) if (q.has(f)) a[f] = q.get(f).trim();
  const text = (s, most) => typeof s === "string" && s.length > 0 && s.length <= most && !/[\u0000-\u001f\u007f\u200b-\u200f\u202a-\u202e\u2066-\u2069]/.test(s);
  const number = (s, allowed) => (allowed.includes(Number(s)) && /^\d+$/.test(s) ? Number(s) : null);
  switch (action) {
    case "add_source": return text(a.path, 1024) && a.path.startsWith("/") ? a : null;
    case "create_profile":
      if (!text(a.name, 64)) return null;
      if (a.fsk === undefined) return a;
      a.fsk = number(a.fsk, [0, 6, 12, 16, 18]);
      return a.fsk === null ? null : a;
    case "rename_device": return text(a.name, 64) && /^ger-\d+$/.test(a.device_id ?? "") ? a : null;
    case "remove_device": return /^ger-\d+$/.test(a.device_id ?? "") ? a : null;
    case "invite":
      a.days = number(a.days ?? "7", [1, 7, 30]);
      return text(a.name, 64) && a.days !== null ? a : null;
    default: return ["true", "false"].includes(a.enabled) ? { action, enabled: a.enabled === "true" } : null;
  }
}

/** Name of the device as the server knows it, not as the link claims; null: there is no such device. */
export async function preparedDevice(v, a) {
  if (!a?.device_id) return undefined;
  const d = ((await v.get("/devices"))?.items || []).find((x) => x.id === a.device_id);
  return d ? d.name || d.id : null;
}

/** Sentence with everything that would happen. */
export function preparedText(a, device) {
  switch (a.action) {
    case "add_source": return tx("confirm.add_source", { path: a.path });
    case "create_profile": return a.fsk === undefined ? tx("confirm.create_profile", { name: a.name }) : tx("confirm.create_profile_fsk", { name: a.name, fsk: a.fsk });
    case "rename_device": return tx("confirm.rename_device", { device, name: a.name });
    case "remove_device": return tx("confirm.remove_device", { device });
    case "invite": return tx("confirm.invite", { name: a.name, days: a.days });
    default: return tx(a.enabled ? "confirm.remote_on" : "confirm.remote_off");
  }
}

/** Carries the change out; returns link and code of an invitation, otherwise null. */
export async function runPrepared(v, a) {
  switch (a.action) {
    case "add_source": await v.request("POST", "/sources", { json: { path: a.path } }); return null;
    case "create_profile": await v.request("POST", "/profiles", { json: a.fsk === undefined ? { name: a.name } : { name: a.name, fsk: a.fsk } }); return null;
    case "rename_device": await v.request("PATCH", `/devices/${encodeURIComponent(a.device_id)}`, { json: { name: a.name } }); return null;
    case "remove_device": await v.request("DELETE", `/devices/${encodeURIComponent(a.device_id)}`); return null;
    case "invite": { const r = await invite(v, { name: a.name, validDays: a.days }); return { link: r.link, code: r.code || null }; }
    default: await changeAway(v, { enabled: a.enabled }); return null;
  }
}
