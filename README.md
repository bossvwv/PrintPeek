# PrintPeek

An unofficial, lightweight, read-only macOS menu bar app that shows the print status of your Bambu Lab printers, straight from your local network.

```
🖨 62% · 1h 01m
```

Click it for the job name, layer, estimated finish time, temperatures and any printer errors.

**Free, open source and local only.** No Bambu account, no cloud, no sign-in, no tracking. LAN Only mode is not required on the printer we tested.

> **Unofficial.** PrintPeek is independent, community-developed software. It is not affiliated with or endorsed by Bambu Lab. See the [disclaimer](#disclaimer) and [trademarks](#trademarks).

## Contents

[Features](#features) · [Compatibility](#compatibility) · [Install](#install) · [Setup](#setup) · [Using it](#using-it) · [Troubleshooting](#troubleshooting) · [How it works](#how-it-works) · [Privacy](#privacy) · [Uninstall](#uninstall) · [Limitations](#limitations) · [Contributing](#contributing) · [License](#license)

## Features

- **Menu bar status:** icon, progress and time left while printing; Idle, Preparing, Paused, Done or Failed otherwise. Choose what shows under **Menu Bar Shows**. A ⚠︎ appears if a printing printer hasn't reported for over 3 minutes
- **Details menu:** connection state, job name, progress with layer count, estimated finish time, and nozzle and bed temperatures (current / target)
- **Several printers:** add or remove printers and choose which one the menu bar shows by clicking its name or pressing `1`-`9`
- **Error alerts:** shows the printer's error and warning (HMS) codes, and sends a notification when a new one appears or a print fails. Click an error to copy its code and open Bambu's official error page
- **Secure local connection:** MQTT over TLS on port 8883. The printer's self-signed certificate is pinned on first connection, and access codes are kept in your Keychain
- **Automatic recovery:** reconnects with increasing delays after network drops or sleep, and refreshes the full printer status periodically
- **Built-in troubleshooting:** one click copies a diagnostic report (never including access codes)
- **Read-only:** it never sends print or motion commands
- Launch at Login, optional custom menu bar icon, and **Copy status**

## Compatibility

| | |
|---|---|
| macOS | 13 (Ventura) or newer |
| Tested printers | Bambu Lab P2S and X2D Combo |
| Other models | Expected to work wherever the printer accepts local MQTT logins, but untested. Reports welcome |

Whether a printer answers on the local network while it is in normal cloud mode depends on the model and firmware. If yours doesn't, PrintPeek can't read it.

## Install

PrintPeek is built from source with Apple's command line tools (full Xcode is not needed).

```bash
xcode-select --install        # skip if you already have the tools
git clone https://github.com/bossvwv/PrintPeek.git
cd PrintPeek
chmod +x build.sh
./build.sh
open PrintPeek.app
```

`build.sh` compiles `PrintPeek.swift`, writes the app's `Info.plist`, optionally bundles `MenuIcon.png`, and ad-hoc signs `PrintPeek.app`. Drag the app into `/Applications` to keep it. Because the signature is ad-hoc, macOS may forget granted permissions after a rebuild; just allow them again.

**Custom menu bar icon (optional):** before building, put a single-color PNG with a transparent background, named `MenuIcon.png`, next to `build.sh` (about 72x72 px, shown at 18x18 pt). Without it, the system `printer` symbol is used.

## Setup

1. Open PrintPeek. macOS asks for **Local Network** access: click **Allow**. You can change this later under System Settings → Privacy & Security → Local Network.
2. In the **Add a printer** window, enter:

   | Field | Where to find it |
   |---|---|
   | Name | Anything you like |
   | IP address | Printer screen: Settings → Network (or WLAN) |
   | Access code | Same screen (8 characters) |
   | Serial number | Printer screen: Settings → Device, or the sticker on the printer |

3. It connects within a few seconds.

You can add more printers any time with **Add Printer…** (`⌘N`).

Tip: give the printer a fixed IP address (a DHCP reservation in your router) so the address doesn't change later.

## Using it

| Action | How |
|---|---|
| Choose which printer the menu bar shows | Click its name, or press `1`-`9` |
| Change what the menu bar shows | **Menu Bar Shows** (icon, progress, time left) |
| Look up an error | Click the ⚠︎ line. The code is copied and Bambu's error page opens; paste the code into its search box for the cause and fix |
| Ask the printers for a full update | **Refresh** (`⌘R`) |
| Copy a text summary | **Copy status** |
| Start with your Mac | **Launch at Login** |
| Get help | **Copy Diagnostic Report…** (`⌘D`) |

## Troubleshooting

Choose **Copy Diagnostic Report…** from the menu and paste the result into an issue. It runs a connection test to port 8883 and includes your macOS version, permission state, connection steps and a log. It never includes access codes. If asked for more detail, turn on **Extra Logging** and reproduce the problem first.

| What you see | What to try |
|---|---|
| "Connecting to …" never finishes, or "no response" | Check the IP address carefully (one wrong digit is the most common cause). Make sure the Mac and printer are on the same network, with no VPN or client isolation |
| "Local Network access is off" | System Settings → Privacy & Security → Local Network → switch PrintPeek on, then choose Refresh (or use **Local Network Settings…** in the menu) |
| "Wrong access code" | The code can change. Check it on the printer's screen and add the printer again |
| "Printer's certificate changed" | The printer was reset or its firmware regenerated its certificate. Remove and re-add the printer. If you didn't reset it, don't re-add it: something else may be answering at that address |
| Nothing updates after a print starts | Choose Refresh |
| ⚠︎ next to the progress | No update for over 3 minutes; the printer may have lost Wi-Fi |

## How it works

PrintPeek is a menu bar app (`LSUIElement`, no Dock icon) written as a single Swift file with no third-party dependencies.

1. It connects to the printer at `<ip>:8883` over TLS with a small hand-written MQTT 3.1.1 client built on Network.framework. The login is user `bblp` with the printer's access code.
2. It subscribes to `device/<serial>/report` and merges the partial status messages into one state per printer.
3. Besides the login, subscription and keep-alive pings, the only message it sends is the standard `pushall` status request, on connect and every 10 minutes, because some printers only send changes. It never sends print or motion commands.
4. The printer's certificate is self-signed, so PrintPeek records its SHA-256 fingerprint on first connection (trust on first use) and requires the same one afterwards.
5. Access codes are stored in the macOS Keychain, never in `settings.json` or in logs. Other settings (names, IPs, serial numbers, display options) are in `~/Library/Application Support/PrintPeek/settings.json`.

## Privacy

PrintPeek only connects to the printers you add, on your local network. It makes no internet requests and has no analytics or telemetry. The one thing that opens a web page is clicking an error line, which opens Bambu's public error-code page in your browser. A diagnostic report is only copied to your clipboard when you ask for it; nothing is sent anywhere.

## Uninstall

Quit PrintPeek and delete `PrintPeek.app`. To remove its data, delete `~/Library/Application Support/PrintPeek` and the "PrintPeek" items in Keychain Access.

## Limitations

- Relies on the printer's local network interface, which Bambu Lab may change in future firmware. If an update breaks it, please open an issue
- macOS only, built from source (no signed or notarized download yet)
- Status only: no camera and no print control
- No plain-English error messages inside the app; codes link to Bambu's official page instead
- Only tested on the P2S so far

For print control or commercial integrations, see Bambu Lab's own third-party integration options (Bambu Connect, Developer Mode and their SDK program) on the [Bambu Lab Wiki](https://wiki.bambulab.com/en/software/third-party-integration).

## Reporting bugs

Please attach a diagnostic report (menu → **Copy Diagnostic Report…**) and include your printer model, firmware version and macOS version. Reports from other printer models are especially welcome.

## Contributing

Pull requests are welcome. Please keep the project read-only (status only), local-only and free of Bambu Lab logos or artwork, and only contribute code you wrote yourself or that is available under a compatible license.

## Credits

PrintPeek uses only Apple's frameworks and no third-party libraries.

- It builds on publicly shared community knowledge of how Bambu Lab printers report status over local MQTT, documented by projects such as [ha-bambulab](https://github.com/greghesp/ha-bambulab) (MIT) and on the Bambu Lab community forum. No code from those projects is included.
- Error-code module names follow Bambu Lab's public HMS documentation. Error texts are not bundled: PrintPeek links to Bambu Lab's own wiki instead.
- The default menu bar icon is Apple's "printer" SF Symbol.

## Trademarks

Bambu Lab and the names of Bambu Lab printers (such as P2S) are trademarks of Bambu Lab. macOS, Keychain and SF Symbols are trademarks of Apple Inc. All other names belong to their owners. They are used here only to say which products PrintPeek works with, which does not imply any endorsement. PrintPeek uses no Bambu Lab logos, icons or artwork.

## Disclaimer

PrintPeek is independent, community-developed software. It is not affiliated with, endorsed by, sponsored by or supported by Bambu Lab, and it is not a Bambu Lab product.

It only reads status information from printers you own, on your own network. You are responsible for following any terms that apply to your printer, its firmware and your network. Bambu Lab may change its firmware at any time, which could stop PrintPeek from working.

The software is provided "as is", without warranty of any kind. See the license for details.

## License

[MIT](LICENSE). Copyright (c) 2026 bossvwv.
