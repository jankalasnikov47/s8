<p align="center"><img src="docs/s8-icon.png" width="112" alt="S8 app icon: an 8 of two rings with its S-curve in lime, on dark ink"></p>

<h1 align="center">S8</h1>

<p align="center">
  <b>Switch between your Claude Code and Codex subscriptions from the macOS menu bar, without logging out. Keep your Antigravity accounts in view and switch them too.</b><br>
  S for subscription, 8 for unlimited: ∞ standing up.
</p>

<p align="center">
  <img src="docs/showcase.png" width="920" alt="The macOS menu bar with the S8 item open: one ring per provider, Claude at 0% with a red dot and OpenAI at 48% in green. Under it hangs the Accounts tab with limits and a weekly burn-down; beside it the Rules tab with pinned projects and when to switch, the Agents tab with running and finished sessions, and the MCP tab in light mode with sign-ins per account">
</p>

If you pay for more than one Claude or ChatGPT plan (a work seat and a personal one, say), S8 keeps each account signed in in its own folder and decides which account new `claude` and `codex` sessions start on. It shows how much of every limit is left and where the week's pace leads, asks before moving you to the account with room, and can hand a session to another account or tool without losing the thread.

Google's Antigravity CLI (`agy`) keeps one sign-in for the whole Mac, so its accounts work differently: S8 shows every account's quota per model group, says which one `agy` is signed in as, and switches by signing `agy` out and in again with the official commands (see [Antigravity](#antigravity-one-sign-in-at-a-time)).

S8 is two things that share one Swift library (`CSubCore`):

- **S8.app**: a native SwiftUI menu bar app with a Liquid Glass panel and no Dock icon.
- **`csub`**: a fast CLI for Terminal, scripts and coding agents. The app and the CLI read and write the same plain files in `~/.config/csub/`.

## How it works

<p align="center">
  <img src="docs/how-it-works.png" width="920" alt="Diagram: three sessions (claude, claude, codex) run through S8, which sends them to accounts with room. The work Claude account is at 0% left and its route is blocked; the personal Claude account (81% left) takes the Claude sessions, and the team ChatGPT account (48% left) takes Codex. The menu bar shows 81%.">
</p>

Every `claude` and `codex` session starts through S8's launcher, which picks the account it runs on. Here `work` is out, so new Claude sessions go to `personal`, Codex runs on the ChatGPT account `team`, and the menu bar shows what the selected account has left.

## Highlights

- **Every account and every limit at a glance.** The 5-hour, weekly and model limits (such as Fable's weekly limit) are shown as what is *left*, with a weekly burn-down and a plain verdict: *Lasts the week* or *Runs out Fri 11:00*.
- **Switching without logging out.** Each account lives in its own official config folder, so MCP sign-ins and project approvals stay where they are. New sessions follow a switch, and a running session keeps its account.
- **Claude Code and Codex side by side.** Claude plans and ChatGPT plans (Plus, Pro, Pro Lite) each keep their own selection.
- **Antigravity too.** Each Google account you use with `agy` (Google AI Pro, Ultra, or a Google Cloud project) with its 5-hour and weekly limits per model group, the one `agy` is signed in as, and a click that signs `agy` in as another. Never switched by a rule.
- **Rules.** An account counts as out at 95 % used. S8 then asks before switching (the default), or switches to the best account or in your order. It can switch back after the reset, remind you before a reset, and move only Fable sessions when only Fable runs out.
- **Project pins.** Pin a repository and all its worktrees to one account, so client work and side projects run on different subscriptions. When the pinned account runs out, the rules move the project to the next account until its own has quota again.
- **Agents and handoff.** S8 lists the last week's Claude Code and Codex sessions. **Hand off…** moves one to another account or tool. The note is written by the session itself or built from the transcript, and the code is saved to a handoff branch first.
- **MCP sign-ins per account.** S8 shows which servers need a sign-in on which account. You sign in once with the official `claude mcp login`, and switching never asks again.
- **Agent friendly.** `csub status --json`, `csub best`, `csub switch --best` and a ready-made skill let a coding agent move to an account with room by itself.

## Screens

<table>
  <tr>
    <td align="center"><img src="docs/accounts.png" width="200" alt="Accounts tab: two Claude accounts, the selected one out of its 5-hour limit, the weekly and Fable limits as what is left, and a burn-down of the week"></td>
    <td align="center"><img src="docs/rules.png" width="200" alt="Rules tab: pinned projects, when an account counts as out, whether to ask, switch to the best account or switch in your order, switch back after the reset, and notifications"></td>
    <td align="center"><img src="docs/agents.png" width="200" alt="Agents tab: three running sessions with Hand off buttons, and finished sessions with the project, account and time"></td>
    <td align="center"><img src="docs/mcp.png" width="200" alt="MCP tab in light mode: servers with a signed-in or needs-sign-in chip per account and a Sign In button"></td>
  </tr>
  <tr>
    <td align="center"><b>Accounts</b><br>limits, pace and the week's burn-down</td>
    <td align="center"><b>Rules</b><br>when to switch, and the order</td>
    <td align="center"><b>Agents</b><br>sessions and handoff</td>
    <td align="center"><b>MCP</b><br>sign-ins per account</td>
  </tr>
</table>

All screenshots use made-up accounts.

## Official surfaces only

S8 works only through what Claude Code, Codex and the Antigravity CLI already offer:

1. **One official config folder per account.** Claude accounts use `CLAUDE_CONFIG_DIR` (`~/.claude-profiles/<name>`) and ChatGPT accounts use `CODEX_HOME` (`~/.codex-profiles/<name>`). Each is signed in once with the normal `claude` or `codex login`. Switching never runs `claude logout`. The Antigravity CLI has no such folder setting: it keeps one sign-in, which S8 switches with the official `agy logout` and `agy login`.
2. **The unmodified official binaries.** The `claude` and `codex` launchers only set the folder and then `exec` the real binary. `agy` runs as it is, with no launcher.
3. **Usage from official sources.**
   - Claude Code `>= 2.1.80` pipes `rate_limits` to the status line, which `csub statusline` caches and then chains to your own status line.
   - Claude Code's own usage cache, refreshed with the official `claude -p /usage` while an account works or when you press Refresh. This uses no model quota and saves no session.
   - For Codex, the rate limits it writes into its own session logs. The e-mail and plan come from the official `codex app-server` (`account/read`).
   - For Antigravity, the official `agy usage --json` for the account `agy` is signed in as, and `agy login --status` for who that is. Neither uses model quota.
4. **No secrets touched.** S8 does no OAuth token extraction, reads nothing from the Keychain, proxies no traffic and makes no API calls to Anthropic, OpenAI or Google of its own. It never reads or copies Codex's `auth.json`, nor the Keychain item `agy` keeps its sign-in in. Whether a login still works is asked with the official `claude auth status`, which answers only `loggedIn`.
5. **No secrets stored.** `~/.config/csub/` holds plain local state only (see [Local state](#local-state-configcsub)).

---

## Requirements

- macOS 26 or newer (the panel uses the system Liquid Glass)
- Swift 6.2 or Xcode 26 command line tools. Full Xcode 26 also compiles the app icon (`Resources/AppIcon.icon`, an Icon Composer file); without it the app gets the generic icon.
- The official Claude Code CLI `>= 2.1.80` (`claude --version`)
- For ChatGPT accounts: the official Codex CLI (`codex --version`; tested with 0.166)
- For Antigravity accounts: the official Antigravity CLI `>= 1.5.22`, which added `agy usage` (`agy --version`; tested with 1.5.23)

## Install

```sh
git clone https://github.com/jankalasnikov47/s8.git
cd s8
./scripts/install.sh
```

This builds and installs `csub` into `~/.local/bin`, the `claude` and `codex` launchers, `S8.app` into `/Applications`, and the agent skills. To build without installing, run `./scripts/build-app.sh`, which outputs `dist/S8.app` and `.build/release/csub`.

### Connect switching

```sh
csub setup
```

Selecting an account only writes `~/.config/csub/active`. Nothing changes until the places that start Claude read that file, and `csub setup` connects them. It is safe to run again:

1. **Launcher.** Installs the launcher at `~/.local/share/csub/bin/claude` (and `codex`). Keeping it there, instead of replacing `~/.local/bin/claude`, lets Claude Code's own updater keep updating the real binary.
2. **Terminal and scripts.** Appends a marked `PATH` block to `~/.zprofile` and `~/.zshrc`, so `claude` resolves to the launcher. Open a new terminal window afterwards.
3. **T3 Code.** If you use [T3 Code](https://t3.codes), it points the Claude instance's `binaryPath` in `~/.t3/userdata/settings.json` at the launcher, keeping the original as `settings.json.before-csub`. A Codex instance that runs your own Codex gets the same. An instance with its own home folder is left alone, because it is pinned to one account on purpose.
4. **Shared sessions and settings.** Links `projects`, `skills`, `plugins`, `agents`, `commands`, `hooks`, `plans`, `todos`, `tasks`, `file-history`, `settings.json`, `CLAUDE.md`, `keybindings.json` and `history.jsonl` of every account folder to `~/.claude`, so `claude --resume` finds a session after a switch. The login stays per account: `.claude.json` and Claude Code's credentials are never linked, copied or read. Nothing is deleted: a real file is set aside as `<name>.before-csub`, and a non-empty folder is left in place.

`csub doctor` checks the result at any time. To undo, delete the block between `# >>> csub claude shim >>>` and `# <<< csub claude shim <<<` in both shell files and restore `~/.t3/userdata/settings.json.before-csub`.

### Add your accounts

```sh
# Keep the account already signed in to ~/.claude as it is (its MCP sign-ins and approvals stay)
csub add personal --dir ~/.claude --no-login

# Another Claude subscription: its own folder, official sign-in in the browser
csub add work --copy-mcp

# ChatGPT (Codex): your current ~/.codex login, then another plan
csub add main --chatgpt --dir ~/.codex --no-login
csub add team --chatgpt

# Antigravity (agy): the Google account agy is signed in as now, then another one
csub add google --antigravity --no-login
csub add lab --antigravity
```

`csub add`:

1. Creates the account's folder and links the shared files (see above).
2. Wires `statusLine`, chaining any status line you already have.
3. With `--copy-mcp`, copies MCP server definitions without their env, headers or tokens.
4. Starts the official sign-in in that folder.

Then:

```sh
csub status            # every account, its limits and which one new sessions use
csub switch work       # new claude sessions use work
csub switch --best     # or let csub pick
```

### What a switch changes, and what it does not

- **New sessions and `claude --resume`** start on the selected account. In a pinned project, they start on the pinned account, or on the account the rules moved the project to while the pinned one is out.
- **A running session keeps the account it started with** until it is restarted. The launcher notes each session it starts, so S8 and `csub status` can say how many are still running on which account.
- An explicit `CLAUDE_CONFIG_DIR` (or `CODEX_HOME`) always wins.

### Antigravity: one sign-in at a time

The Antigravity CLI keeps one sign-in for the whole Mac (in the Keychain) and has no setting for another folder, so an Antigravity account cannot sit signed in in a folder of its own. S8 works with that instead of around it:

- **The selected account is the one `agy` is signed in as.** S8 asks the official `agy login --status` every five minutes (every minute while the panel is open) and marks that account. When `agy` is signed in as a Google account none of yours use, S8 says so and offers to add it.
- **Switching signs `agy` in again.** Clicking an account (or `csub switch <name>`) opens Terminal, runs the official `agy logout` and `agy login`, and you pick the account's Google account in the browser. Every `agy` session, editor integration and the remote-control daemon use the new account afterwards: while any of them runs, csub asks before it signs out. Picking another Google account by mistake is caught, and S8 follows whichever account `agy` ends up signed in as.
- **Quota per model group.** `agy usage --json` reports the signed-in account only, per model group (Gemini, Claude and GPT, …), each with a 5-hour and a weekly limit on Pro, or a weekly one on the free plan. S8 shows the Gemini group's as the account's 5-hour and weekly windows and the other groups' as model limits, and keeps each account's last reading from while it was signed in. A Google Cloud project has no quota to show.
- **Never automatic.** No rule moves `agy` to another account, `csub best` never proposes one, and no project can be pinned to one: switching needs your browser, and Google warns that moving between accounts to get around quota limits can flag them. Reset reminders and handoffs (to the signed-in account, with the note as `agy`'s first prompt) work as for the other tools.

### Turning it off

**Quit S8** (at the bottom of the Rules tab) turns everything off at once, and `csub off` does the same from a terminal:

- New `claude` and `codex` sessions start with their own default folders (`~/.claude`, `~/.codex`), as before S8, whatever account is selected or pinned.
- No rule runs, and the status line shows your own command again, or nothing.
- Nothing is removed. Opening S8 again, or `csub on`, restores your selection, pins and rules. Running sessions keep the account they started with.

---

## The menu bar app

The menu bar shows the selected account's share left as a ring, with one ring per tool when you have both Claude and ChatGPT accounts. Clicking it opens one glass panel with four tabs.

**Accounts**

- The **Claude / ChatGPT / Antigravity** switch at the top picks whose accounts the page shows; each tool keeps its own selected account. On the Antigravity page the selection is the account `agy` is signed in as, and clicking another signs `agy` in again (see [Antigravity](#antigravity-one-sign-in-at-a-time)).
- **Use for new sessions** lists the accounts. The bright capsule is the selection; click a row to see its limits without switching, or its circle to switch. Each row shows the e-mail, how much is left, a **Best next** badge and how many sessions run on it. **Edit** removes an account; its folder and sign-in stay on disk.
- **Limits** shows every window as what is left: a bar, when it resets ("Resets Fri 13:00 · in 2d 11h") and how old the reading is. Weekly and model limits carry a verdict from the week's pace. The mark on a bar is even pace; a bar ending left of it runs out before the reset. A window that was never reported is shown as unknown, not as full.
- **This week** is a burn-down of the weekly or a model limit: even pace as a dashed diagonal, now as a dot, where the pace leads in the corner, and the 5-hour peaks below it. Readings are kept per account for two weeks in `~/.config/csub/history/`, and nothing is fetched for them.
- A login that stopped working shows as signed out, with **Sign In** for that account's own folder.

**Rules**: which account is used, and what happens when it runs out.

- **Projects**: pin a folder to an account. New sessions in that folder, or in any git worktree of it, use the pinned account whatever is selected.
- When a pinned account runs out, the same rules apply to its projects: they use the best account or the next one in your order, and "ask before switching" asks first. The selected account is not changed. The project returns to its pinned account once that has quota again, and its row says which account it uses meanwhile. If only Fable runs out there, only the project's Fable sessions move.
- **Counts as out at**: 95 % used by default, on the 5-hour, weekly or a model limit.
- **Then**: **ask before switching** (the default: a notification names the best account, with a **Switch** button), **switch to the best account** (soonest weekly reset first) or **switch in my order** (drag the rows).
- **Switch back after the reset**, **Notify me**, and **Remind me before resets** (an hour before a weekly or model limit resets, and before a 5-hour limit that ran out resets).
- When only Fable runs out, only Fable sessions move, always to the first account in your order that has Fable left (in every mode); other models stay on the selected one. A route the rules made moves back up the order once an earlier account has Fable again.
- A signed-out account counts like one that ran out: the rules move new sessions off it and never switch into one.
- After "every account is out", S8 asks again as soon as one account has quota.
- Claude rules run after every Claude Code turn (in `csub statusline`), so they also work before S8 has started, or with the CLI alone. ChatGPT rules run while S8 is open, or on `csub rules check`. Quitting S8 turns the rules off with everything else.
- Antigravity accounts are never switched by a rule (see [Antigravity](#antigravity-one-sign-in-at-a-time)); their reset reminders still come.

**Agents**: the Claude Code and Codex sessions of the last seven days.

- **Running** and **Finished** rows show the tool, the title, the project, the account and when. A running row whose account is out says so, and its button turns lime.
- **Hand off…** picks the receiving account or tool and how the note is made:
  - **Written by the session.** The session writes its own note, headless and without tools. Claude Code forks the session and saves nothing.
  - **Built from the transcript.** The note is built without a model: the goal, where things stand, files touched, open todos and the last turns. Secrets are redacted.
- **Save the code to a handoff branch** commits the working tree (untracked files included) to `handoff/<time>-<folder>` through a temporary index. Your files, index and `HEAD` stay as they are, and nothing is pushed.
- The receiving tool opens in Terminal in the same folder, with the note as its first prompt. Inside a session, the `/handoff` skill does the same.

**MCP**: every MCP server with a chip per account: signed in, needs a sign-in, or not added.

- **Sign In** opens Terminal running the official `claude mcp login <server>` for that account.
- **Add** copies a server to an account with `claude mcp add-json`, without its env, headers or sign-in.
- S8 never reads or copies the sign-ins themselves.

---

## How `best` chooses

1. A window whose reset time has passed counts as `0 %` used.
2. Accounts at or over the threshold (95 % on the 5-hour, weekly or a model window) are left out. An account whose 5-hour window has no reading yet ranks after fully read accounts and is only suggested, never switched to on its own. A plan with weekly limits only has no 5-hour window: Claude Code lists every limit the account has, so such an account counts as fully read.
3. Of the rest, it picks the soonest **weekly** reset first (use the quota that expires first), then the soonest **5-hour** reset, then the most headroom.
4. If every account is out, `csub best` and `csub switch --best` exit with code `2` and say which account resets first.

## CLI reference

```sh
csub add <name> [--chatgpt | --antigravity] [--display-name <label>] [--dir <path>] [--email <email>] [--copy-mcp] [--no-login] [--set-active]
csub login <name> [--email <email>]          # sign in that account's own folder again (Antigravity: sign agy in as it)
csub status [--json] [--threshold <pct>]
csub best [--fable] [--chatgpt] [--json] [--threshold <pct>] [--exclude-active]
csub switch <name> [--fable] [--json]        # an Antigravity account: signs agy out and in again in the browser
csub switch --best [--fable] [--chatgpt] [--threshold <pct>] [--json]
csub switch --clear-fable
csub remove <name> [--purge]
csub setup                                   # connect Terminal (and T3 Code) so a switch applies
csub off | on                                # off: claude and codex start with their own defaults, as before csub
csub doctor [--json]
csub rules [--json] | csub rules set <threshold|on-out|switch-back|notify|remind|order> <value> | csub rules check
csub pin <account> [folder]                  # default: the git repository you are in
csub unpin [folder] [--claude | --chatgpt]
csub pins [--json]
csub history [account] [--json]              # this week per day, and where it is heading
csub agents [--all]                          # this week's Claude Code and Codex sessions
csub handoff [claude | codex | agy | <account>] [--session <id>] [--note session|transcript] [--no-snapshot] [--print] [--terminal]
csub handoff list | show <id> | resume <id> [--to <account>]
csub refresh [account ...]                   # ask Claude Code (official /usage) and agy (agy usage) for current usage
csub skills [--json]
csub mcp [--json] | csub mcp login <account> [server ...] | csub mcp add <server> --to <account>
csub statusline [--profile <id>] [--chain <cmd>]
csub shim [install | status | uninstall] [--json]
```

### Coding agents

```sh
csub status --json        # every subscription, its limits, switchingConnected, runningSessions
csub best --json          # exit 0 = an account has room, exit 2 = all are out
csub switch --best --json # switch new sessions to it
```

Then continue in a new `claude` session or with `claude --resume`. A ready-made skill is in [`skill/claude-sub-switcher/SKILL.md`](skill/claude-sub-switcher/SKILL.md), and `./scripts/install.sh` installs it.

### Local state (`~/.config/csub/`)

There are no secrets in here:

- `profiles.json`: account ids, names and folders.
- `active`, `active-dir`: the selected Claude account. The launcher reads `active-dir`.
- `active-codex(-dir)`: the selected ChatGPT account.
- `active-antigravity(-dir)`: the Antigravity account `agy` is signed in as, as S8 last saw it.
- `antigravity-accounts.json`: who `agy login --status` named, and each Antigravity account's Google e-mail and plan.
- `active-fable(-dir)`: optional, the account for Fable sessions while the selected one is out of Fable.
- `usage.json`: the last readings per account.
- `history/`: every reading, kept for two weeks.
- `sessions/<pid>`: one note per running session, saying which account it started on.
- `rules.json`, `rule-state.json`: the rules, and what they did last.
- `off`: present while csub is off.
- `pins`, `pins-codex`: pinned project folders.
- `pin-routes`, `pin-routes-codex`: the account a pinned project uses while its own is out, written by the rules.
- `codex-accounts.json`: the e-mail and plan the official Codex app server reported.
- `mcp-logins.json`: server names and times only.
- `handoffs/`: handoff notes, stored with mode `0600`.

---

## Development

```sh
swift build
swift test
./scripts/build-app.sh      # dist/S8.app
```

The app owns its `NSStatusItem` and a transparent, borderless panel (`StatusBarController.swift`) instead of SwiftUI's `MenuBarExtra`, so the glass shape can show the desktop behind it with 30 pt corners.

System glass does not draw offscreen, so check the look on the real thing with a fixture home of made-up accounts:

```sh
python3 scripts/make-fixture-home.py /tmp/csub-fixture connected 1
python3 scripts/capture-popover.py "$(swift build --show-bin-path)/S8" /tmp/popover.png \
  CSUB_HOME=/tmp/csub-fixture CSUB_APPEARANCE=dark
```

`CSUB_HOME` points the app and the CLI at another home folder, so a fixture never touches your real accounts. `capture-popover.py` opens the panel through Accessibility, can press its controls (`--press=-3` opens the Rules tab) and captures the screen around it.

## Contributing & Security

See [CONTRIBUTING.md](CONTRIBUTING.md) for development guidelines and [SECURITY.md](SECURITY.md) for the security model and how to report vulnerabilities privately.

## License

[MIT](LICENSE)

S8 is an independent project, not affiliated with or endorsed by Anthropic, OpenAI or Google. Claude, Claude Code, ChatGPT, Codex, Gemini and Antigravity are trademarks of their respective owners. S8 shows the Claude and ChatGPT marks by reading them from the installed apps at run time and never ships them.
