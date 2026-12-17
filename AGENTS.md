# AGENTS.md

Guide for AI assistants and coding agents (Claude Code, Codex, Copilot, Cursor, Gemini CLI and others)
working with the Cinevia server. Humans are welcome to read it too.

There are two kinds of work. Pick the section that fits what your user asked for:

- **A. Helping a user** install, connect, run or troubleshoot Cinevia → sections 1–4.
- **B. Changing the code** of this repository → sections 5–8.

---

## 1. What Cinevia is

A media server for the Raspberry Pi and Linux (arm64, amd64). It catalogues films, Blu-ray and DVD backups
(files, folders and `.iso`/`.img` disc images) and delivers them byte for byte to clients such as the
Cinevia apps for Apple TV, iPhone, iPad and Mac. It never transcodes and never decrypts.

- Services (systemd): `cinevia-server`, optional converter `cinevia-umwandler`; system user `cinevia`.
- Data: `/var/lib/cinevia` (catalogue, TLS key, tokens, backups), configuration: `/etc/cinevia`.
- Port 8443 (HTTPS with a self-signed certificate, key pinned by clients), web interface at `/web/`.
- REST at `/api/v1`, events at `/ereignisse`, **MCP at `/mcp`** (Streamable HTTP, JSON-RPC 2.0).
- Discovery: Bonjour `_cinevia._tcp` (and `_filmhort._tcp` for older apps).

## 2. Installing for a user

