# MCP directories: listings for Cinevia (as of 2026-12-17, server job 87)

The public help for everybody, without a server of one's own, is a separate entry: `cinevia-help`, with its own texts in
`docs/directories.md` there. This page is about the home server only.

Ready-made texts, so the owner's deputy only has to submit them after the public launch (GitHub repository
`cinevia-app/cinevia` public, release 2.0.1 with image `ghcr.io/cinevia-app/cinevia-server:2.0.1`). **None of this
has been submitted yet**; this session sent nothing outside. Formats were checked on the directories' pages on
2026-12-17; double-check briefly before submitting.

## Order

1. **Official MCP Registry** (`server.json` in the repository). Other directories (PulseMCP explicitly) import from
   there.
2. **Glama** (prerequisite for awesome-mcp-servers, which requires a backlink to the Glama listing).
3. **awesome-mcp-servers** (pull request).
4. **Smithery**, **mcp.so**, **PulseMCP** depending on the situation below.

## Shared texts

Where a directory accepts a German text as well, take the German description and hint from `server.json`
(`_meta`, see section 1).

| | Text |
|---|---|
| Name | Cinevia |
| Short text (max. 100 characters) | Self-hosted film library on your home network: search, matching, converter jobs, setup and diagnosis |
| Long text | Cinevia is an open media library server for the Raspberry Pi and Linux. It catalogs films, series, Blu-ray and DVD backups and serves them unchanged to the Cinevia app (Apple TV, iPhone, iPad, Mac). Over MCP an AI assistant can search the catalog, review matches, queue converter jobs, change settings, check for updates and diagnose problems. Start with the tool `status`, the prompts `cinevia_introduction` and `cinevia_troubleshooting`, and the help resources `cinevia://help/{topic}`. The server runs on your own home network (Streamable HTTP with a bearer token): no cloud service, no telemetry. |
| Repository | https://github.com/cinevia-app/cinevia |
| License | Apache-2.0 (`LICENSE`) |
| Transport | Streamable HTTP, `https://<host>:8443/mcp`, `Authorization: Bearer <token>` |
| Installation | `curl -fsSL https://github.com/cinevia-app/cinevia/releases/latest/download/install.sh \| sudo bash`, or `.deb`, or Docker (`compose.example.yml`) |
| Keywords | media server, home server, raspberry pi, self-hosted, film library, blu-ray, apple tv, swift |

Connecting (for texts that show a configuration):

```bash
claude mcp add --transport http cinevia https://<host>:8443/mcp --header "Authorization: Bearer <token>"
```

```json
{ "mcpServers": { "cinevia": { "type": "http", "url": "https://cinevia.local:8443/mcp",
  "headers": { "Authorization": "Bearer <token>" } } } }
```

Important for every description: **a local server on the home network**. There is no public address; the server has
a self-generated certificate. Never enter a real address, host name or token anywhere.

## 1. Official MCP Registry (registry.modelcontextprotocol.io)

File: `server.json` in the root directory (schema `2025-12-11`, validated against the real schema: 0 errors;
`RegistryTests` pins version, image and limits). Contents:

- `name` `io.github.cinevia-app/cinevia`, `title` Cinevia, `description` in English (exactly 100 characters, the
  limit); English details in `_meta` under `io.modelcontextprotocol.registry/publisher-provided`
  (the keys under `app.cinevia/`: description, hint, installation, getting-started; under 4 KB).
- `remotes`: `streamable-http`, URL template `https://{host}:8443/mcp` with the host variable `host` (note
  "local server on the home network"), header `Authorization: Bearer {token}` (secret).
- `packages`: OCI `ghcr.io/cinevia-app/cinevia-server:2.0.1`, transport `streamable-http` at
  `https://localhost:8443/mcp`, Docker arguments as in `compose.example.yml`. Ownership is proven by the label
  `io.modelcontextprotocol.server.name="io.github.cinevia-app/cinevia"`, which both Dockerfiles now set; the
  published image must therefore be built from this state.

Submitting:

```bash
# mcp-publisher: https://github.com/modelcontextprotocol/registry (releases)
mcp-publisher validate              # in the repository, checks server.json
mcp-publisher login github          # see the note on the organization
mcp-publisher publish
```

