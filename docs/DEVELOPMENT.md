# Development

- `scripts/build.sh` builds a universal app and a DMG into `build/`. Only the Command Line Tools are needed.
- `build/PanelBar.app/Contents/MacOS/PanelBar --selftest [folder]` checks the layout, reads every control without changing it, and saves pictures of the panel to the folder.
- `--open` opens the panel at launch.

Night Shift, brightness, Dark Mode, Bluetooth power and Lock Screen use private Apple functions, looked up at run time. If one is missing, its control does nothing or shows "Not available". This rules out the Mac App Store.

Low Power runs `sudo -n pmset -a lowpowermode 0|1`, which needs the sudoers rule LowPowerBar installs.

State is read once a second while the panel is open, and never while it's closed.
