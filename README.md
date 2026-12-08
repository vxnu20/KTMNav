<p align="center">
  <img src="KTMNav/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="128" height="128" alt="KTM Nav app icon">
</p>

<h1 align="center">KTM Nav for iOS</h1>

Turn-by-turn directions on the Gen-3 KTM / Husqvarna TFT dash (e.g. 390 Duke Gen-3), from an iPhone.

The official app's alternative-navigation options are Android-only. This app speaks the dash's Bluetooth protocol
directly from iOS, using a port of [KTM-Nav-GEN3](https://github.com/Pavanayi1/KTM-Nav-GEN3) (Android, MIT).

> **Unofficial.** This app is not affiliated with, endorsed by, or supported by KTM or Husqvarna. Use it at your own
> risk, and never handle the phone while riding.
>
> **Core navigation only.** KTM Nav does one thing: turn-by-turn directions on your dash. It doesn't include the
> extras other riding apps offer.

## Features

- **Turn-by-turn on the dash:** turn arrow, distance to the turn, road name, ETA and remaining distance, using Apple
  Maps routing (no API key).
- **Multiple stops:** add stops along the way. The dash tells you when you've reached one and waits until you ride
  off before showing the next turn.
- **Live Activity and Dynamic Island:** the next turn on the lock screen and around the camera.
- **Route choice and saved routes:** compare alternatives (time, distance, tolls, highways) before you start, save
  the ones you ride often, and reroute automatically when you go off course.
- **Riding map:** follows your direction of travel in 3D, zooms out with speed, and shows live traffic.
- **Pair once:** after the first pairing the app reconnects silently on every ignition cycle, and keeps working with
  the phone locked in your pocket.

## Why isn't it on the App Store?

Publishing on the App Store requires a paid Apple Developer Program membership, renewed every year. Installing an
app from outside the App Store requires a computer with Xcode or a sideloading tool, and an app installed with a
free Apple account stops working after 7 days and has to be renewed. Apple cites privacy and security as
the reasons for these restrictions.

For now, KTM Nav is available here on GitHub, as source code and as an IPA for sideloading.

## Installation

KTM Nav is installed by sideloading. You need an iPhone on iOS 17 or later, a computer (macOS or Windows) and a
free Apple ID.

1. Download `KTMNav.ipa` from the [latest release](https://github.com/vxnu20/KTMNav/releases/latest). The file is
   unsigned; the sideloading tool signs it with your Apple ID.
2. Install it with one of these tools:

   | Tool | Runs on | Renewing the 7-day signature |
   |---|---|---|
   | [Sideloadly](https://sideloadly.io) | macOS, Windows | Reinstall from the computer each week |
   | [AltStore](https://altstore.io) | macOS, Windows (with AltServer) | Automatic over Wi-Fi while AltServer is running |
   | [SideStore](https://sidestore.io) | On the iPhone, after a one-time setup on a computer | Automatic from the iPhone |

3. On the iPhone, turn on Settings › Privacy & Security › **Developer Mode**, then trust your Apple ID in
   Settings › General › **VPN & Device Management**.

With a free Apple ID the app stops opening after 7 days until it is renewed (see the table). The app includes a
Live Activity extension, so it uses two of the App IDs a free Apple ID can register each week.

## First ride

1. Ignition on. On the dash, open Bluetooth and choose **add device**. The bike's turn-by-turn feature must be
   activated.
2. In the app, open **Settings** › **Bike & Pairing** › **Scan for bike** and tap your bike (usually `KTMxxxx`).
3. Accept the iOS pairing prompt, then confirm on the dash. The dash greets you with "Ready to Race?" (add your name
   in Settings › **Rider** to make it personal).
4. Tap **Navigate**, search for a destination, add any stops, pick a route, and press **Start**.
5. In left-hand-traffic countries (India, UK, …), turn on **Left-hand traffic** in Settings, so roundabout and
   U-turn arrows point the right way.

If something goes wrong, see Settings › Testing › **Connection Log** and use the share button to export it.

## Privacy

Everything runs on the phone. There is no account, server or analytics. Location is used only for routing, through
Apple Maps.

## Credits

The dash protocol and crypto are ported from
[KTM-Nav-GEN3 / Navigator Gen3](https://github.com/Pavanayi1/KTM-Nav-GEN3) by the OpenDash contributors (MIT).

## License

[MIT](LICENSE)
