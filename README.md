<p align="center">
  <img src="docs/icon.png" width="128" alt="Omna icon: three translucent rings">
</p>

<h1 align="center">Omna</h1>

<p align="center">One macOS menu bar item for system stats, displays, sound, color temperature, keyboard remapping and everyday tools.</p>

<p align="center">
  <img src="docs/panel.png" width="360" alt="The Omna menu bar panel">
</p>

## What it does

Each module can be switched off, and undoes its system changes when it stops.

| Module | |
| --- | --- |
| **System** | CPU, GPU, memory, disk, network, sensors, battery and top processes. Any reading can also sit in the menu bar. Optional alerts for heat, memory pressure, disk space and battery. |
| **Color Temperature** | Warms the screen by sunrise and sunset or at fixed times, with a separate bedtime color. Per-display offsets, and apps that always show true colors. |
| **Displays** | Brightness, contrast, volume and input of external displays over DDC, from sliders or the keyboard's own keys. Disconnects a display without unplugging it. |
| **Sound** | Output, input and sample rate, plus volume, mute, boost and output device for each app. No audio driver. |
| **Keyboard** | Key remaps, shortcuts, layers, tap/hold keys and a Hyper key. Imports Karabiner-Elements rules. Can turn off the built-in keyboard while an external one is connected, and cut files in Finder with ⌘X. |
| **Tools** | Keep Awake, Hide Desktop, Clean Screen, Lock Keyboard, fan speed, low latency Wi-Fi (pauses AirDrop), and a notice when an app starts using the camera or microphone. |
| **Cleanup** | Finds developer, AI tool and app caches, and leftover app updates. Skips anything in use and moves only what you select to the Trash. |

<p align="center">
  <img src="docs/settings.png" width="720" alt="Omna settings">
</p>

## Requirements

- macOS 15 or later on Apple silicon. Developed on an M1 Pro; other Macs are untested.
- Xcode command line tools with Swift 6.
- Optional: [Karabiner-DriverKit-VirtualHIDDevice](https://github.com/pqrs-org/Karabiner-DriverKit-VirtualHIDDevice) 9.0.0 or later, for remapping through a virtual keyboard.

## Install

There is no prebuilt download yet. Build it from source:

```sh
git clone https://github.com/williamjinq/omna.git
cd omna
./build.sh
ditto build/Bosun.app /Applications/Bosun.app
open /Applications/Bosun.app
```

`build.sh` signs with the first Developer ID Application certificate in your keychain, or ad hoc without one. With ad hoc signing, macOS asks for permissions again after each build.

The helper behind the virtual keyboard, fans and low latency Wi-Fi only talks to an app signed by the same team. To use it in your own build, set `teamID` in [`HelperProtocol.swift`](Sources/BosunHelperKit/HelperProtocol.swift) to your team and sign with your Developer ID.

### Why the app is called Bosun.app

Omna used to be called Bosun. The bundle, its identifier, the source targets and the log folder keep the old name, because macOS ties granted permissions and the installed helper to them. Finder and the app itself show Omna.

## Permissions

macOS asks for each one separately. Leave out what you do not use.

| Permission | Used for |
| --- | --- |
| Accessibility | Shortcuts and layers, display keys, ⌘X in Finder, Clean Screen and Lock Keyboard |
| System Audio Recording | Volume of individual apps. Nothing is recorded. |
| Microphone | Input level meter |
| Location | Sunrise and sunset times. You can type coordinates instead. |
| Notifications | Alerts |
| Input Monitoring (for the helper) | Remapping through the virtual keyboard |

## The helper

`BosunHelper` runs as root because taking over keyboards, setting fan speed and pausing AirDrop's radio link need it. You install it from Keyboard settings and approve it in Login Items.

- If Omna quits or hangs, the helper releases the keyboards after 3 seconds, and returns fans and Wi-Fi to macOS after at most 10.
- If the helper itself gets stuck, it ends within about 4 seconds, which also frees the keyboards, and launchd starts it again. Fans and Wi-Fi keep their setting.
- Left ⌃⌥⌘ + Esc releases the keyboards at any time.

## Development

```sh
swift build                                                  # debug build
./build/Bosun.app/Contents/MacOS/Bosun --selftest            # all checks
./build/Bosun.app/Contents/MacOS/Bosun --snapshot panel.png  # draw the panel off screen
./build/Bosun.app/Contents/MacOS/Bosun --snapshot page.png --settings keyboard
./tools/make-icon.sh                                         # redraw the app icon (needs librsvg)
```

| Path | |
| --- | --- |
| `Sources/Bosun` | The app, one folder per module. Shared interface pieces are in `Core/SettingsKit.swift`. |
| `Sources/BosunHelper` | The root helper |
| `Sources/BosunHelperKit` | The protocol between the two |
| `Sources/VHIDClient` | Client for the virtual keyboard, with vendored headers from pqrs.org |
| `Sources/CBridge` | C declarations for private macOS interfaces |

Logs are in `~/Library/Logs/Bosun` (app) and `/Library/Logs/Bosun` (helper).

Omna relies on private macOS interfaces for sensors, displays and fans, so a macOS update can break parts of it.
