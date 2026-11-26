---
name: handoff
description: Hand this session's work to another account or tool with csub (Codex, Claude Code, another subscription) - write the handoff note yourself, save the code to a handoff branch, and open the other tool in this folder with the note as its first prompt. Use for "/handoff", "$handoff", "hand off to codex", "continue this in Claude", "move this to my work account", "I'm at my limit, continue elsewhere".
---

# Handoff

The user wants another agent to take over this work. You know the work best, so you write the
note; csub adds the git state and the last turns, saves the code to a `handoff/<time>` branch
(their files and index stay as they are) and starts the other tool.

1. Write the note to a new file, for example `/tmp/csub-handoff-<something unique>.md`, with these
   sections in this order:

   ```
   ## Goal
   ## Where it stands
   ## Decisions
   ## Files touched
   ## Open todos
   ## How to continue
   ```

   Be concrete: file paths, commands, what is done and verified, what is not, and the decisions
   the user made. Leave out what the code already shows. At most 5,000 characters. No secrets.

2. Run, with the target the user named (`codex`, `claude`, or an account from `csub status`), or
   none for the best place:

   - In Claude Code: `csub handoff <target> --session "$CLAUDE_CODE_SESSION_ID" --note-file <file> --terminal`
   - In Codex: `csub handoff <target> --from codex --note-file <file> --terminal`

   `--terminal` opens the other tool in a new Terminal window in this folder.

3. Tell the user where it opened, the snapshot branch and the note path (all printed by the
   command). This session keeps its account; they can close it once the other tool has taken over.

If the command says no account has room or the target is unknown, show its message and ask which
account to use. Never pick a target the user did not ask for when they named one.
