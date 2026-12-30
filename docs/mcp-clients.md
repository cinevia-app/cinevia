# MCP: connecting Claude Code, Claude Desktop, Codex and other clients

Getting started (token, prompts, help resources, what to ask): [mcp-getting-started.md](mcp-getting-started.md).
This page adds what some clients need on top: the server certificate, Claude Desktop and clients that only
start local programs.

| Endpoint | Transport | Authentication |
|---|---|---|
| `https://<server>:8443/mcp` | Streamable HTTP (JSON-RPC 2.0), revisions 2025-03-26 to 2026-07-28 | `Authorization: Bearer mh1_...` |

**No server yet?** The server's MCP endpoint exists only after the installation. Before that, the small local
MCP server [cinevia-setup](https://github.com/cinevia-app/cinevia-setup) helps: it runs on your computer (stdio,
no telemetry), explains Cinevia, checks the target machine over SSH with your own keys, installs with the
official steps (every command shown first, dry run by default), finds servers on the network and helps with
pairing.

```bash
claude mcp add cinevia-setup -- npx -y github:cinevia-app/cinevia-setup        # Claude Code
```

Claude Desktop and other stdio clients: `"command": "npx", "args": ["-y", "github:cinevia-app/cinevia-setup"]`.
Once the server runs, continue with step 1 below.

**Questions before you have a server,** or about discs, hardware and errors: the public
[cinevia-help](https://github.com/cinevia-app/cinevia-help) answers them without an account and without access to
your home.

The Cinevia apps have their own MCP endpoint for remote control of the app itself; see the
[cinevia-apple](https://github.com/cinevia-app/cinevia-apple/blob/main/docs/mcp-app.md) repository.

## 1. Create a token for the assistant

On the server (shown exactly once, keep it like a password):

```bash
sudo -u cinevia cinevia-server token create --data /var/lib/cinevia --name assistant --permissions read,play,control,maintain,manage
```

Pick the permissions the assistant needs, no more:

| Permission | Allows |
|---|---|
| `read` | search, read the catalog, `status`, prompts and help |
| `play` | fetch films, change progress, watchlist and sound offset |
| `control` | start films on a paired device and control them (pause, seek, tracks) |
| `maintain` | correct and confirm matches, scan sources, converter jobs |
| `manage` | `diagnose`, `create_report`, settings, tokens, devices, updates |

Revoke it any time: `sudo -u cinevia cinevia-server token revoke` on the server.

## 2. Trust the server's certificate

The server uses a self-signed certificate. Node-based clients (Claude Code, `mcp-remote`) need to trust it:

```bash
mkdir -p ~/.cinevia
ssh <user>@<server> 'sudo cat /var/lib/cinevia/tls/certificate.pem' > ~/.cinevia/certificate.pem
export NODE_EXTRA_CA_CERTS=~/.cinevia/certificate.pem     # put this into your shell profile
```

The certificate names the host name, `<host>.local`, `localhost` and the server's addresses. Use one of
those in the URL. Compare the fingerprint in the server log (`journalctl -u cinevia-server | grep -i finger`)
with the certificate if you want to be sure:
`openssl x509 -in ~/.cinevia/certificate.pem -noout -pubkey | openssl pkey -pubin -outform der | openssl dgst -sha256 -binary | base64`.

## 3. Add the server to your assistant

### Claude Code

```bash
claude mcp add --transport http --scope user cinevia https://cinevia-pi.local:8443/mcp \
  --header "Authorization: Bearer mh1_..."
claude mcp list                      # cinevia: … (HTTP) - ✔ Connected
```

Tools then appear as `mcp__cinevia__…`, the prompts as `/mcp__cinevia__cinevia_introduction` and
`/mcp__cinevia__cinevia_troubleshooting`. Try: *"Run the Cinevia diagnosis and tell me if anything is wrong."*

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
        "NODE_EXTRA_CA_CERTS": "/Users/you/.cinevia/certificate.pem"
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
  env = { CINEVIA_AUTH = "Bearer mh1_...", NODE_EXTRA_CA_CERTS = "/home/you/.cinevia/certificate.pem" }
  ```

## 4. What to ask

| You say | The assistant uses |
|---|---|
| "What is Cinevia, and what should I do next?" | prompt `cinevia_introduction`, `status` |
| "Is my archive running? What happened last night?" | `diagnose` |
| "Which titles still need checking? Let's go through them." | `open_matches`, `check_title`, `set_match`, `confirm_match` |
| "I copied new films to the disk." | `scan_source`, `get_source_findings` |
| "Play Holiday Film 2019 on the living room Apple TV." | `search_titles`, `start_playback` |
| "Convert the DTS track of this film for my old TV." | `create_job`, `jobs_overview` |
| "Something is broken, write a bug report." | `create_report` (you see the text before anything is posted) |

All tools with parameters: [protocol/mcp.md](../protocol/mcp.md).

## 5. Safety

- The MCP endpoint has the same protection as the REST API: TLS, token, permissions per token. An assistant
  can never do more than its token allows.
- Keep the server in your home network. Do not forward port 8443 on your router.
- Destructive or far-reaching actions (installing updates, cleaning up sidecars, revoking tokens) should
  always be confirmed by you. Good clients ask before every tool call; keep that switched on.
- `create_report` leaves out tokens, user names, the host name and addresses; film titles or folders can be in it. Read the
  report before you share it.
