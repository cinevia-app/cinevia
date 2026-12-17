# MCP: connecting an assistant to Cinevia

*Deutsch: [mcp-einstieg.md](mcp-einstieg.md) (Einstieg mit Prompts und Hilfe); Kurzfassung dieser Anleitung am Ende.*

Cinevia speaks the [Model Context Protocol](https://modelcontextprotocol.io). Connect an AI assistant and it
can help you run your archive: check that everything works, clean up the "to check" list with you, start
playback on a device, explain an error and write a bug report. Everything the web interface can do is an
MCP tool. You do not need an assistant to use Cinevia; this is an offer, not a requirement.

| Endpoint | Transport | Authentication |
|---|---|---|
| `https://<server>:8443/mcp` | Streamable HTTP (JSON-RPC 2.0), revisions 2025-03-26 to 2026-07-28 | `Authorization: Bearer mh1_...` |

**No server yet?** The server's MCP endpoint exists only after the installation. Before that, the small local
MCP server [cinevia-setup](https://github.com/cinevia-app/cinevia-setup) helps: it runs on your computer (stdio, no telemetry), explains Cinevia,
checks the target machine over SSH with your own keys, installs with the official steps (every command shown
first, dry run available), finds servers on the network and helps with pairing.

```bash
claude mcp add cinevia-setup -- npx -y github:cinevia-app/cinevia-setup        # Claude Code
```

Claude Desktop and other stdio clients: `"command": "npx", "args": ["-y", "github:cinevia-app/cinevia-setup"]`.
Once the server runs, continue with step 1 below.

The Cinevia apps have their own MCP endpoint for remote control of the app itself; see the
[cinevia-apple](https://github.com/cinevia-app/cinevia-apple/blob/main/docs/mcp-app.md) repository.

## 1. Create a token for the assistant

On the server (shown exactly once, keep it like a password):

```bash
sudo -u cinevia cinevia-server token anlegen --daten /var/lib/cinevia --name assistant --rechte lesen,pflegen,verwalten
```

Pick the rights the assistant needs, no more:

| Right | Allows |
|---|---|
| `lesen` | search, read the catalogue |
| `abspielen` | start playback on a device |
| `steuern` | remote control (pause, seek, tracks) |
| `pflegen` | correct and confirm matchings, scan sources, converter jobs |
| `verwalten` | `diagnose`, `bericht_erstellen`, tokens, devices, updates |

Revoke it any time: `cinevia-server token widerrufen` or in the web interface under devices.

## 2. Trust the server's certificate

The server uses a self-signed certificate. Node-based clients (Claude Code, `mcp-remote`) need to trust it:

```bash
mkdir -p ~/.cinevia
ssh <user>@<server> 'sudo cat /var/lib/cinevia/tls/zertifikat.pem' > ~/.cinevia/zertifikat.pem
export NODE_EXTRA_CA_CERTS=~/.cinevia/zertifikat.pem     # put this into your shell profile
```

The certificate names the host name, `<host>.local`, `localhost` and the server's addresses. Use one of
those in the URL. Compare the fingerprint in the server log (`journalctl -u cinevia-server | grep -i finger`)
with the certificate if you want to be sure:
`openssl x509 -in ~/.cinevia/zertifikat.pem -noout -pubkey | openssl pkey -pubin -outform der | openssl dgst -sha256 -binary | base64`.

## 3. Add the server to your assistant

### Claude Code

```bash
claude mcp add --transport http --scope user cinevia https://cinevia-pi.local:8443/mcp \
  --header "Authorization: Bearer mh1_..."
claude mcp list                      # cinevia: … (HTTP) - ✔ Connected
```

Tools then appear as `mcp__cinevia__…`. Try: *"Run the Cinevia diagnosis and tell me if anything is wrong."*

### Claude Desktop

Claude Desktop's custom connectors are reached from the cloud and cannot see a server in your home network.
Use the local bridge [`mcp-remote`](https://www.npmjs.com/package/mcp-remote) (needs Node.js) in
`claude_desktop_config.json` (Settings → Developer → Edit Config):

```json
{
  "mcpServers": {
    "cinevia": {
      "command": "npx",
      "args": ["-y", "mcp-remote", "https://cinevia-pi.local:8443/mcp",
               "--header", "Authorization:${CINEVIA_AUTH}"],
      "env": {
        "CINEVIA_AUTH": "Bearer mh1_...",
        "NODE_EXTRA_CA_CERTS": "/Users/you/.cinevia/zertifikat.pem"
      }
    }
  }
}
```

Restart Claude Desktop. The Cinevia tools appear in the tools menu.

### Other clients

- **Clients with Streamable HTTP** (Cursor, VS Code, Codex and others): URL `https://<server>:8443/mcp`,
  header `Authorization: Bearer mh1_...`, and the certificate from step 2.
- **Clients that only start local programs (stdio):** use `mcp-remote` as in the Claude Desktop example,
  e.g. for Codex in `~/.codex/config.toml`:

  ```toml
  [mcp_servers.cinevia]
  command = "npx"
  args = ["-y", "mcp-remote", "https://cinevia-pi.local:8443/mcp", "--header", "Authorization:${CINEVIA_AUTH}"]
  env = { CINEVIA_AUTH = "Bearer mh1_...", NODE_EXTRA_CA_CERTS = "/home/you/.cinevia/zertifikat.pem" }
  ```

## 4. Where to start: prompts, resources, `zustand`

Besides tools, the server offers MCP **prompts** and **resources** (MCP revision 2025-06-18: `prompts/list`,
`prompts/get`, `resources/list`, `resources/read`). Most clients show prompts as slash commands or in a menu.

| Name | Kind | What it does |
|---|---|---|
| `cinevia_einfuehrung` | prompt | explains Cinevia and suggests the next steps for this server: setup pending, no source yet, devices waiting to pair, audio conversion |
| `cinevia_fehlersuche` | prompt | walks through `diagnose` and, if needed, `bericht_erstellen` |
| `cinevia://hilfe/{thema}` | resource | help texts from the documentation: `koppeln`, `quellen`, `begleitton`, `sicherung`, `aktualisierung`, `datenschutz`; German or English |
| `zustand` | tool | short overview: version, setup, sources, number of titles, waiting pairings, open notices |

All of them need only the right `lesen` and contain no secrets. In Claude Code, for example:
`/mcp__cinevia__cinevia_einfuehrung`.

## 5. What to ask

| You say | The assistant uses |
|---|---|
| "What is Cinevia, and what should I do next?" | prompt `cinevia_einfuehrung`, `zustand` |
| "Is my archive running? What happened last night?" | `diagnose` |
| "Which titles still need checking? Let's go through them." | `offene_zuordnungen`, `titel_pruefen`, `zuordnung_setzen`, `zuordnung_bestaetigen` |
| "I copied new films to the disk." | `quelle_scannen`, `quelle_befunde` |
| "Play Ferienfilm 2019 on the living room Apple TV." | `titel_suchen`, `wiedergabe_starten` |
| "Convert the DTS track of this film for my old TV." | `auftrag_anlegen`, `auftraege_uebersicht` |
| "Something is broken, write a bug report." | `bericht_erstellen` (you see the text before anything is posted) |

All tools with parameters: [protokoll/mcp.md](../protokoll/mcp.md).

## 6. Safety

- The MCP endpoint has the same protection as the REST API: TLS, token, rights per token. An assistant can
  never do more than its token allows.
- Keep the server in your home network. Do not forward port 8443 on your router.
- Destructive or far-reaching actions (installing updates, cleaning up sidecars, revoking tokens) should
  always be confirmed by you. Good clients ask before every tool call; keep that switched on.
- `bericht_erstellen` leaves out tokens, paths with names and film titles. Read the report anyway before
  you share it.

---

## Deutsch (Kurzfassung)

0. **Noch kein Server?** Der lokale MCP-Server [cinevia-setup](https://github.com/cinevia-app/cinevia-setup) hilft schon vor der Installation:
   `claude mcp add cinevia-setup -- npx -y github:cinevia-app/cinevia-setup`.
1. **Token anlegen** (auf dem Server, wird einmal angezeigt):
   `sudo -u cinevia cinevia-server token anlegen --daten /var/lib/cinevia --name assistent --rechte lesen,pflegen,verwalten`
   (`verwalten` braucht es für `diagnose` und `bericht_erstellen`)
2. **Zertifikat holen** und `NODE_EXTRA_CA_CERTS` darauf zeigen lassen (Abschnitt 2).
3. **Claude Code:** `claude mcp add --transport http --scope user cinevia https://cinevia-pi.local:8443/mcp --header "Authorization: Bearer mh1_..."`.
   **Claude Desktop:** über `mcp-remote` wie in Abschnitt 3.
4. Einstieg mit dem Prompt `cinevia_einfuehrung` oder dem Werkzeug `zustand` (Recht `lesen`); Hilfetexte als
   Ressourcen `cinevia://hilfe/{thema}`, Fehlersuche mit dem Prompt `cinevia_fehlersuche`.
   Fragen wie *„Läuft mein Archiv?“* (`diagnose`) oder *„Schreib einen Fehlerbericht“* (`bericht_erstellen`).
5. Server im Heimnetz lassen, keine Portweiterleitung; Updates und Löschungen nur nach deiner Zustimmung.
