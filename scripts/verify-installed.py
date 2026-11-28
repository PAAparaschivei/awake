#!/usr/bin/env python3
"""Verify a built Awake app's session actions and shutdown without touching other sessions.

Closed-lid runs also check process lifetimes and power: no Awake osascript may stay alive more
than 5 seconds after its helper starts, the helper must exit when closed-lid mode ends and a
steady closed-lid session must stay near idle. See docs/closed-lid.md.
"""
import argparse
import os
import re
import subprocess
import threading
import time
from pathlib import Path


def sleep_disabled():
    text = subprocess.check_output(["/usr/bin/pmset", "-g"], text=True)
    match = re.search(r"SleepDisabled\s+(\d+)", text)
    if match is None:
        raise RuntimeError("Could not read the live SleepDisabled setting")
    return match.group(1) == "1"


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:  # The real helper runs as root.
        return True


def wait_until(condition, seconds):
    deadline = time.monotonic() + seconds
    while not condition():
        if time.monotonic() >= deadline:
            return False
        time.sleep(0.1)
    return True


def awake_osascripts(app_pid):
    """osascript processes started by this Awake run."""
    found = []
    for row in subprocess.check_output(["/bin/ps", "-axo", "pid=,ppid=,comm="], text=True).splitlines():
        parts = row.split(None, 2)
        if len(parts) == 3 and int(parts[1]) == app_pid and parts[2].rsplit("/", 1)[-1] == "osascript":
            found.append(int(parts[0]))
    return found


def power_rows(pids):
    """CPU, idle wakeups and energy impact for the given PIDs over one 3-second top interval."""
    text = subprocess.run(
        ["/usr/bin/top", "-l", "2", "-s", "3", "-o", "power", "-stats", "pid,command,cpu,idlew,power"],
        capture_output=True, text=True, check=True,
    ).stdout
    rows, table = {}, False
    for line in text.rsplit("Processes:", 1)[-1].splitlines():
        parts = line.split()
        if parts[:1] == ["PID"]:
            table = True
        elif table and len(parts) >= 5 and parts[0].isdigit() and int(parts[0]) in pids:
            rows[int(parts[0])] = {"command": " ".join(parts[1:-3]), "cpu": float(parts[-3]),
                                   "idlew": parts[-2], "power": float(parts[-1])}
    return rows


parser = argparse.ArgumentParser()
parser.add_argument("--appearance", choices=["light", "dark"])
parser.add_argument("--capture-directory", type=Path)
parser.add_argument("--closed-lid", action="store_true")
parser.add_argument("--dry-run", action="store_true", help="Test helper IPC with simulated power changes")
parser.add_argument("--physical-lid", action="store_true")
parser.add_argument("--crash", action="store_true")
parser.add_argument("--app", type=Path, default=Path(__file__).resolve().parent.parent / "dist/Awake.app")
options = parser.parse_args()
print("MODE simulated power; no system sleep changes" if options.dry_run else "MODE installed macOS behavior", flush=True)
if options.capture_directory:
    options.capture_directory.mkdir(parents=True, exist_ok=True)
binary = options.app / "Contents/MacOS/Awake"
if subprocess.run(["/usr/bin/pgrep", "-x", "Awake"], capture_output=True, check=False).returncode == 0:
    raise SystemExit("Quit Awake before running installed verification.")

baseline = sleep_disabled()
if options.closed_lid and baseline and not options.dry_run:
    raise SystemExit("Another tool has already disabled sleep. Stop its override before this test.")
