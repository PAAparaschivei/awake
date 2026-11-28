# Closed-lid design

**Closed-lid mode runs a privileged helper for one closed-lid session, with a renewable lease, so Awake can restore the system sleep setting even if its interface stops responding.**

## Permission and ownership

Awake asks for native administrator authorization through `osascript` to start its bundled `AwakeLidGuard`. It passes a private UNIX socket path and its own PID and UID. The helper checks the socket directory's owner and permissions and the peer's credentials before accepting messages. It understands only fixed start, stop, heartbeat and quit messages; messages cannot supply shell commands, executable paths or setting names.

The helper runs `/usr/bin/pmset -a disablesleep 1` and `0` with argument arrays and reads `IOPMrootDomain`'s `SleepDisabled` back after each change. A root-owned lock prevents two Awake helpers at once. The helper takes ownership only when the setting starts out off, so it never takes over another tool's override.

## Launch and lifetime

`do shell script` waits for its command's output to close and polls for a user cancel the whole time, at a steady CPU cost. Awake therefore starts the helper detached, with its standard streams on `/dev/null`, so `osascript` returns as soon as the helper has started. The script then waits 2 seconds before `osascript` exits: an immediate exit can leave macOS's root `authtrampoline` waiting forever as an idle process. Tests and `scripts/verify-installed.py` fail if the launcher outlives its helper's start by more than 5 seconds.

One helper serves one closed-lid session. Off, timer expiry, a battery or thermal cutoff, a failed start, unchecking the option and Quit all end it. It also exits if no session starts within 10 seconds of connecting. Starting closed-lid mode again asks for approval again. No launch daemon, login item, sudoers rule, stored password, kernel extension or entitlement is installed.

## Cleanup

The helper restores normal sleep on Off, expiry, socket loss, Awake's exit or death, shutdown signals, a missed 10-second heartbeat, battery at or below 15% while unplugged and a serious thermal state. Replacing a session with another timer renews the same lease without briefly re-enabling lid sleep. Awake's `caffeinate` child stays separately owned and unrelated processes stay untouched.

## Limits

The setting is undocumented and can change across macOS releases. A kernel failure, power loss or forced termination of the root helper is outside Awake's recovery guarantee; Awake reports when it cannot confirm restoration. To recover by hand, run `sudo /usr/bin/pmset -a disablesleep 0` and confirm `pmset -g` reports `SleepDisabled 0`.

## Source audit

Read-only inspection of Apple's public sources and the Xcode SDK established the mechanism. No downloaded code was executed or incorporated; Awake's implementation is original Swift with no third-party dependencies.

| Source | Inspected behavior |
|---|---|
| [PowerManagement pmset.m](https://github.com/apple-oss-distributions/PowerManagement/blob/main/pmset/pmset.m) | Parsing `disablesleep`, system-wide power settings and privileged changes |
| [XNU IOPMrootDomain.cpp](https://github.com/apple-oss-distributions/xnu/blob/main/iokit/Kernel/IOPMrootDomain.cpp) | `SleepDisabled` handling, lid state and restricted property writes |
| [PowerManagement PMAssertions.c](https://github.com/apple-oss-distributions/PowerManagement/blob/main/pmconfigd/PMAssertions.c) | Clamshell policy and entitlement checks for lid-specific assertions |

The lid-specific assertion property needs an Apple entitlement, and `caffeinate -i` does not provide it. Closed-lid mode therefore uses macOS's own privileged tool with explicit authorization and app-owned cleanup.