**If you can start local MCP servers** (Claude Code, Claude Desktop, Codex …), use
[cinevia-setup](https://github.com/cinevia-app/cinevia-setup): it exists before the server does and offers the tools `erklaeren`,
`rechner_pruefen`, `installieren` (with a dry run), `server_finden`, `koppeln_helfen`, `status` and
`naechste_schritte`. Each result says what to confirm with the user next.

```bash
claude mcp add cinevia-setup -- npx -y github:cinevia-app/cinevia-setup
```

Otherwise follow the install skill step by step:
[`.claude/skills/cinevia-installieren/SKILL.md`](.claude/skills/cinevia-installieren/SKILL.md)
(it is plain Markdown; agents other than Claude Code can read it as instructions).
Reference for humans: [docs/installation.md](docs/installation.md).

Ground rules while installing:

- **Show each command before you run it** and explain in one line what it does.
- **Ask before** anything that changes disks or mounts (`/etc/fstab`, `mkfs`, `mount`), firewall rules,
  users or existing services. **Never** format, repartition or delete anything on a disk with films.
- **Never expose the server to the internet**: no port forwarding, no tunnels, no `0.0.0.0` exposure on a
  router. Cinevia is made for the home network.
- Verify downloads with `SHA256SUMS` before running them.

## 3. Connecting an assistant (MCP)

Step by step for Claude Code, Claude Desktop and other clients: [docs/mcp-einstieg.en.md](docs/mcp-einstieg.en.md) (German: [docs/mcp-einstieg.md](docs/mcp-einstieg.md)).
Short version for Claude Code:

```bash
# on the server: a token with only the rights you need (shown once)
sudo -u cinevia cinevia-server token anlegen --daten /var/lib/cinevia --name claude --rechte lesen,pflegen,verwalten
# on your computer: trust the server's certificate, then add the server
export NODE_EXTRA_CA_CERTS=~/.cinevia/zertifikat.pem
claude mcp add --transport http cinevia https://<server>:8443/mcp --header "Authorization: Bearer mh1_..."
```

**First call after connecting:** the prompt `cinevia_einfuehrung` (what Cinevia is, the next steps for this
server: setup pending, no source, devices to pair, audio) or the tool `zustand` (version, setup, sources,
number of titles, waiting pairings, open notices). Both need only `lesen`. Help texts for the user are
resources `cinevia://hilfe/{thema}` (`koppeln`, `quellen`, `begleitton`, `sicherung`, `aktualisierung`,
`datenschutz`), German or English.

Rights: `lesen` (read), `abspielen` (play), `steuern` (remote control), `pflegen` (edit catalogue, jobs),
`umwandeln` (converter), `verwalten` (tokens, devices, updates). Give an assistant the least it needs.
`diagnose` and `bericht_erstellen` need `verwalten`; without it, use `sudo cinevia-server diagnose [--bericht]`
on the server.

## 4. Running and troubleshooting

Start with the prompt **`cinevia_fehlersuche`** or directly the MCP tool **`diagnose`**: system, service, folders and permissions, network, Bonjour, disk
space and recent errors in one answer, without secrets. Then, as needed:

| Question | Tool or command |
|---|---|
| Where do I start? | prompt `cinevia_einfuehrung`, tool `zustand` |
| Is it running? | `diagnose`; `systemctl status cinevia-server`; `journalctl -u cinevia-server -n 100` |
| Which titles need checking? | `offene_zuordnungen`, then `zuordnung_setzen` / `zuordnung_bestaetigen` with the user |
| A source shows nothing | `quelle_befunde`, `quelle_inhalt`, `quelle_scannen` |
| A disc is read wrongly | `titel_pruefen`; on the server `cinevia-server abbild <image> --strikt` |
| Converter queue | `auftraege_uebersicht`, `auftrag_wiederholen`, `auftrag_abbrechen` |
| Pairing a device: where is the code? | web `https://<server>:8443/web/#/kopplung`, `sudo cinevia-server kopplung` (`bestaetigen <code>` to approve); MCP `kopplungen_wartend` only if the user enabled it (`"mcpKopplung": true`) |
| Update available? | `aktualisierung_pruefen` (installing it: `aktualisierung_einspielen`, **only after the user agrees**) |

The full list with parameters: [protokoll/mcp.md](protokoll/mcp.md). For people, point to the support page:
[setting up the server](https://juergenkoller.software/en/cinevia/support/#server), [pairing a device](https://juergenkoller.software/en/cinevia/support/#koppeln). The server's `instructions` (sent on
`initialize`) describe the recommended order of calls.

**Bug reports:** call **`bericht_erstellen`**. It returns a ready report (version, platform, anonymised logs,
no tokens, no paths with names, no film titles). **Show the full text to the user and ask for consent
before** you file it, e.g. with `gh issue create --repo cinevia-app/cinevia --title "…" --body-file report.md`,
or let the user paste it into the bug report form. Never file issues on your own initiative.

**Do not, without explicit consent:** confirm or lock matchings in bulk, delete sources or sidecars
(`quelle_aufraeumen`), revoke tokens, install updates, change settings of the converter.

---

## 5. Building and testing

Swift 6 on macOS or Linux (Linux needs `libsqlite3-dev`). No other system dependencies for the server.

```bash
swift build                                      # server and converter
swift test                                       # server tests
for p in */Package.swift; do (cd "$(dirname "$p")" && swift test); done   # core, protocol, MCP, conformance
python3 -I scripts/doku-abgleich.py              # endpoints in openapi.yaml vs. docs/server.md
ruby scripts/protokoll-abgleich.rb               # protocol consistency and MCP parity
(cd clients/referenz-web && node --test test/*.test.mjs)   # reference web client
```

Run the tests that cover your change **before** you propose it, and paste the result into the pull
request. Tests needing real disc images look in `~/Testdaten` and are skipped without them; never add
real film material. Synthetic media: `pruefen/testmedien.sh` (ffmpeg).

Conformance test against a running server:
`swift run --package-path pruefen protokoll-pruefen --url https://127.0.0.1:8443 --unsicher --token mh1_... --stufe B`.

## 6. Conventions

- **German domain language** in identifiers, docs and commit messages (`Titel`, `Quelle`, `Zuordnung`,
  `Fassung`, `Abbild`, `Umwandler`, `Auftrag`). Match the surrounding code; do not translate identifiers.
- **Every error text has a message code** in `protokoll/meldungen.md`; `MeldungTests` enforces it.
- **Protocol changes** start in `protokoll/openapi.yaml`; server, reference server (`*MCP/`), MCP tool
  description (`protokoll/mcp.md`) and conformance test (`pruefen/`) change in the same pull request.
  Additive only until a new major version: old names stay as aliases.
- **No new dependencies** without an issue first. Today: swift-nio, swift-nio-ssl, swift-log,
  swift-argument-parser, system SQLite.
- **The server never decodes, transcodes or decrypts** media (image subtitles to PNG are the one
  exception). Decoding belongs to clients, conversion to the converter.
- Small commits, one topic each, tests with the change.

## 7. Pull requests from agents

Read [CONTRIBUTING.md](CONTRIBUTING.md). In short:

1. **One pull request at a time** per user/agent, one topic, no drive-by renames, reformatting or
   dependency bumps.
2. **Tests run and pasted.** Pull requests without a test run are closed.
3. **Fill in the template honestly**, including "tested on real hardware?" and "AI assistance".
4. **Sign-off is the human's**: the DCO line (`git commit -s`) certifies the human's right to contribute.
   Ask your user to sign off; do not invent a name or e-mail.
5. If an issue exists, link it. If not, and the change is more than a small fix, open (or ask the user to
   open) an issue first.

## 8. Never

- Add keys, key databases, drive firmware, decryption or copy-protection circumvention code.
- Commit real film content, posters or screenshots of copyrighted films.
- Print, log or commit tokens (`mh1_...`), private keys or the user's IP addresses and paths in reports.
- Add telemetry, phoning home, licence checks or accounts with third parties.
