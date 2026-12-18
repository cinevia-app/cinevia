# CLAUDE.md

Instructions for Claude Code. The full guide for all agents is AGENTS.md:

@AGENTS.md

## Claude Code specifics

- All code, identifiers, comments, docs and commit messages are English. End-user guides may additionally
  exist in German as `*.de.md`; German wire names live only in `/api/v1` and the module `LegacyV1`
  (wire-compat for app build 18). Check with `node scripts/language-check.mjs`.
- Installing Cinevia for a user: the project skill `cinevia-install`
  (`.claude/skills/cinevia-install/SKILL.md`).
- Before a server exists: the local setup MCP server [cinevia-setup](https://github.com/cinevia-app/cinevia-setup)
  (`claude mcp add cinevia-setup -- npx -y github:cinevia-app/cinevia-setup`).
- Connecting this server as an MCP server: `docs/mcp-getting-started.md` and `docs/mcp-clients.md`. Tools then
  appear as `mcp__cinevia__*`; start with the prompt `cinevia_introduction` or the tool `status`.
- On the server: `cinevia-server pairing show`, `pairing confirm <code>`, `web-link`, `diagnose --json`,
  `token create --data /var/lib/cinevia --name <name> --permissions <list>`.
- Before proposing a pull request: run the tests from AGENTS.md section 5 and paste the summary.
