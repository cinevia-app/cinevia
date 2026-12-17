# Cinevia with an AI assistant

Ready-made prompts for assistants that do not read `AGENTS.md` by themselves (ChatGPT, Gemini, Copilot
Chat …). Claude Code and Codex read [AGENTS.md](../../AGENTS.md) automatically in this repository.

## Install Cinevia

If your assistant can start local MCP servers (Claude Code, Claude Desktop, Codex …), add
[cinevia-setup](https://github.com/cinevia-app/cinevia-setup) first (`npx -y github:cinevia-app/cinevia-setup`); it does the steps below as tools.

> Please install the Cinevia media server on my Raspberry Pi at **192.168.1.50** (SSH user **pi**).
> My films are on **a USB disk / my NAS / …**. Follow these instructions step by step:
> https://github.com/cinevia-app/cinevia/blob/main/.claude/skills/cinevia-installieren/SKILL.md
> Show me every command before you run it, and ask me before you change disks, mounts or users.

## Connect the assistant (MCP)

> Help me connect you to my Cinevia server via MCP. Follow
> https://github.com/cinevia-app/cinevia/blob/main/docs/mcp-einstieg.en.md
> and give the token only the rights `lesen,pflegen,verwalten` (`verwalten` for `diagnose` and `bericht_erstellen`).

## Get started on my server

> Use the Cinevia prompt `cinevia_einfuehrung` (or the tool `zustand`) and tell me what to do next.

## Check my archive

> Use the Cinevia tool `diagnose` and tell me in plain words whether everything is fine.
> If something is wrong, explain the cause and suggest the smallest fix; do not change anything without asking.

## Report a bug

> Something does not work: <describe>. Call `bericht_erstellen`, show me the full report, and only after I
> agree open an issue at https://github.com/cinevia-app/cinevia/issues with it.

## Contribute

> I want to fix <issue link>. Read AGENTS.md and CONTRIBUTING.md of cinevia-app/cinevia first. Make the
> smallest change that fixes it, add a test, run `swift test`, and show me the diff and the test output
> before we open a pull request together.

---

**Deutsch:** Die Vorlagen funktionieren genauso auf Deutsch, z. B. *„Installiere Cinevia auf meinem Raspberry
Pi unter 192.168.1.50 (Nutzer pi) und folge dabei Schritt für Schritt dieser Anleitung: …/SKILL.md. Zeig mir
jeden Befehl vorher und frag mich, bevor du Platten oder Benutzer änderst.“*
