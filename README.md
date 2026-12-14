# Snowfall

Snow for your Mac desktop that behaves like a real material. It falls behind the window you're working in, and drifts up on window tops, the Dock and the bottom of the screen.

- **Plough it:** push the cursor slowly through a drift to bank it up, or flick to throw powder.
- **Shake it off:** shake a window to start an avalanche. Gentle drags keep their snow; closing a window drops it.
- **Let it age:** fresh snow is fluffy and flies up as powder. Over a few minutes it sinks and packs down, then breaks into slabs that snap, tumble and burst.
- **Watch the wind:** gusts scour drifts, pile snow up downwind and bank it against the Dock.
- **Menu bar controls:** pause snowfall, melt, amount, wind and depth.

Clicks pass straight through, and it needs no permissions: it reads where windows are, never what's in them. On battery it halves the snow and frame rate.

## Build

Needs an Apple silicon Mac with macOS 14 or later and Xcode's Command Line Tools (`xcode-select --install`).

```bash
./build.sh
open Snowfall.app
```

Run the offscreen checks, which also save preview pictures to a folder:

```bash
mkdir -p /tmp/snowfall && Snowfall.app/Contents/MacOS/Snowfall --selftest /tmp/snowfall
```

## Good to know

- Windows touching the menu bar have no room for snow on top, so a thin lip hangs over their top edge instead.
- The Dock's shape comes from a private macOS function (`CoreDockGetRect`), so a future macOS update could break that part.

## Code

| File | What it does |
| --- | --- |
| `Sources/Sim.swift` | Flakes, drifts, ploughing and avalanches |
| `Sources/Renderer.swift` | Metal drawing and shaders |
| `Sources/Tracker.swift` | Window and Dock positions |
| `Sources/App.swift` | Overlay windows and menu |
| `Sources/SelfTest.swift` | Offscreen checks |
