# PanelBar

A control panel for your menu bar that you can arrange your way. For macOS Ventura, Sonoma and Sequoia.

<img src="docs/panel.png" width="320" alt="PanelBar's panel with Wi-Fi, Bluetooth, sound, display and other controls">

## What it does

- Puts Wi-Fi, Bluetooth, Dark Mode, Night Shift, Keep Awake, Low Power, sound and display controls in one panel
- Lets you move, resize, add and remove every control
- Switches your sound output in two clicks
- Runs your Apple Shortcuts and opens your apps
- Lets you choose how see-through the panel is
- Stays out of the way: the controls do nothing while the panel is closed

## Install

1. Download the **.dmg** file from the [latest release](https://github.com/Retromadee/PanelBar/releases/latest).
2. Open it and drag **PanelBar** into **Applications**.
3. Open it. The first time, macOS blocks it because it isn't from the App Store. Go to **System Settings › Privacy & Security**, scroll down and click **Open Anyway**.

Or with Homebrew:

```sh
brew tap retromadee/panelbar https://github.com/Retromadee/PanelBar
brew install --cask retromadee/panelbar/panelbar
```

## How to use it

Click the grid icon in the menu bar. Click **Edit Controls** to drag controls around, change their size or add new ones. Right-click the icon to open PanelBar at login or to quit.

Want a Focus or Do Not Disturb button? Make a shortcut with the "Set Focus" action in the Shortcuts app, then add it under **Edit Controls › Shortcut…**.

The Low Power control needs [LowPowerBar](https://github.com/Retromadee/LowPowerBar) set up on the same Mac.

## Permissions

macOS may ask for Bluetooth access, which is only used to turn Bluetooth on and off.

## Updates

Updates come inside the app: when there's a new version, it asks and installs it for you.

## Uninstall

Right-click the icon › **Quit PanelBar**, then move **PanelBar** to the Trash.

---

Free and open source (MIT). Developers: see [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).
