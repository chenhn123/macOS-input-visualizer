# macOS Input Visualizer

Mouse, pen and trackpad-touch event demo (AppKit + Core Graphics).
Port of Win32InputVisualizer.

## Build and run

    xcode-select --install     # once, for the Swift compiler
    make
    ./input-visualizer [--fullscreen] [--no-hud] [--version]

The version (`appVersion` at the top of `main.swift`) is shown in the
window title and the HUD header.

## Keys

F (or Ctrl+Cmd+F) full screen, H / Tab HUD, P sample points, G grid,
T labels, Cmd+Z undo, C / Delete clear.

## What each source means on macOS

- **Mouse**: left, right, middle and extra buttons, hover, scroll.
- **Pen**: tablet events from Wacom-style tablets and Apple Pencil via
  Sidecar: pressure, tilt, hover, barrel button, eraser end.
- **Touch**: macOS has no touchscreen support. Touch here means
  *trackpad* fingers (Magic Trackpad or built-in), mapped over the whole
  window. Use it to see multi-finger tracking, not to test a touchscreen.

## Differences from the other ports

- No contact size or orientation, and no coalesced history samples.
- No edge-gesture switch and no all-monitors mode.
- Pen tilt degrees are approximate (AppKit reports -1..1).
