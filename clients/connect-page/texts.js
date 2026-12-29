import { DE } from "./locale-de.js";

export const TEXTS = {
  en: {
    header: (n) => (n ? `Invitation to \u201c${n}\u201d` : "Invitation to a Cinevia server"),
    text: "With Cinevia you can watch the movies of this media library.",
    open: "Open in Cinevia",
    store: "Get Cinevia in the App Store",
    after: "App installed? Then come back to this page and tap \u201cOpen in Cinevia\u201d.",
    tv_header: "On the Apple TV",
    tv_help: "Open Cinevia there, choose \u201cInvitation\u201d and enter this code:",
    tv_none: "On the Apple TV you need a code. Ask the person who invited you for it, or open this invitation in Cinevia on your iPhone and scan the code the Apple TV shows.",
    share_header: "For somebody else?",
    share_help: "Then do not open it here, but pass it on. The link contains the internet address of the server and the key to this invitation; the service you send it with can read it unless it is encrypted from end to end.",
    share: "Share \u2026",
    copied: "Link copied.",
    copy_by_hand: "Copy the address from the address bar.",
    trust: "Only open invitations from people you know. The link connects one device and then expires.",
    private: "The invitation stays on your device; this page neither receives nor stores it.",
    bad_header: "This invitation is incomplete",
    bad: "Open the link exactly as you received it, or ask for a new one.",
    imprint: "Imprint", privacy: "Privacy",
    imprint_page: "https://juergenkoller.software/en/imprint.html", privacy_page: "https://juergenkoller.software/en/privacy.html",
  },
  de: DE,
};
