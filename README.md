<h1 align="center">Archipelago Relay</h1>

<p align="center">
  <strong>Modular multi-device bridge connecting Android &amp; iOS phones with macOS inside <a href="https://github.com/anuragdeshpande/archipelago-universal">Archipelago</a>.</strong><br>
  No account, no cloud — direct mutual-TLS 1.3 communication over your own local Wi-Fi.
</p>

> **Fork & Upstream Credit:** **Relay** is a ground-up **GNU AGPL-3.0-or-later** refactor and architectural evolution of **[Unison](https://github.com/Venu005/unison)** by **[Venu005](https://github.com/Venu005)** (originally released under the [MIT License](https://github.com/Venu005/unison/blob/main/LICENSE), Copyright © 2026 Venu005).  
> - **Fork (`origin`)**: [anuragdeshpande/unison](https://github.com/anuragdeshpande/unison)  
> - **Original Upstream (`upstream`)**: [Venu005/unison](https://github.com/Venu005/unison)  
> Upstream MIT copyright and license notices are preserved alongside our AGPL-3.0 license so all improvements remain open and reciprocal.

---

## Overview

Relay re-architects the original single-phone Unison Mac/Android bridge from the ground up into a **modular, headless, multi-device Archipelago extension** built to support **multiple simultaneous phones** across **Android** and **iOS**—with native Archipelago surface integration (SDUI v2 Settings, Live System Events, 3-State Dock Widgets), a full CLI & Local Control API, macOS Finder integration, and a Raycast extension.

---

## What Changed, Refactored & Added (vs. Upstream Unison)

| Area | Status | Upstream Unison (`Venu005/unison`) | Archipelago Relay (`origin`) |
|---|---|---|---|
| **Multi-Device Modular Core** | `Refactored` + `Added` | Single paired phone (`ConnectionHub` / `PairedDeviceStore`) | Ground-up 3-layer modular core: `DeviceRegistry` + isolated per-phone `DeviceEntity` actors + pluggable `MobileTransportAdapter` supporting multiple Android & future iOS devices concurrently |
| **Licensing** | `Changed` | MIT License (`Copyright © 2026 Venu005`) | Relicense derivative and new code under **GNU AGPL-3.0-or-later** (preserving upstream MIT notice in `NOTICE` and crediting `Venu005/unison`) |
| **macOS UI & Archipelago Surfaces** | `Changed` + `Refactored` | Standalone SwiftUI menu-bar app (`MacDroid`) | Stripped menu-bar shell; headless core integrated out-of-process into Archipelago via `SurfaceSDK` (SDUI v2 Settings, Live System Events, 3-State Dock Widgets, custom icon, thin native auxiliary windows for Screen Mirroring / Photos / Dialer) |
| **Settings & Credits** | `Refactored` + `Added` | Standalone `GeneralSettingsView` & `SecuritySettingsView` | Migrated to Archipelago SDUI v2 Settings (`Enable` header + collapsible permissions) with a dedicated **Credits** card & **Attributions** sub-panel directly above Uninstall |
| **Notifications & Calls** | `Changed` | macOS `UNUserNotificationCenter` banners & standalone call panel | Redirected to Archipelago **Live System Events / Live Activities** with inline reply, app actions, dismiss, mute, and Answer/Decline/Hang up tagged by device |
| **File Transfers & Finder Integration** | `Refactored` + `Added` | Menu-bar popover / window drop target (*Finder Share parked*) | Multi-phone resumable SHA-256 transfers + macOS **Finder integration** ("Send to Phone(s)") with Island progress & completion events |
| **Full CLI & Local Control API** | `Added` | No standalone CLI | Complete `relay` CLI (`--device`, `--all`, default targeting), Local Control API, and `SurfaceCommandRegistry` commands + real-time telemetry |
| **Raycast Extension** | `Added` | Not present | Raycast extension backed by Relay's Local Control API / CLI to trigger mirroring, ring, file/clipboard send, links, calls, and device status |
| **Clipboard, Photos, Mirror & Extras** | `Refactored` | Single-session actors in `MacDroidCore` | Modular per-device engines with a documented 1:1 API & Archipelago surface parity matrix |
| **Mobile Companion Apps** | `Changed` + `Added` | Monorepo `android/` app | Planned split into standalone AGPL-3.0 `archipelago-relay-android` overhaul + future `archipelago-relay-ios` companion over `IosTransportAdapter` |
| **Automated End-to-End Testing** | `Added` | Unit tests + `cross-platform-test.sh` | Full unit, multi-device integration, protocol conformance, and Archipelago CLI E2E behavioral test suites |

---

## Modular 3-Layer Architecture

Relay enforces a strict separation between **exposed consumers**, **per-device orchestration**, and **wire transport adapters** so each layer evolves independently:

```text
┌────────────────────────────────────────────────────────────────────────────┐
│ LAYER 1: EXPOSED EXTENSION BOUNDARY (Inbound Commands & Outbound Events)  │
│  • Archipelago Extension (SurfaceSDK: SDUI v2, Live Events, Dock Widgets) │
│  • Standalone `relay` CLI & Local Control API (Unix Socket / HTTP)        │
│  • Raycast Extension  |  Finder Integration (Share / Quick Action)        │
│  • Thin Auxiliary Windows (H.264 Screen Mirror, Photos Browser, Dialer)   │
└────────────────────────────────────┬───────────────────────────────────────┘
                                     │
                 Canonical Capability API & Typed Event Bus
       Targets: .device(id) | .default | .all | .matching(capability)
       Events:  DeviceEvent(deviceId, timestamp, payload)
                                     │
┌────────────────────────────────────┴───────────────────────────────────────┐
│ LAYER 2: DEVICE ENTITY & ORCHESTRATION CORE (Platform-Agnostic)           │
│  • DeviceRegistry: N paired phones, aliases, default selection, OS & caps │
│  • DeviceEntity (1 isolated actor per paired phone):                      │
│      ├── Identity & Trust (deviceId, pinned fingerprint, Android / iOS)   │
│      ├── Capability Matrix (transfers, notifs, calls, mirror, clipboard)  │
│      ├── Per-Device Policy (muted apps, save folder, clipboard rules)     │
│      └── Feature Modules (Transfer, Notif, Calls, Clipboard, Photos,      │
│                           Mirror, Media, Extras)                          │
└────────────────────────────────────┬───────────────────────────────────────┘
                                     │
                 Pluggable Transport Port (MobileTransportAdapter)
                                     │
┌────────────────────────────────────┴───────────────────────────────────────┐
│ LAYER 3: PHONE & APP TRANSPORT ADAPTERS (Inbound / Outbound Wire Layer)   │
│  • UnisonLanMtlsAdapter (v1): Bonjour (_macdroid._tcp) + Hummingbird 2    │
│      Multi-session mTLS 1.3 routed by pinned cert fingerprint             │
│  • Future IosTransportAdapter: iOS companion protocol & capability subset │
│  • Future UsbTransportAdapter / v2 Protocol: drop-in without touching L1/2│
└────────────────────────────────────────────────────────────────────────────┘
```

---

## Security & Privacy

- **Local-network only**: No account, no cloud relay, and no telemetry leaving your network.
- **Mutual TLS 1.3 + Certificate Pinning**: Each side generates a long-lived P-256 identity (macOS Keychain / Android Keystore / iOS Secure Enclave) and pins the peer's SHA-256 certificate fingerprint during pairing.
- **Session-verified trust**: Trust decisions are derived strictly from the TLS handshake fingerprint, never from self-reported client payloads.
- **Resumable, SHA-256 verified transfers**: Partial transfers use `.macdroid-part` staging and verify whole-file SHA-256 digests before placement.

---

## Roadmap

1. **Host Platform Foundations**: Generic Extension Credits card, Attributions sub-panel, and `local_network` permission support in Archipelago.
2. **AGPL-3.0 Licensing, Rebrand & Multi-Device Core**: 3-layer `DeviceRegistry` + `DeviceEntity` + multi-session `UnisonLanMtlsAdapter`.
3. **Exploratory UI-to-API Parity Audit**: Strip Unison menu-bar UI and verify 1:1 parity across Exposed API & Archipelago surfaces.
4. **Full CLI, Local Control API & `SurfaceCommandRegistry`**: Complete `relay` CLI (`--device`, `--all`) and Archipelago host control commands.
5. **Archipelago `SurfaceSDK` Extension & SDUI v2 Settings**: Out-of-process extension binary, settings migration, and Store packaging.
6. **Live System Events**: Redirect phone notifications, calls, transfers, and battery/connection alerts to Archipelago Live Activities.
7. **3-State Dock Widgets, Mirror Surface & Polish**: Multi-device Dock Widget, H.264 Mirroring window, custom icon, and visual polish.
8. **Finder Integration**: Send files from Finder directly to one or multiple paired phones.
9. **Raycast Extension**: Trigger Relay actions from Raycast via the Local Control API / CLI.
10. **Mobile Companion Split**: Fork `android/` into standalone `archipelago-relay-android` (AGPL-3.0) and define `archipelago-relay-ios` + `IosTransportAdapter`.

---

## Credits & Upstream Attribution

Relay stands on the shoulders of **[Unison](https://github.com/Venu005/unison)** by **[Venu005](https://github.com/Venu005)** (MIT License, Copyright © 2026 Venu005).  
The mutual TLS 1.3 pairing model, Bonjour discovery, wire protocol (`protocol/PROTOCOL.md`), resumable transfer engine, notification/clipboard/call/photo bridges, and H.264 screen mirroring + remote control pipeline originate from Unison's clean, well-tested MIT implementation.

Built with:
- **Mac / Extension**: Swift 6, [SurfaceSDK](https://github.com/anuragdeshpande/archipelago-universal), [Hummingbird 2](https://github.com/hummingbird-project/hummingbird), SwiftNIO & NIOSSL, swift-certificates, swift-crypto.
- **Android**: Kotlin, Jetpack Compose (Material 3), OkHttp, kotlinx.serialization, CameraX & ZXing.

---

## License

- **Relay (this fork & all modifications/additions)**: **GNU Affero General Public License v3.0 or later (`AGPL-3.0-or-later`)** — anyone distributing modified versions or offering networked functionality based on modified code must publish their corresponding source code under AGPL-3.0.
- **Upstream Unison portions**: Originally licensed under the **MIT License** (`Copyright (c) 2026 Venu005`), preserved in `NOTICE` and original source headers.
