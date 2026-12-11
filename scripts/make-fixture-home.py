#!/usr/bin/env python3
"""make-fixture-home.py <dir> <connected|disconnected|empty> [pids...]

Builds a fake home directory with invented accounts (two Claude, two Antigravity), for
`CSUB_HOME=<dir>` (the app and `csub` then read it instead of the real home, and never ask the
real agy). Live pids stand in for running sessions: the first two count for `personal`, the
rest for `work`."""
import json, os, shutil, sys, time
from datetime import datetime, timedelta, timezone

root, state, pids = sys.argv[1], sys.argv[2], sys.argv[3:]
shutil.rmtree(root, ignore_errors=True)
cfg = f"{root}/.config/csub"
os.makedirs(cfg)
if state == "empty":
    sys.exit(0)

now = datetime.now(timezone.utc)
iso = lambda d: d.strftime("%Y-%m-%dT%H:%M:%SZ")
main_dir, work_dir = f"{root}/.claude", f"{root}/.claude-profiles/work"
for d in (main_dir, work_dir):
    os.makedirs(d)
json.dump({"oauthAccount": {"emailAddress": "alex@example.com", "accountUuid": "a-1"}}, open(f"{root}/.claude.json", "w"))
json.dump({"oauthAccount": {"emailAddress": "alex@studio.example", "accountUuid": "b-2"}}, open(f"{work_dir}/.claude.json", "w"))
gemini_dir = f"{root}/.gemini"
os.makedirs(gemini_dir)
json.dump({"version": 1, "profiles": [
    {"id": "personal", "name": "personal", "configDir": main_dir, "createdAt": iso(now)},
    {"id": "work", "name": "work", "configDir": work_dir, "createdAt": iso(now)},
    # Antigravity (agy): one sign-in for the Mac, so both accounts are agy's one folder.
    {"id": "google", "name": "google", "configDir": gemini_dir, "provider": "antigravity", "createdAt": iso(now)},
    {"id": "lab", "name": "lab", "configDir": gemini_dir, "provider": "antigravity", "createdAt": iso(now)},
]}, open(f"{cfg}/profiles.json", "w"))
open(f"{cfg}/active", "w").write("work\n")
open(f"{cfg}/active-dir", "w").write(work_dir + "\n")
# agy is signed in as `google` (what `agy login --status` said); `lab` was read two days ago.
open(f"{cfg}/active-antigravity", "w").write("google\n")
open(f"{cfg}/active-antigravity-dir", "w").write(gemini_dir + "\n")
json.dump({"isKnown": True, "signedInEmail": "alex@gmail.example", "signedInDetail": "Google AI Pro", "accounts": {
    "google": {"email": "alex@gmail.example", "plan": "Pro"},
    "lab": {"email": "alex.lab@gmail.example", "plan": "Ultra"},
}}, open(f"{cfg}/antigravity-accounts.json", "w"))
json.dump({"version": 1, "profiles": {
    "google": {"fiveHour": {"usedPercentage": 46, "resetsAt": iso(now + timedelta(hours=2, minutes=25))},
               "sevenDay": {"usedPercentage": 58, "resetsAt": iso(now + timedelta(days=3, hours=5))},
               "scopedLimits": [
                   {"name": "Claude and GPT · 5-hour", "usedPercentage": 90, "resetsAt": iso(now + timedelta(hours=1, minutes=5)), "windowMinutes": 300},
                   {"name": "Claude and GPT · weekly", "usedPercentage": 35, "resetsAt": iso(now + timedelta(days=3, hours=5))}],
               "isComplete": True, "windowsLabel": "Gemini", "updatedAt": iso(now)},
    "lab": {"fiveHour": {"usedPercentage": 8, "resetsAt": iso(now - timedelta(days=2))},
            "isComplete": True, "windowsLabel": "Gemini", "updatedAt": iso(now - timedelta(days=2, hours=1))},
    "personal": {"fiveHour": {"usedPercentage": 12, "resetsAt": iso(now + timedelta(hours=3, minutes=10))},
                 "sevenDay": {"usedPercentage": 81, "resetsAt": iso(now + timedelta(days=1, hours=4))},
                 "updatedAt": iso(now)},
    "work": {"fiveHour": {"usedPercentage": 38, "resetsAt": iso(now + timedelta(hours=1, minutes=42))},
             "sevenDay": {"usedPercentage": 33, "resetsAt": iso(now + timedelta(days=2, hours=21))},
             "scopedLimits": [{"name": "Fable", "usedPercentage": 64, "resetsAt": iso(now + timedelta(days=2, hours=21))}],
             "updatedAt": iso(now)},
}}, open(f"{cfg}/usage.json", "w"))

