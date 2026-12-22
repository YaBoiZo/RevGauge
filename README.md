<p align="center"><img src="icon-1024.png" width="128" alt="RevGauge icon"></p>

<h1 align="center">RevGauge</h1>

<p align="center">Car-style gauges for your Mac's menu bar. See what's slowing it down, and kill it in one click.</p>

<p align="center"><img src="docs/snapshot-dark.png" width="620" alt="RevGauge gauges in the menu bar"></p>

## What it does

- **Four tach gauges in the menu bar:** CPU, RAM, SSD, and network (download on the outer ring, upload on the inner one).
- **Redline:** when a gauge goes past your redline (90% by default), it turns red and glows.
- **Click a gauge to see what's eating it:** CPU, RAM or SSD opens a panel with the top apps, helpers grouped into their app.
- **Quit it right there:** hit ✕ to quit an app, or ⌥✕ to force quit. macOS system processes don't get an ✕.
- **Light:** native Swift and AppKit, no dependencies, one small binary.

<p align="center"><img src="docs/panel.png" width="330" alt="RAM panel showing the top apps by memory"></p>

Right-click a gauge (or click the network gauge) for the menu: redline level, a speed test, Activity Monitor, and launch at login.

## Install

Needs macOS 13 or later and the Xcode command line tools (`xcode-select --install`). No full Xcode needed.

```bash
git clone https://github.com/YaBoiZo/RevGauge.git
cd RevGauge
./build.sh
cp -R build/RevGauge.app /Applications/
open /Applications/RevGauge.app
```

The app is signed ad hoc on your own machine by `build.sh`, so there's no Gatekeeper prompt for the copy you build yourself.

## Files

| File | What it is |
|---|---|
| `main.swift` | Metrics, gauge drawing, menu bar item and menu |
| `Processes.swift` | Process sampling and the click-to-quit panel |
| `makeicon.swift` | Draws the app icon |
| `build.sh` | Builds `build/RevGauge.app` with `swiftc` |

## License

[MIT](LICENSE)
