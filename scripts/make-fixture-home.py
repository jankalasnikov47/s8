#!/usr/bin/env python3
"""make-fixture-home.py <dir> <connected|disconnected|empty> [pids...]

Builds a fake home directory with two invented accounts, for `CSUB_HOME=<dir>` (the app and
`csub` then read it instead of the real home). Live pids stand in for running sessions: the
first two count for `personal`, the rest for `work`."""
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
json.dump({"version": 1, "profiles": [
    {"id": "personal", "name": "personal", "configDir": main_dir, "createdAt": iso(now)},
    {"id": "work", "name": "work", "configDir": work_dir, "createdAt": iso(now)},
]}, open(f"{cfg}/profiles.json", "w"))
open(f"{cfg}/active", "w").write("work\n")
open(f"{cfg}/active-dir", "w").write(work_dir + "\n")
json.dump({"version": 1, "profiles": {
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
