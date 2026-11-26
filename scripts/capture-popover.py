#!/usr/bin/env python3
"""capture-popover.py <S8 binary> <out.png> [KEY=VALUE ...] [--press=<n> | --press=switch:<n> ...] [--scroll=<dy>]

Runs the menu bar app, opens its popover through Accessibility, optionally presses
its controls by their place in the Accessibility order (see the comment in the loop), captures the screen around it and quits the app. The terminal needs the Accessibility and
Screen Recording permissions. Use CSUB_HOME=<fixture home> (scripts/make-fixture-home.py) and
CSUB_APPEARANCE=light|dark for repeatable states."""
import os, subprocess, sys, time
binary, out = sys.argv[1], sys.argv[2]
press = [a.split("=", 1)[1] for a in sys.argv[3:] if a.startswith("--press=")]
scroll = [int(a.split("=", 1)[1]) for a in sys.argv[3:] if a.startswith("--scroll=")]
env = dict(os.environ, **dict(a.split("=", 1) for a in sys.argv[3:] if not a.startswith("--")))
# The process is named after the binary: S8 in the app bundle and from swift build.
PROCESS = os.path.basename(binary)
subprocess.run(["pkill", "-x", PROCESS]); time.sleep(1.0)
proc = subprocess.Popen([binary], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
time.sleep(2.5)
def osa(s):
    return subprocess.run(["osascript", "-e", s], capture_output=True, text=True)
geom = f'''tell application "System Events" to tell process "{PROCESS}"
  if (count of windows) is 0 then return ""
  set p to position of window 1
  set s to size of window 1
  return ((item 1 of p) as text) & " " & ((item 2 of p) as text) & " " & ((item 1 of s) as text) & " " & ((item 2 of s) as text)
end tell'''
try:
    vals = []
    for attempt in range(3):
        osa(f'tell application "System Events" to tell process "{PROCESS}" to click menu bar item 1 of last menu bar')
        time.sleep(1.6)
        vals = osa(geom).stdout.split()
        if len(vals) == 4: break
    print("window:", " ".join(vals) or "none")
    if len(vals) == 4:
        for title in press:
            # SwiftUI does not expose the labels here, so controls are picked by their place in
            # the Accessibility order: buttons as `--press=<n>` (negative counts from the end, so
            # -4..-1 are the four tabs), switches as `--press=switch:<n>`.
            role, _, number = title.rpartition(":")
            role = "AXCheckBox" if role == "switch" else "AXButton"
            r = osa(f'''tell application "System Events" to tell process "{PROCESS}"
  set found to {{}}
  set els to entire contents of window 1
  repeat with e in els
    try
      if role of e is "{role}" then set end of found to e
    end try
  end repeat
  set k to {int(number)}
  if k < 0 then set k to (count of found) + k + 1
  if k < 1 or k > (count of found) then return "only " & (count of found)
  click item k of found
  return "ok"
end tell''')
            print("press", title, (r.stdout.strip() or r.stderr.strip())[:160])
            time.sleep(1.2)
        vals = osa(geom).stdout.split() or vals
        x, y, w, h = [int(v) for v in vals]
        for dy in scroll:
            # Scrolls the page by dy points with the pointer over the panel (negative: down).
            # Needs a helper that posts scroll events: CSUB_SCROLL_TOOL=<path to binary> (x y dy).
            subprocess.run([os.environ["CSUB_SCROLL_TOOL"], str(x + w // 2), str(y + h // 2), str(dy)])
            time.sleep(0.8)
        subprocess.run(["screencapture", "-x", "-R", f"{x-70},{y-34},{w+140},{h+80}", out])
        osa(f'tell application "System Events" to tell process "{PROCESS}" to click menu bar item 1 of last menu bar')
finally:
    time.sleep(0.4); proc.terminate()
