# Changelog

## 1.0.1 - 2026-12-14

### Fixed
- Touch circle and label stayed on screen after the finger was lifted.
  - Touch contacts are now matched with `isEqual` on the `NSTouch` identity
    instead of a hash, and a new touch under a reused identity ends the old
    contact first, so no orphaned circle is left behind.
  - Contacts are dropped when the trackpad stops reporting them, when the
    cursor leaves the window, and when the window loses focus.
  - Contacts that have been silent for 1.5 s are dropped when mouse, pen or
    scroll input arrives.
- Pen stroke and marker stayed open when the pen left proximity mid-stroke.
- Pen stroke stayed open when a driver sent the pen-up without the tablet subtype.

## 1.0.0 - 2026-12-09

- Initial release: mouse, pen and trackpad-touch visualizer (AppKit and Core Graphics).
- Version shown in the window title and HUD; `--version` flag.
