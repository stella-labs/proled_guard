# PROLED Guard

A macOS menu bar app that protects a MacBook's built-in PROLED display from burn-in while the laptop is docked and connected to at least one external monitor.

## What it does

- Activates after a set time with no mouse or keyboard activity on the built-in display
- Wakes when you move the mouse onto the built-in display, click it, or type into a window on it.
- Blank mode or screen saver mode (a built-in drifting clock, or any installed `.saver` module).
- `--blank-now` and `--saver-now` launch arguments for scripting.

## Build

```bash
./build.sh
```

This produces `PROLED Guard.app` next to the script.

## License

Licensed under either of

- MIT license ([LICENSE-MIT](LICENSE-MIT))
- Apache License, Version 2.0 ([LICENSE-APACHE](LICENSE-APACHE))

at your option.
