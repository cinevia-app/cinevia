// Inviting devices away from home (openapi.yaml /invitations, permission manage). No DOM.
//
// Link and code appear only in the response to `POST /invitations`; this client does not store them.

import { timestampText } from "./admin.js";
import { t as tx } from "./language.js";

/** The server has a port and an address for access from the internet. */
export function canInvite(info) {
  return (info?.extensions || []).includes("invitations");
}

export async function getInvitations(v) {
  return (await v.get("/invitations"))?.items || [];
}

/** `POST /invitations`; without `profileId` the server creates a new profile for the device. */
export async function invite(v, { name, profileId, validDays } = {}) {
  const n = String(name ?? "").trim();
  if (!n) throw new Error(tx("invite.name_missing"));
  const json = { name: n.slice(0, 64) };
  if (profileId) json.profile_id = profileId;
  if (validDays) json.valid_days = validDays;
  return (await v.request("POST", "/invitations", { json })).data;
}

/** An open invitation is withdrawn, a redeemed one loses its access (the device is removed, a running movie stops). */
export async function endInvitation(v, invitation) {
  const path = invitation.status === "redeemed" && invitation.device_id
    ? `/devices/${encodeURIComponent(invitation.device_id)}` : `/invitations/${encodeURIComponent(invitation.id)}`;
  await v.request("DELETE", path);
}

/** Lets in a device that waits (`approval` in `/away`). */
export async function approveInvitation(v, invitation) {
  await v.request("POST", `/invitations/${encodeURIComponent(invitation.id)}/approve`);
}

/** Devices paired at home; guests are in the list of invitations. */
export async function ownDevices(v) {
  return ((await v.get("/devices"))?.items || []).filter((g) => g.status === "paired" && !g.guest);
}

/** `change`: `{ may_invite }` or `{ away_allowed }` (permission manage). @returns the device as it is now */
export async function releaseDevice(v, device, change) {
  return (await v.request("PATCH", `/devices/${encodeURIComponent(device.id)}`, { json: change })).data;
}

/** Texts of one line; `action` is null if there is nothing left to end. */
export function invitationLine(i, profiles = [], devices = []) {
  const profile = profiles.find((p) => p.id === i.profile_id)?.name;
  const state = i.status === "open" ? tx("invite.open", { to: timestampText(i.valid_until) })
    : i.waiting ? tx("invite.waiting") : i.status === "redeemed" ? tx("invite.redeemed") : tx("invite.expired");
  return {
    name: i.name,
    waiting: !!i.waiting,
    state: [state, profile && tx("invite.profile_is", { profile }), i.invited_by && tx("invite.by", { device: devices.find((g) => g.id === i.invited_by)?.name ?? i.invited_by })].filter(Boolean).join(" · "),
    action: i.status === "redeemed" ? tx("invite.end_access") : i.status === "open" ? tx("invite.withdraw") : tx("invite.remove"),
    question: i.status === "redeemed" ? tx("invite.end_question", { name: i.name }) : null,
  };
}
