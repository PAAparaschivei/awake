# Awake

[![CI](https://github.com/PAAparaschivei/awake/actions/workflows/ci.yml/badge.svg)](https://github.com/PAAparaschivei/awake/actions/workflows/ci.yml)

Awake is a macOS menu bar app that prevents idle system sleep. Turn it on while a long task runs or choose a timer from one to four hours. An optional closed-lid mode keeps a MacBook running on battery with the lid shut.

<a href="docs/awake.png"><img src="docs/awake-hero.png" alt="Awake menu bar popover with an indefinite session active" width="510"></a>

Click the moon in the menu bar to open the controls. Choose **On**, a duration or **Off**. The icon becomes a sun during a session. Awake starts inactive each time.

The Mac can still dim or lock its display. Awake uses the built-in `caffeinate` utility and needs no network access. Unless you turn on closed-lid mode, lid closure and manual sleep follow macOS's normal behavior and Awake needs no administrator privileges.

## Closed-lid mode

Check **Keep awake with lid closed**, start **On** or a timer, approve the macOS administrator prompt and wait for **Closed-lid mode active** before closing the lid. It is meant for battery use without an external display.

A bundled helper, `AwakeLidGuard`, runs as root for that one session and turns on macOS's system-wide `SleepDisabled` setting with `pmset disablesleep`. While it is on, manual sleep is blocked too. Off, timer expiry and Quit restore normal sleep and end the helper. The helper also restores sleep if Awake crashes, disconnects or misses its 10-second heartbeat, at **15% battery** on battery power and when the Mac gets seriously hot.

You approve the prompt each time closed-lid mode starts. Nothing privileged stays installed: no launch daemon, login item, sudoers rule or stored password. Replacing a running session with another timer keeps the same helper.

Limits:

- `pmset disablesleep` is undocumented and may change in a future macOS release. Awake reads the setting back after each change and reports a failure.
- Run one closed-lid tool at a time. Awake refuses to take over an override another tool already set.
- If the Mac loses power or the helper is force-killed while active, restore sleep with `sudo pmset -a disablesleep 0` and check that `pmset -g` shows `SleepDisabled 0`.
- Keep the running Mac on a ventilated surface.

See [closed-lid design](docs/closed-lid.md) for the permission boundary and cleanup rules.

## Build and run

Requires macOS 14 or later and Swift 6 from Xcode or the Xcode Command Line Tools.

```sh
git clone https://github.com/PAAparaschivei/awake.git
cd awake
./scripts/package-app.sh
open dist/Awake.app
```

The script builds and ad-hoc signs an app for this Mac. You can move it to Applications after quitting it. To uninstall, quit Awake and remove the app.

## Development

Run `swift test --disable-sandbox` on macOS. The tests exercise indefinite and timed sessions, timer expiry, unexpected process exit and the closed-lid helper's lease, cutoffs, launch and lifetime.

Check a packaged build after quitting any running Awake:

```sh
./scripts/package-app.sh
python3 scripts/verify-installed.py
# Closed-lid helper with simulated power changes, no administrator prompt.
python3 scripts/verify-installed.py --closed-lid --dry-run
# Real setting changes. Approve each of the three administrator prompts.
python3 scripts/verify-installed.py --closed-lid
```

The closed-lid checks fail if Awake's `osascript` launcher is still running 5 seconds after its helper starts, if a steady closed-lid session shows a launcher or a busy helper, or if a helper outlives closed-lid mode. They print the `top` power sample they used. Add `--physical-lid` to also check 20 seconds of real lid closure on battery.
 Awake owns one `caffeinate` process and releases its own assertion when you stop or quit the app. The child also watches Awake's process ID, so a force quit releases the assertion.

For bugs, include your macOS version, build version and steps to reproduce in a GitHub issue.

[Apache License 2.0](LICENSE).
