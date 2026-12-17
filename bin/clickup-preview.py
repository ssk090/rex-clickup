#!/usr/bin/env python3
"""The ticket panel of the ClickUp board. Prints one frame.

While a ticket loads, its title and values are gibberish that keeps changing.
When the data arrives they resolve from left to right, like Magic UI's
HyperText. The board asks fzf to draw again every 80 ms (see clickup-board).
Usage: clickup-preview.py ID CACHE_DIR COLUMNS BOARD_SCRIPT
"""
import json, os, random, subprocess, sys, textwrap

id_, cache, cols, board = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]
G, HI, D, R, B = "\033[32m", "\033[1;92m", "\033[2m", "\033[0m", "\033[1m"
CHARS = "abcdefghijklmnopqrstuvwxyz0123456789#%&@$*+=?"
STEPS = 10  # frames the reveal takes

data_file = os.path.join(cache, id_ + ".json")
r_file = os.path.join(cache, id_ + ".r")
anim = os.path.exists(os.path.join(cache, id_ + ".anim"))

task = None
if os.path.exists(data_file):
    try:
        task = json.load(open(data_file))
    except ValueError:
        task = None
elif not os.path.exists(os.path.join(cache, id_ + ".lock")):
    subprocess.Popen([board, "--fetch", id_], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                     stderr=subprocess.DEVNULL, start_new_session=True)

# How much of the text is real: none while loading, then more each frame.
progress = 0.0
if task is not None:
    progress = 1.0
    if anim:
        try:
            n = int(open(r_file).read())
        except (OSError, ValueError):
            n = 0
        progress = min(1.0, n / STEPS)
        if n < STEPS:
            open(r_file, "w").write(str(n + 1))


def mix(text):
    k = int(len(text) * progress)
    out = []
    for i, c in enumerate(text):
        out.append(c if c == " " or i < k else G + random.choice(CHARS) + R)
    return "".join(out)


def noise(n):
    return mix("".join(random.choice(CHARS) for _ in range(n)))


def field(label, value, n):
    return f"{D}{label:<10}{R}{mix(value) if task else noise(n)}"


if task:
    title = f"{task['id']}  {task['title']}"
    status, prio = task["state"], task["priority"] or "none"
    who, lst = task["assignees"] or "unassigned", task["list_name"]
    upd, url = task["updated"], task["url"]
    body = []
    for para in (task.get("description") or "").splitlines():
        body += textwrap.wrap(para, max(20, cols - 6)) or [""]
else:
    title = "x" * 40
    status, prio, who, lst, upd, url = "x" * 12, "x" * 6, "x" * 14, "x" * 16, "x" * 10, "x" * 36
    body = ["x" * random.randint(24, max(25, cols - 8)) for _ in range(7)]

print(B + mix(title) + R if task else B + noise(40) + R)
print()
for label, value in (("status", status), ("priority", prio), ("assignee", who),
                     ("list", lst), ("updated", upd), ("link", url)):
    print(f"{D}{label:<10}{R}{mix(value)}")
print()
for line in body:
    print("  " + mix(line))
