# Cinevia with an AI assistant: getting started with MCP (as of 2026-12-17)

Cinevia can be operated entirely through an AI assistant that speaks MCP (Claude, Codex, Copilot and others): have
it explain things, set up the server, pair devices, search and match films, convert audio, find errors. Technical
description: [protocol/mcp.md](../protocol/mcp.md), section 2.3. Listings in MCP directories:
[mcp-directories.md](mcp-directories.md).

## 1. Connecting

The MCP server is part of Cinevia and runs on your machine in your home network at `https://<host>:8443/mcp`. It
needs a **token**:

```bash
sudo -u cinevia cinevia-server token create --data /var/lib/cinevia --name AI --permissions read,control,maintain,manage
```

Run this on the machine. Leave out what the assistant should not do: `read` (look and explain), `control` (start and
control films on your devices), `maintain` (matches, jobs), `manage` (diagnosis, settings, updates). There is no page for
tokens in the browser.

```bash
claude mcp add --transport http cinevia https://<host>:8443/mcp --header "Authorization: Bearer <token>"
```

Other clients: type "HTTP" or "Streamable HTTP", the same address and header. The server has a self-generated
certificate; some clients want it confirmed once.

## 2. Getting going

The easiest way is to choose the **prompt `cinevia_introduction`** in the client (in Claude Code:
`/mcp__cinevia__cinevia_introduction`). The assistant then explains what Cinevia is, reads the state of your server
and suggests the next steps, one at a time. Or just ask: "What is the state of my Cinevia server?"

| What | For |
|---|---|
| Tool `status` | Overview: version, set up or not, sources, number of titles, what needs review, waiting devices (without code), companion audio, open notes and **next steps**. Permission `read`. |
| Prompt `cinevia_introduction` | Guided introduction with the current state. Argument `language` (de/en). |
| Prompt `cinevia_troubleshooting` | Guided troubleshooting: `diagnose`, problems one by one, and finally a bug report that you submit yourself. Arguments `description` (what does not work) and `language`. |
| Tool `help` | Instructions for this server version: `installation`, `apps`, `pairing`, `remote_access` (watching away from home), `discs` (backing up DVD, Blu-ray, 4K UHD, HD DVD), `sources`, `converter`, `companion_audio`, `backup`, `moving`, `update`, `privacy`. Argument `language` (de/en). Also as resources `cinevia://help/{topic}`. |
| Tools `list_devices`, `start_playback`, `control_playback` | See what is playing and control it: "Start Miami Vice in the living room." The Cinevia app must be open on the device. Permission `control`. |

The next steps depend on the state:

- **not set up yet:** create your login in the browser and choose folders ([installation.md](installation.md));
- **no source**, or a source is not reachable: choose a folder, check the disk (`cinevia://help/sources`);
- **no device yet:** open the Cinevia app, choose the server, enter the code (`cinevia://help/pairing`);
- **discs with DTS or TrueHD:** companion audio, so every device can play the sound (`cinevia://help/companion_audio`);
- **titles to review:** `open_matches`, then confirm if you want.

## 3. When something does not work

Choose the prompt `cinevia_troubleshooting` or say what does not work. The assistant calls `diagnose` (permission
`manage`) and explains each problem and the next step. If that does not help, it uses `create_report` to write a bug
report without tokens, names and addresses; you read it and submit it yourself at
<https://github.com/cinevia-app/cinevia/issues>. If the server does not answer at all: on the machine run
`sudo cinevia-server diagnose`.

## 4. What stays with you

On purpose, an assistant cannot do these things; `help` tells it where you do them: create the first login, add sources,
approve a pairing, invite somebody, open the access from the internet, create or revoke tokens, rename or unpair devices, enter the
TMDB key, change profiles with PIN and age rating, read the security log.

## 5. What the assistant sees

Only what the token allows. `status`, prompts and help contain no tokens, keys or pairing codes.
Pairing codes via the assistant are off by default (`pending_pairings`; `"mcpPairing": true` turns them on). Changes
made over MCP are recorded in the server's audit log. More: `cinevia://help/privacy`.