os.makedirs(f"{root}/.local/share/csub/bin")
shim = f"{root}/.local/share/csub/bin/claude"
open(shim, "w").write("#!/bin/sh\n# csub-claude-shim\n")
os.chmod(shim, 0o755)
block = '# >>> csub claude shim >>>\nexport PATH="$HOME/.local/share/csub/bin:$PATH"\n# <<< csub claude shim <<<\n'
open(f"{root}/.zprofile", "w").write(block)
open(f"{root}/.zshrc", "w").write(block if state == "connected" else "")
os.makedirs(f"{main_dir}/projects")
open(f"{main_dir}/settings.json", "w").write("{}")
for name in ("projects", "settings.json"):
    os.symlink(f"{main_dir}/{name}", f"{work_dir}/{name}")

# Skills, one plugin with skills and an MCP server, MCP servers per account, and Claude Code's
# needs-auth notes: personal still has three sign-ins to do and lacks figma.
def skill(folder, name, text):
    os.makedirs(folder, exist_ok=True)
    open(f"{folder}/SKILL.md", "w").write(f"---\nname: {name}\ndescription: {text}. Use when asked.\n---\n\nBody.\n")
for n, t in [("commit-helper", "Write commit messages in the house style"), ("release-notes", "Draft release notes from merged changes"), ("sub-switcher", "Switch subscriptions with csub at a limit")]:
    skill(f"{main_dir}/skills/{n}", n, t)
plugin_dir = f"{root}/plugin-cache/deploy-kit"
for n, t in [("deploy", "Deploy the project to the preview host"), ("env", "Manage environment variables"), ("logs", "Read runtime logs"), ("domains", "Connect a custom domain"), ("rollback", "Roll back to an earlier deploy")]:
    skill(f"{plugin_dir}/skills/{n}", n, t)
json.dump({"mcpServers": {"deploy": {"type": "http", "url": "https://mcp.deploy.example"}}}, open(f"{plugin_dir}/.mcp.json", "w"))
os.makedirs(f"{main_dir}/plugins", exist_ok=True)
json.dump({"version": 2, "plugins": {"deploy-kit@market": [{"scope": "user", "installPath": plugin_dir, "version": "1.0.0"}]}}, open(f"{main_dir}/plugins/installed_plugins.json", "w"))
os.remove(f"{main_dir}/settings.json")
json.dump({"enabledPlugins": {"deploy-kit@market": True}}, open(f"{main_dir}/settings.json", "w"))
http = lambda u: {"type": "http", "url": u}
servers = {"github": http("https://mcp.github.example"), "linear": http("https://mcp.linear.example"), "playwright": {"type": "stdio", "command": "npx", "args": ["playwright-mcp"]}}
for path, extra, connectors in [(f"{root}/.claude.json", {}, ["Gmail"]), (f"{work_dir}/.claude.json", {"figma": http("https://mcp.figma.example")}, ["Gmail", "Drive", "Linear", "Notion", "Calendar", "Slack"])]:
    data = json.load(open(path))
    data["mcpServers"] = {**servers, **extra}
    data["claudeAiMcpEverConnected"] = ["claude.ai " + c for c in connectors]
    json.dump(data, open(path, "w"))
ms = int(time.time() * 1000)
json.dump({k: {"timestamp": ms} for k in ["github", "linear", "plugin:deploy-kit:deploy"]}, open(f"{main_dir}/mcp-needs-auth-cache.json", "w"))

# Live pids stand in for running sessions: the first two on `personal`, the rest on `work`.
os.makedirs(f"{cfg}/sessions")
for i, pid in enumerate(pids):
    open(f"{cfg}/sessions/{pid}", "w").write(("personal" if i < 2 else "work") + "\n")