- **Organization:** only an **owner** of the organization `cinevia-app` may publish under `io.github.cinevia-app/*`.
  According to the registry, the interactive login (`login github`) currently cannot publish for organizations;
  options: GitHub Actions with OIDC, or a personal access token (classic with `read:org`, fine-grained with
  Organization > Members > Read-only): `mcp-publisher login github --token <PAT>`.
- **Open point:** for `remotes`, the registry requires the server to be **publicly reachable** at the URL. Cinevia
  deliberately is not. Verified ownership applies only to the namespace, not to the URL, so the listing should go
  through. If the registry rejects it or objects later: remove `remotes` from `server.json`; the OCI package is
  enough as an installation path (then keep `version` the same; republishing only works with a new version).
- **Every new version:** raise `version` and the image tag in `server.json` together with `Version.swift` (the test
  fails otherwise), and run `mcp-publisher publish` after the release.

## 2. Glama (glama.ai/mcp/servers)

- On https://glama.ai/mcp/servers choose "Add Server" and enter the GitHub repository. Glama reads the README and
  creates a page with the tools and a quality score; the listing is then `https://glama.ai/mcp/servers/cinevia-app/cinevia`.
- Texts: short text and long text (English) above, category **Multimedia** or **Entertainment**, keywords above.
- Whether Glama expects a `glama.json` file in the repository for claiming could not be found out on 2026-12-17 (no
  documentation found); check when submitting, or ask support@glama.ai.
- Afterwards add the badge to README.md (the backlink that awesome-mcp-servers checks):

```markdown
[![Cinevia MCP server](https://glama.ai/mcp/servers/cinevia-app/cinevia/badges/score.svg)](https://glama.ai/mcp/servers/cinevia-app/cinevia)
```

## 3. awesome-mcp-servers (github.com/punkpeye/awesome-mcp-servers)

Pull request: fork, branch `add-cinevia`, extend README.md, commit `Add Cinevia server`. Prerequisite: the Glama
listing and a backlink to it (README badge above); mention the Glama link in the PR text.

- Category: **Multimedia Process** (`#multimedia-process`), sorted alphabetically (under "c").
- Icons: the legend has no icon for Swift, so set none (mention "written in Swift" in the PR); 🏠 (local
  service), 🐧 (Linux). Not 🍎/🪟: the server runs on Linux (on the Mac only for development).
- Line:

```markdown
- [cinevia-app/cinevia](https://github.com/cinevia-app/cinevia) [![cinevia-app/cinevia MCP server](https://glama.ai/mcp/servers/cinevia-app/cinevia/badges/score.svg)](https://glama.ai/mcp/servers/cinevia-app/cinevia) 🏠 🐧 - Self-hosted film library for Raspberry Pi and Linux: search the catalog, review matches, queue audio/DVD conversions, set up, pair devices and diagnose problems over Streamable HTTP on your home network.
```

- PR title: `Add Cinevia (self-hosted film library server)`; text: two sentences from the long text, the Glama link,
  "written in Swift, runs as a single static binary on Linux".

## 4. Smithery (smithery.ai)

The documentation (`smithery.ai/docs`) was not reachable on 2026-12-17 (404). Smithery mainly lists servers that it
starts itself or that are publicly reachable; a server only on the home network fits poorly there. Approach: when
submitting, check whether there is a "local / self-hosted" kind. If so: repository URL, short text, long text,
category **Media/Entertainment**, configuration as above (URL and token as fields, token secret). If only public
URLs are possible: skip it.

## 5. mcp.so

Submit at https://mcp.so/submit?type=server: field "Repository URL" (`https://github.com/cinevia-app/cinevia`)
and "Name" (`Cinevia`); mcp.so reads the description and installation from the README. **It costs money** (as of
2026-12-17: "Standard Listing $69", "Launch Boost $99"). The decision is the owner's; do not submit without their
approval.

## 6. PulseMCP

Currently accepts **no** submissions (page from 2026-09-03: "not accepting new MCP server ... submissions right now")
and recommends the official registry, from which PulseMCP intends to import later. So: do nothing except step 1;
check again in the spring.
