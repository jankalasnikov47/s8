---
name: claude-sub-switcher
description: Switch between paid Claude Code subscriptions with `csub` when hitting a 5-hour or 7-day rate limit, or to check remaining quota across profiles. Use for "rate limit", "hit limit", "switch claude subscription", "switch account", "csub", "which claude account has quota", or before starting a long session.
---

# Claude Subscription Switcher (`csub`)

This machine uses `csub` to switch between multiple paid Claude Code subscriptions using official `CLAUDE_CONFIG_DIR` profiles and official `statusLine` rate-limit caching.

## Safety rules

- Never run `claude logout` to switch accounts (that breaks per-profile MCP auth).
- Never read or touch Keychain items, OAuth tokens, or private Anthropic APIs.
- Always use `csub` commands; `~/.config/csub/` holds plain local state only.

## OpenAI (Codex) accounts

`csub` also switches the ChatGPT accounts used by OpenAI's Codex CLI, with one official `CODEX_HOME` per account. They have their own selection, next to the Claude one: `csub status --json` lists them under `openai`, and `csub best --openai --json` / `csub switch --best --openai --json` pick among them. `csub switch <id>` works for either kind. Never read or copy `auth.json`.

## Antigravity (agy) accounts

`csub status --json` lists the Google accounts used with Google's Antigravity CLI under `antigravity`: their quota per model group, and `signedInEmail`, the account `agy` is signed in as. `agy` keeps one sign-in for the whole Mac, so using another account means `csub switch <id>`, which signs `agy` out and in again in the browser and moves every running `agy` session with it. Never run it, `agy logout` or `agy login` without the user's go, and never to get around a limit: Google warns that moving between accounts for quota can flag them, so `csub best` and the rules never pick an Antigravity account. With `--json`, `csub switch <id>` only says whether that account is the one in use. Never read or copy the Keychain item `agy` keeps its sign-in in.

## When hitting a rate limit or checking quota

1. Inspect current usage and reset countdowns across all profiles:
   ```sh
   csub status --json
   ```
2. Check which profile has available headroom and the soonest active reset:
   ```sh
   csub best --json
   ```
   - Exit code `0`: an available profile exists (`profile.id`, `reason`).
   - Exit code `2`: all profiles are at or near cap (`>= 95%`); check `nextResetProfileId` and `nextResetAt` and report when quota resets.
3. Switch automatically to the best available subscription:
   ```sh
   csub switch --best --json
   ```
   Or switch to a named profile:
   ```sh
   csub switch <profile-id> --json
   ```
4. Tell the user the selection changed and that it applies to new sessions and `claude --resume`. The session you are running in keeps its account until it is restarted, so the current turn is not interrupted and each profile's MCP auth stays intact.

## Rules may already have switched

The user's rules (`csub rules`) run after every Claude Code turn. When the selected account runs out they may already have moved new sessions to another account (the status line then shows `⇄ new sessions: <account>`), or, with `on-out notify`, deliberately stayed. Read `csub rules` before switching against them.

## MCP servers on another account

After a switch, an MCP server may still need a one-time sign-in on that account. `csub mcp` shows which; `csub mcp login <account>` runs the official `claude mcp login` for each (it opens a browser, so ask the user before running it).

## When a switch seems to do nothing

`csub status --json` reports `switchingConnected`. If it is `false`, Terminal or T3 Code still start the real `claude` binary and never read the selection; `switchingProblems` lists why. Fix it with:

```sh
csub setup
```

`runningSessions` per profile shows which sessions are still on which account.

## When csub is off

`csub status` warns `csub is off` after the user quit S8 or ran `csub off`: `claude` and `codex` then start with their own default folders, pins are ignored and no rule runs, so a switch changes nothing. Do not turn it on (`csub on`) without the user's go; they turned it off on purpose.

## Pinned projects

A folder can be pinned to an account (`csub pins` lists them): new sessions started in it, or in a git worktree of it, use that account whatever account is selected, so a switch does not move them. When the pinned account runs out, the rules move the project by themselves (`csub rules check` runs them now): it uses the best account, or the next one in the order, until its own has quota again, and `csub pins` shows that as `work  → personal until work has quota again`. With "ask before switching" the rules only ask. Before switching because the current project's account is out, check `csub pins`: in a pinned project, a switch changes nothing, and pinning it to another account for good (`csub pin <account>`, run in the project) is only done on the user's go, since it decides which subscription that project bills to.

## Where the week is heading

`csub status` prints, per account, where the weekly limit is heading at the week's pace so far ("At this pace you hit the weekly cap on Thursday around 13:00, …"); `--json` has it as `pace`. `csub history [account]` shows the week per day. Use it to suggest which account to use for a long task.

## Limit resets

Claude Code can offer its own resets (`/limit-reset`, interactive, the user runs it). `csub status` shows per Claude account `Limit resets: …` from what Claude Code saved locally ("2 left · use by 3 Dec", "Offered", "1 a week" or "None"); `--json` has it as `limitResets`. At a limit with resets left, tell the user they can run `/limit-reset` themselves; never run it for them, since it spends a reset.

## Handing work to another account or tool

When the account is out, or the user wants another model to continue, `csub handoff [claude | codex | <account>]` writes a handoff note, saves the code to a `handoff/<time>` branch and starts the other tool in this folder with the note. From inside a session use the `handoff` skill instead, so you write the note yourself. Earlier handoffs: `csub handoff list`. This week's sessions of both tools, running and finished, with the handoff line for each: `csub agents`.
