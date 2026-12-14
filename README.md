# Fresh

A small menu bar app for macOS that shows how much memory, CPU, GPU and disk your Mac is using, which apps are using it, and lets you force stop the ones you don't need.

## Features

- **Menu bar readout.** Memory, CPU and GPU use at a glance, and optionally disk. Choose which figures to show, with or without icons, whether memory is a percentage, a size, or both, and whether disk is the percentage used or the space free.
- **Quick look.** Click the menu bar item for disk, memory, CPU and GPU tiles (choose which in Settings), the top memory users, and a shortcut to the full monitor.
- **Quick List.** Pin the apps and folders you use most to the menu bar dropdown (Settings ▸ Quick List). Click one to open it, quit a running app from its row, or right-click to show it in Finder, take it off the list, or move it to the Trash. Settings can also quit every running app on the list at once, or move every folder on the list to the Trash at once. Moving to the Trash always asks first, quits an app before trashing it, never force-quits, and refuses macOS's own folders, your home folder and its standard folders, and Fresh itself.
- **Full monitor window** with six tabs:
  - **Memory:** used, app, wired, compressed, cached and swap, measured the same way as Activity Monitor, plus macOS's own memory pressure level.
  - **CPU:** total, user and system load, per-core use (performance and efficiency cores shown separately), load averages and uptime.
  - **GPU:** overall, renderer and tiler use, and GPU memory.
  - **Disk:** used, available, purgeable and free space on the startup disk (in the same units as Finder), data read and written per second, operations per second, and other mounted volumes.
  - **Clean:** finds caches that take up disk space and removes the ones you choose (see [Cache cleaner](#cache-cleaner)).
  - **Alerts:** an IP watch and your own reminders. The IP watch checks every few minutes which country an IP is in, from this Mac or from another machine over SSH (such as a VM behind a VPN), and alerts when it leaves the expected country, when the check fails, and when it's back. Reminders go off once, daily, on chosen weekdays, or every few minutes. Every alert has its own text, macOS sound and repeat count, and a Test button. Alerts only go off while Fresh is running.

    When the last check says the IP is outside the expected country or couldn't be checked, a **Restart VPN** button appears in the header. It runs `sudo -n systemctl restart <VPN service>` on the SSH host, waits 12 seconds, then checks again. Because it can't type a password, the host must allow that one command without one, for example in `/etc/sudoers.d/fresh-vpn-restart`:

    ```
    youruser ALL=(root) NOPASSWD: /usr/bin/systemctl restart wg-quick@us-sea
    ```

    Scheduled jobs, also on the Alerts tab: a job is a script, a schedule and a notification rule. Exit code 0 means success, 2 means it needs you, and anything else means it failed. If the script prints a line starting with `notify:`, the rest of that line becomes the notification text. Notify rules: problems only, every run (a problem or any `notify:` line, never a silent success), or only when the script prints a `notify:` line. Jobs start only while Fresh is open. Fresh adds /opt/homebrew/bin and /usr/local/bin to PATH. Jobs get Fresh's own environment, not variables set in ~/.zshrc. When the timeout hits, Fresh stops the script and everything it started.
- **History graphs** on the Memory, CPU, GPU and Disk tabs, over the last minute, 10 minutes or hour. Hover to see the values at any moment.
- **Process list** with name, PID, user, parent, memory, CPU %, GPU %, disk traffic (bytes read and written per second) and threads. Sort by any column and search by name. By default, helper processes are grouped under the app they belong to, so an app's total includes all its helpers.
- **Force Stop.** Ends an app with all its helpers, or any single process. Fresh asks politely first (SIGTERM), then forces it (SIGKILL) after 2 seconds. Stopping a process owned by another user or by the system asks for an administrator password. Fresh refuses to stop the kernel, `launchd` or itself, and warns before stopping processes that would end your session, such as `WindowServer`.
- **Seven colour themes.**
- **Light on resources:** about 1–2% CPU and under 50 MB of memory with the window open.

Fresh collects no data. It goes online only for the IP watch's lookup, and scheduled jobs run your own scripts with your permissions.

## Cache cleaner

Click **Analyze** on the Clean tab. Fresh lists the caches it finds, grouped by app, with their size on disk, and pre-selects the safe ones. Nothing is removed until you click **Clean Selected** and confirm, choosing either **Move to Trash** (undoable until you empty the Trash) or **Delete Permanently**.

It looks at:
- browser caches (Chrome, Firefox, Edge, Brave, Arc, Vivaldi, Chromium);
- app caches in `~/Library/Caches`, and the cache folders of Electron apps such as Slack, Notion, Linear and VS Code;
- developer caches: npm, Homebrew, uv, pip, CocoaPods, Cargo, Go, Yarn, Bun, Gradle, Xcode and more;
- logs in `~/Library/Logs`.

To keep your data safe:
- Only the **contents** of known cache folders are removed. The folders themselves stay, and apps rebuild what they need.
- App data that lives next to caches, such as IndexedDB, Local Storage, Cookies and service worker databases, is never touched.
- Caches of apps that are running are marked **In use** and skipped. Quit the app (there's a button) to clean it.
- Items that need a second thought, such as offline web data, npx packages or browser profiles used by test tools, are marked with a caution and not pre-selected.
- Fresh never follows symlinks out of a cache folder and never asks for an administrator password. It doesn't look inside `~/Library/Containers`, Mail, Messages or Safari, so it triggers no privacy prompts. Mac App Store apps keep their caches there, so they aren't covered.

## Install

1. Download the latest `Fresh-<version>.dmg` from [Releases](../../releases).
2. Open it and drag **Fresh** to **Applications**.
3. Open Fresh from Applications. It runs in the menu bar and has no Dock icon.

Requires macOS 14 Sonoma or later, on Apple Silicon or Intel. Releases are signed with a Developer ID and notarized by Apple.

> Without administrator rights, macOS doesn't let other apps read memory and thread counts for system processes, so Fresh shows `—` for those cells.

## Build from source

You need Swift 6 or later. The Xcode Command Line Tools are enough; Xcode itself is optional.

```sh
swift run Fresh          # run a debug build
scripts/test.sh          # run the tests
scripts/bundle.sh        # build Fresh.app (universal, release)
```

`bundle.sh` signs with your Developer ID Application certificate if one is in the keychain, and otherwise signs ad hoc for local use.

To redraw the app icon after changing `scripts/make-icon.swift`, run `swift scripts/make-icon.swift`.

## Release

One-time setup:

1. Create a **Developer ID Application** certificate at [developer.apple.com](https://developer.apple.com/account/resources/certificates/list) and install it in your login keychain.
2. Create an App Store Connect API key with the Developer role, then store it for `notarytool`:
   ```sh
   xcrun notarytool store-credentials fresh-notary \
     --key AuthKey_XXXXXXXXXX.p8 --key-id XXXXXXXXXX --issuer <issuer-uuid>
   ```

For each release:

1. Bump `CFBundleShortVersionString` and `CFBundleVersion` in `Resources/Info.plist`.
2. Run `scripts/release.sh`.

The script runs the tests, builds and signs the app, notarizes and staples it, then creates, signs, notarizes and staples `dist/Fresh-<version>.dmg`.

## Project layout

| Path | Contents |
|---|---|
| `Sources/MemoryCore` | Sampling, process control and cache cleaning, with no UI: system memory, processes, CPU, GPU, history, app grouping, force stop, cache discovery and safe deletion |
| `Sources/Fresh` | The SwiftUI and AppKit app: menu bar item, monitor window, graphs, Clean tab, settings and themes |
| `Tests/MemoryCoreTests` | Unit tests, written with Swift Testing |
| `scripts` | Build, test, release and icon scripts |

## Credits

The theme palettes are adapted from [awesome-design-md](https://github.com/VoltAgent/awesome-design-md), © 2026 VoltAgent, used under the MIT License.

## License

[MIT](LICENSE) © 2026 devfoundry
