# PROLED Guard

A macOS menu bar app that protects a MacBook's built-in OLED display from burn-in while the laptop is docked. It covers only the built-in display, either with pure black (OLED pixels switch off) or with a screen saver, and leaves external monitors alone.

## What it does

- Activates after a set time with no mouse or keyboard activity on the built-in display; work on external monitors doesn't count.
- Wakes when you move the mouse onto the built-in display, click it, or type into a window on it.
- Blank mode or screen saver mode (a built-in drifting clock, or any installed `.saver` module).
- Optional: only when an external display is connected, open at login.
- `--blank-now` and `--saver-now` launch arguments for scripting.

macOS's own screen savers always run on every display, so the app hosts savers in its own overlay window instead.

## Build

Needs the Xcode Command Line Tools.

```bash
./build.sh
```

This produces `PROLED Guard.app` next to the script.

## License

Licensed under either of

- MIT license ([LICENSE-MIT](LICENSE-MIT))
- Apache License, Version 2.0 ([LICENSE-APACHE](LICENSE-APACHE))

at your option.
