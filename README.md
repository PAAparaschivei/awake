# Awake

[![CI](https://github.com/PAAparaschivei/awake/actions/workflows/ci.yml/badge.svg)](https://github.com/PAAparaschivei/awake/actions/workflows/ci.yml)

Awake is a macOS menu bar app that prevents idle system sleep. Turn a dial to set how long, type a duration, or keep the Mac awake until you turn it off. An `awake` command drives the same session from any shell. An optional closed-lid mode keeps a MacBook running on battery with the lid shut.

<a href="docs/awake.png"><img src="docs/awake-hero.png" alt="Awake menu bar popover: a dial showing 1 hour 45 minutes left of a timed session" width="510"></a>

Click the ring in the menu bar to open the dial. Awake starts inactive each time.

- **Turn the dial:** drag the ring of ticks to any duration up to four hours and release. Drag back to zero to turn off.
- **Type a time:** with the popover open, type `90m`, `1h30`, `2:15` or a bare number of minutes and press Return, up to 24 hours. **Custom** and a click on the centre do the same. The dial previews what you type.
- **1h, 2h, 3h or 4h:** click an hour on the face.
- **Keep awake:** run with no limit until you turn it off.
- **+15m and +1h:** add time to a running timed session.

The centre shows the time left and when the session ends. Past four hours the face rescales to twelve hours, then to a day. The menu bar ring gains a centre during a session and its arc shortens as a timer runs down.

The Mac can still dim or lock its display. Awake uses the built-in `caffeinate` utility and needs no network access. Unless you turn on closed-lid mode, lid closure and manual sleep follow macOS's normal behavior and Awake needs no administrator privileges.

## Command line

`awake` drives the running app, so the menu bar and the command always agree. It ships inside the app at `Contents/Helpers/awake`.

| Command | Effect |
|---|---|
| `awake` | On or off, time left, end time, closed-lid state and battery |
| `awake on` | Keep awake with no limit |
| `awake 1h` | Keep awake for a duration: `90m`, `1h30m`, `2:15`, `45` (minutes), up to `24h` |
| `awake +1h` | Add time to the running session; starts one when off |
| `awake off` | End the session |
| `awake sleep` | End the session and put the Mac to sleep now |

Commands that start a session open Awake when it is not running. The command and the app talk over a UNIX socket in `~/Library/Application Support/Awake` that only your user can open. There is no network listener. Closed-lid mode cannot be started from the command, because its administrator prompt has to be approved on the Mac.

## Closed-lid mode

Turn on **Stay awake with the lid closed**, start a session, approve the macOS administrator prompt and wait for **Closed-lid mode active** before closing the lid. It is meant for battery use without an external display.

A bundled helper, `AwakeLidGuard`, runs as root for that one session and turns on macOS's system-wide `SleepDisabled` setting with `pmset disablesleep`. While it is on, manual sleep is blocked too. Turning off, timer expiry and Quit restore normal sleep and end the helper. The helper also restores sleep if Awake crashes, disconnects or misses its 10-second heartbeat, at **15% battery** on battery power and when the Mac gets seriously hot.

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

The script builds and ad-hoc signs an app for this Mac. You can move it to Applications after quitting it. To use the command, link it onto your `PATH` from wherever the app lives:

```sh
ln -sf "$PWD/dist/Awake.app/Contents/Helpers/awake" /usr/local/bin/awake
```

To uninstall, quit Awake and remove the app and the link.

## Development

Run `swift test --disable-sandbox` on macOS. The tests exercise indefinite and timed sessions, extending, timer expiry, unexpected process exit, command parsing, the control socket and the closed-lid helper's lease, cutoffs, launch and lifetime.

Check a packaged build after quitting any running Awake:

```sh
./scripts/package-app.sh
python3 scripts/verify-installed.py
# Closed-lid helper with simulated power changes, no administrator prompt.
python3 scripts/verify-installed.py --closed-lid --dry-run
# Real setting changes. Approve each of the three administrator prompts.
python3 scripts/verify-installed.py --closed-lid
```

The popover can be driven and photographed from a development build without screen recording permission. `--keys` types into the real window (`~` is Return, `!` is Escape) and `--snapshot` saves the popover's own view; `--render-previews <directory>` draws every state to PNG files:

```sh
"$(swift build --show-bin-path --disable-sandbox)/Awake" --show-popover --test-appearance dark \
  --preview off --keys "90~" --snapshot /tmp/awake-typed.png
```

The closed-lid checks fail if Awake's `osascript` launcher is still running 5 seconds after its helper starts, if a steady closed-lid session shows a launcher or a busy helper, or if a helper outlives closed-lid mode. They print the `top` power sample they used. Add `--physical-lid` to also check 20 seconds of real lid closure on battery.

Awake owns one `caffeinate` process and releases its own assertion when you stop or quit the app. The child also watches Awake's process ID, so a force quit releases the assertion.

For bugs, include your macOS version, build version and steps to reproduce in a GitHub issue.

[Apache License 2.0](LICENSE).
