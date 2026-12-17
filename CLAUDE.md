# CLAUDE.md

Instructions for Claude Code. The full guide for all agents is AGENTS.md:

@AGENTS.md

## Claude Code specifics

- Installing Cinevia for a user: the project skill `cinevia-installieren`
  (`.claude/skills/cinevia-installieren/SKILL.md`).
- Before a server exists: the local setup MCP server [cinevia-setup](https://github.com/cinevia-app/cinevia-setup)
  (`claude mcp add cinevia-setup -- npx -y github:cinevia-app/cinevia-setup`).
- Connecting this server as an MCP server: `docs/mcp-einstieg.en.md` (German: `docs/mcp-einstieg.md`). Tools then appear as `mcp__cinevia__*`;
  start with the prompt `cinevia_einfuehrung` or the tool `zustand`.
- Before proposing a pull request: run the tests from AGENTS.md section 5 and paste the summary.
