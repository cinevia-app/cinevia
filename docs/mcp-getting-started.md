# Cinevia with an AI assistant: getting started with MCP (as of 2026-12-17)

Cinevia can be operated entirely through an AI assistant that speaks MCP (Claude, Codex, Copilot and others): have
it explain things, set up the server, pair devices, search and match films, convert audio, find errors. Technical
description: [protocol/mcp.md](../protocol/mcp.md), section 2.3. Listings in MCP directories:
[mcp-directories.md](mcp-directories.md).

## 1. Connecting

The MCP server is part of Cinevia and runs on your machine in your home network at `https://<host>:8443/mcp`. It
needs a **token**:

- in the browser: `https://<host>.local:8443/web/`, administration, tokens; permissions `read` (enough to get to
  know it), `maintain` (matches, jobs), `manage` (diagnosis, settings, updates);
- or on the machine: `sudo -u cinevia cinevia-server token create --data /var/lib/cinevia --name AI --permissions read,manage`.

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
| Resources `cinevia://help/{topic}` | Help to read, also for the assistant: `pairing`, `sources`, `companion_audio`, `backup`, `update`, `privacy`. English with `?language=en` or via the client's language setting. |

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

## 4. What the assistant sees

Only what the token allows. `status`, prompts and help contain no tokens, keys or pairing codes.
Pairing codes via the assistant are off by default (`pending_pairings`; `"mcpPairing": true` turns them on). Changes
made over MCP are recorded in the server's audit log. More: `cinevia://help/privacy`.
