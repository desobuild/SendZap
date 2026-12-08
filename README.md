# SendZap

[![Flutter CI](https://github.com/HybridTheoryLabs/sendzap/actions/workflows/ci.yml/badge.svg)](https://github.com/HybridTheoryLabs/sendzap/actions/workflows/ci.yml)
[![Google Play](https://img.shields.io/badge/Google_Play-SendZap-414141?logo=google-play&logoColor=white)](https://play.google.com/store/apps/details?id=com.hybridtheorylabs.sendzap)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

**Fast, offline, peer-to-peer local file transfer built with Flutter and an embedded Dart `shelf` HTTP server.**

SendZap turns your device into a local HTTP file host so any device on the same Wi-Fi network or Personal Hotspot can download files directly in a browser—no cloud uploads, accounts, cables, or receiver app installation required.

> **Get it on Google Play:** [SendZap (`com.hybridtheorylabs.sendzap`)](https://play.google.com/store/apps/details?id=com.hybridtheorylabs.sendzap)

---

## Key Features

- **100% Offline Wi-Fi / Hotspot P2P Transfer:** Streams files directly over the local subnet with zero internet dependency or third-party servers.
- **QR Code + 4-Digit PIN Access Control:** Generates a session-scoped 4-digit PIN and QR pairing code; the browser receiver authenticates against `POST /api/verify` before listing or downloading files.
- **Multi-File Select All & Sequential Batch Downloads:** Receivers can select individual files or toggle **Select All** and download batches sequentially without triggering browser popup blockers.
- **Dark-Mode Web Receiver UI:** Self-contained responsive receiver served from [`assets/index.html`](assets/index.html) with live file list polling, file-type icons, and clipboard/PIN ergonomics.
- **Zero-Copy Streaming for Large Payloads:** Streams files straight from disk using `File.openRead()` with explicit `Content-Length` and `Content-Disposition: attachment` headers instead of buffering files in RAM.

---

## Architecture & Engineering Decisions

```mermaid
flowchart LR
    Host["SendZap Host App (Flutter)"] -->|"1. Resolve LAN/Hotspot IP"| Net["NetworkInterface + Foreground Service"]
    Host -->|"2. Bind :8888 (dual-stack)"| Shelf["Embedded Shelf + shelf_router"]
    Host -->|"3. Display QR URL + 4-digit PIN"| Receiver["Browser Receiver (assets/index.html)"]
    Receiver -->|"POST /api/verify"| Shelf
    Receiver -->|"GET /api/files (JSON)"| Shelf
    Receiver -->|"GET /download/:id (Stream)"| Shelf
```

### 1. Embedded Dart `shelf` HTTP Server
[`ServerService`](lib/services/server_service.dart) embeds a `shelf` + `shelf_router` HTTP server binding dual-stack `InternetAddress.anyIPv6` (with `InternetAddress.anyIPv4` fallback) on port `8888`:
- `GET /` — serves [`assets/index.html`](assets/index.html) as UTF-8 bytes with `Cache-Control: no-cache, no-store, must-revalidate`.
- `GET /ping` — lightweight connectivity probe returning `pong`.
- `POST /api/verify` — validates the session's 4-digit PIN (`200 OK` on match, `401` on mismatch, `400` on malformed JSON).
- `GET /api/files` — returns JSON metadata (`id`, `name`, `size`, `url`) reflecting live additions/removals via `updateFiles()` without restarting the server.
- `GET /download/<id>` — streams bytes via `File(path).openRead()` with `application/octet-stream`, `Content-Disposition: attachment`, and `Accept-Ranges: bytes`.

### 2. Dynamic Network Interface IP Resolution
Mobile devices connected to both cellular and Wi-Fi—or acting as a Personal Hotspot—expose multiple interfaces. `ServerService.getLocalIpAddress()` enumerates `NetworkInterface.list(includeLoopback: false, type: InternetAddressType.IPv4)` with deterministic priority:
1. Known hotspot/Wi-Fi interfaces (`wlan`, `ap`, `softap`, `rndis`) assigned an RFC 1918 private IP (`192.168.x.x`, `10.x.x.x`, `172.16.0.0–172.31.255.255`).
2. Any other non-loopback interface with an RFC 1918 private IPv4 address.
3. Fallback to any non-loopback IPv4 interface, then `NetworkInfo().getWifiIP()`.

When toggling Wi-Fi or Hotspot, [`FileSelectionScreen`](lib/main.dart) runs a retry loop to wait for OS IP assignment, keeps an Android `connectedDevice` foreground service active via `flutter_foreground_task`, and acquires a wakelock (`wakelock_plus`).

### 3. Android 14+ Cleartext LAN & Local Network Permissions
Because local peer-to-peer HTTP servers operate on ephemeral private LAN IPs (`http://192.168.x.x:8888`) where public CA TLS certificates cannot be issued:
- [`network_security_config.xml`](android/app/src/main/res/xml/network_security_config.xml) explicitly permits cleartext traffic for local HTTP serving alongside [`AndroidManifest.xml`](android/app/src/main/AndroidManifest.xml).
- [`MainActivity.kt`](android/app/src/main/kotlin/com/hybridtheorylabs/sendzap/MainActivity.kt) bridges runtime requests for `NEARBY_WIFI_DEVICES` (Android 13+) and `ACCESS_LOCAL_NETWORK` (Android 17 / API 37).

### 4. Client-Side Sequential Download Throttling
Modern mobile and desktop browsers throttle or block rapid simultaneous downloads triggered inside a tight loop. In [`assets/index.html`](assets/index.html), `downloadSelected()` iterates through checked items, triggers an `<a download>` element per file, and awaits a `500 ms` delay between requests so every file in a **Select All** batch initiates cleanly.

---

## Screenshots

Place mobile host and web receiver screenshots in [`docs/screenshots/`](docs/screenshots/README.md):

| Host App (Idle / Ready) | Host App (Active QR & PIN) |
| :---: | :---: |
| ![Host Ready](docs/screenshots/host-idle.png) | ![Host Active QR](docs/screenshots/host-active-qr.png) |

| Web Receiver (PIN Gate) | Web Receiver (Batch Download) |
| :---: | :---: |
| ![Web Receiver PIN](docs/screenshots/web-receiver-pin.png) | ![Web Receiver Files](docs/screenshots/web-receiver-files.png) |

---

## Local Setup & Running Tests

### Prerequisites
- Flutter SDK (`stable` channel, Dart `^3.12.2`)
- Android Studio / Xcode (optional, for mobile device builds)

### Setup & Run
```bash
# Clone the repository
git clone https://github.com/HybridTheoryLabs/sendzap.git
cd sendzap

# Install dependencies
flutter pub get

# Run static analysis
flutter analyze

# Run unit, HTTP server, and widget tests
flutter test

# Launch on a connected device or desktop target
flutter run
```

### Release Signing (Android)
Release signing reads credentials from `android/key.properties` (excluded from Git via `.gitignore`). To configure local release builds:
```bash
cp android/key.properties.example android/key.properties
```
Populate `android/key.properties` with your keystore credentials before running `flutter build appbundle --release` or `flutter build apk --split-per-abi`.

---

## License

Licensed under the **MIT License** — see [LICENSE](LICENSE) for full details.