unrelated = subprocess.Popen(["/usr/bin/caffeinate", "-i", "-t", "360", "-w", str(os.getpid())])
app = None
try:
    arguments = [str(binary), "--show-popover", "--verify-installed", "--test-duration-seconds", "2"]
    if options.appearance:
        arguments += ["--test-appearance", options.appearance]
    if options.closed_lid:
        arguments += ["--verify-lid"]
    if options.dry_run:
        arguments += ["--test-lid-helper"]
    if options.physical_lid:
        arguments += ["--physical-lid-test"]
    if options.crash:
        arguments += ["--test-crash"]
    environment = dict(os.environ)
    if options.capture_directory:
        environment["AWAKE_CAPTURE_DIR"] = str(options.capture_directory.resolve())
    app = subprocess.Popen(
        arguments,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=environment,
    )
    # A real closed-lid run asks for administrator approval three times (expiry, Off and Quit).
    timeout = threading.Timer(480 if options.closed_lid else 20, app.terminate)
    timeout.start()
    lines = []
    failures = []
    guard_pids = []
    try:
        for line in app.stdout:
            print(line, end="", flush=True)
            lines.append(line)
            if line.startswith("LID_GUARD "):
                helper = int(line.split()[1])
                guard_pids.append(helper)
                lingering = set(awake_osascripts(app.pid))
                if wait_until(lambda lingering=lingering: not lingering & set(awake_osascripts(app.pid)), 5):
                    print(f"PASS No Awake osascript remains 5 seconds after helper {helper} started", flush=True)
                else:
                    failures.append(f"osascript {sorted(lingering)} stayed alive more than 5 seconds after helper {helper} started")
            elif line.startswith("LID_STEADY") and guard_pids:
                helper = guard_pids[-1]
                wrappers = awake_osascripts(app.pid)
                rows = power_rows({app.pid, helper, *wrappers})
                for pid, row in sorted(rows.items()):
                    print(f"POWER pid={pid} command={row['command']} cpu={row['cpu']} idlew={row['idlew']} power={row['power']}", flush=True)
                if wrappers:
                    failures.append(f"osascript {wrappers} is running during a steady closed-lid session")
                elif helper not in rows or rows[helper]["cpu"] > 2.0:
                    failures.append(f"Closed-lid helper {helper} is not near idle: {rows.get(helper)}")
                else:
                    print("PASS Steady closed-lid session has no osascript and an idle helper", flush=True)
            elif line.startswith("LID_OFF "):
                helper = int(line.split()[1])
                if wait_until(lambda helper=helper: not alive(helper) and sleep_disabled() == baseline, 3):
                    print(f"PASS Helper {helper} exited with closed-lid mode", flush=True)
                else:
                    failures.append(f"Helper {helper} outlived closed-lid mode or sleep was not restored")
        app.wait(timeout=5)
    finally:
        timeout.cancel()
    output = "".join(lines)
    errors = app.stderr.read()
    if app.returncode != (-9 if options.crash else 0) or "FAIL " in output or failures:
        raise RuntimeError(f"Installed app verification failed ({app.returncode}): {failures} {errors}")
    quit_pids = [int(line.split()[1]) for line in output.splitlines() if line.startswith("QUIT_CHILD ")]
    assert len(quit_pids) == 1, "Quit lifecycle was not exercised"
    for _ in range(60):
        if not any(alive(pid) for pid in quit_pids + guard_pids) and sleep_disabled() == baseline:
            break
        time.sleep(0.1)
    assert not alive(quit_pids[0]), "Quit left its caffeinate process alive"
    print("PASS Quit stops the app's caffeinate process")
    if options.closed_lid:
        assert len(guard_pids) == 3 and not any(alive(pid) for pid in guard_pids), "A closed-lid helper was left behind"
        assert sleep_disabled() == baseline, "Normal sleep was not restored"
        print("PASS Helper exits and sleep setting is restored after app termination")
    assert unrelated.poll() is None, "An unrelated caffeinate process was stopped"
    print("PASS Unrelated caffeinate process remains running")
finally:
    if app is not None and app.poll() is None:
        app.terminate()
        app.wait(timeout=5)
    if unrelated.poll() is None:
        unrelated.terminate()
        unrelated.wait(timeout=5)
