<p align="center">
  <img src="KTMNav/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="128" height="128" alt="KTM Nav app icon">
</p>

<h1 align="center">KTM Nav for iOS</h1>

Turn-by-turn directions on the Gen-3 KTM / Husqvarna TFT dash (e.g. 390 Duke Gen-3), from an iPhone.

The official app's alternative-navigation options are Android-only. This app speaks the dash's Bluetooth protocol
directly from iOS, using a port of [KTM-Nav-GEN3](https://github.com/Pavanayi1/KTM-Nav-GEN3) (Android, MIT).

> **Unofficial.** This app is not affiliated with, endorsed by, or supported by KTM or Husqvarna. Use it at your own
> risk, and never handle the phone while riding.

## Features

- **Dash connection:** scan, pair, and run the full BCCU handshake (AES session keys).
- **Silent reconnect** after the first pairing. The session keys are stored in the Keychain, so the dash doesn't ask
  to "add device" again.
- **Turn-by-turn on the dash** using Apple Maps routing (MapKit, no API key). The dash shows the turn arrow, distance
  to the turn, road name, ETA, remaining distance, and "Rerouting" and "Arrived" banners.
- **Choosing a route:** the app compares alternative routes on the map (time, distance, tolls, highways) before you
  start. It reroutes automatically when you go off course.
- Turn arrows cover normal, slight and sharp turns, keep left/right, U-turns, motorway ramps, and roundabout exits
  for both left-hand and right-hand traffic.
- **Home dashboard** with the connection status, plus a custom name for your bike.
- **Light, dark or system theme.**
- **Testing tools:** a route simulator for bench testing, a dash test screen, and an exportable protocol log.
- Keeps running in the background with the phone locked.

## Requirements

- Xcode 16 or later
- An iPhone on iOS 17 or later. The Simulator has no Bluetooth.
- A free Apple ID is enough to install on your own phone. Apps signed that way expire after 7 days; reinstall from
  Xcode to renew.

## Build and install

1. Clone the repo and open `KTMNav.xcodeproj`.
2. Set up signing. Your personal settings stay out of git:
   ```sh
   cp Config/Local.xcconfig.example Config/Local.xcconfig
   ```
   Edit `Config/Local.xcconfig`. Set `DEVELOPMENT_TEAM` to your Apple Team ID (in Xcode › Settings › Accounts) and
   `PRODUCT_BUNDLE_IDENTIFIER` to something unique, such as `com.yourname.ktmnav`.
3. Connect your iPhone, select it as the run destination, and press **⌘R** (Run, not Build).
4. On the phone:
   - Turn on Settings › Privacy & Security › **Developer Mode**.
   - Trust your certificate in Settings › General › **VPN & Device Management**.

> Avoid setting the Team in Xcode's *Signing & Capabilities* tab. Xcode writes it into `project.pbxproj`, which is
> committed. Use `Config/Local.xcconfig` instead.

## First ride

1. Ignition on. On the dash, open Bluetooth and choose **add device**. The bike's turn-by-turn feature must be
   activated.
2. In the app, open Settings (⚙) › **Bike & Pairing** › **Scan for bike** and tap your bike (usually `KTMxxxx`).
3. Accept the iOS pairing prompt, then confirm on the dash. The dash shows "iPhone connected".
4. Tap **Navigate**, search for a destination, pick a route, and press **Start**. Tap ▶ to simulate the route while
   parked.
5. In left-hand-traffic countries (India, UK, …), turn on **Left-hand traffic roundabouts** in Settings.

If something goes wrong, see Settings › Testing › **Connection Log** and use the share button to export it.

## Project layout

| Path | What it does |
|---|---|
| `KTMNav/BLE/BccuProtocol.swift` | Dash GATT UUIDs, enums and payload builders |
| `KTMNav/BLE/BccuCrypto.swift` | AES-CBC, framing, handshake and SHA-512 key derivation |
| `KTMNav/BLE/BikeConnection.swift` | CoreBluetooth: scan, connect, handshake, write queue, reconnect, dash updates |
| `KTMNav/BLE/KeyStore.swift` | Keychain storage of each bike's session key pool |
| `KTMNav/Navigation/NavigationEngine.swift` | Location, MapKit routing and alternatives, tracking, rerouting, simulator |
| `KTMNav/Navigation/RouteTrack.swift` | Route geometry: projecting a position onto the route, turn angles |
| `KTMNav/Navigation/ManeuverMapper.swift` | Instruction text and turn angle → dash turn icon |
| `KTMNav/Navigation/DashFormatter.swift` | Distance, ETA and road text sized for the dash slots |
| `KTMNav/Views/` | SwiftUI screens: Home, Ride (map), Search, Settings, pairing, dash test, log |
| `Config/` | Info.plist, shared signing defaults, and the template for your local signing file |

## Privacy

Everything runs on the phone. There is no account, server or analytics. Location is used only for routing, through
Apple Maps.

## Credits

The dash protocol and crypto are ported from
[KTM-Nav-GEN3 / Navigator Gen3](https://github.com/Pavanayi1/KTM-Nav-GEN3) by the OpenDash contributors (MIT).

## License

[MIT](LICENSE)
