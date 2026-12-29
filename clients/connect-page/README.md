# Web page behind an invitation link

Static page for `awayPage`: many messengers do not make `cinevia://` links tappable, an `https://` link always works. With the app
installed, iPhone and iPad open the app directly (`.well-known/apple-app-site-association`); otherwise, and on the Mac, the page offers
"Open in Cinevia" and the App Store.

Addresses, server key and secret are behind `#`. Browsers do not send that part, and the page has no way to pass it on. Rules
for hosting it:

- **Its own host name, nothing else on it.** Any other script on the same origin could read the secret.
- No analytics, no third-party scripts, no access log beyond what is needed.
- Headers on every response:
  - `Content-Security-Policy: default-src 'none'; script-src 'self'; style-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'`
  - `Referrer-Policy: no-referrer`, `X-Content-Type-Options: nosniff`, `Strict-Transport-Security: max-age=31536000`
- `/connect/` returns `index.html`; that is the address for `awayPage`. `/connect` redirects there (browsers keep the part behind `#`).
- `/.well-known/apple-app-site-association` returns `Content-Type: application/json` (no redirect).

Test: `node --test clients/connect-page/test/*.test.mjs`
