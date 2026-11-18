# HeadBridge

<p align="center">
  <img src="assets/branding/headbridge-icon.png" width="128" alt="HeadBridge app icon">
</p>

HeadBridge brings AirPods-style system controls to third-party Bluetooth headphones on macOS. It is a native menu-bar app with independently implemented providers for recent Bowers & Wilkins RPC devices, Sony MDR V1 headphones, OPPO Enco earbuds, and HATOR Phoenix 2 Wireless.

[![CI](https://github.com/herenickname/HeadBridge/actions/workflows/ci.yml/badge.svg)](https://github.com/herenickname/HeadBridge/actions/workflows/ci.yml)
[![Latest release](https://img.shields.io/github/v/release/herenickname/HeadBridge?display_name=tag)](https://github.com/herenickname/HeadBridge/releases/latest)
[![MIT license](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

> [!WARNING]
> HeadBridge is an early beta. Hardware validation currently covers Bowers & Wilkins Px7 S3, Sony WH-1000XM3, and a contributor-tested OPPO Enco Air5s. Recognition of another model is not a guarantee that every control is compatible. Public builds use a project-owned self-signed identity, not an Apple Developer ID, and are not notarized; read [Self-signed builds and security](#self-signed-builds-and-security) before installing.

<p align="center">
  <img src="assets/screenshots/menu-controls.png" width="280" alt="HeadBridge menu showing Bowers & Wilkins controls alongside macOS audio routing">
  <img src="assets/screenshots/menu-sony-controls.png" width="280" alt="HeadBridge menu showing Sony controls alongside macOS audio routing">
</p>

<p align="center">
  <img src="assets/screenshots/bowers-wilkins-settings.png" width="460" alt="HeadBridge settings for Bowers & Wilkins headphones with Bluetooth audio, noise control, and equalizer controls">
  <img src="assets/screenshots/sony-settings.png" width="460" alt="HeadBridge settings for Sony headphones with noise control, Bluetooth audio, and equalizer controls">
</p>

<p align="center">
  <img src="assets/screenshots/battery-history.png" width="460" alt="HeadBridge settings showing Bowers & Wilkins controls and local battery history with device identifiers blurred">
  <img src="assets/screenshots/sony-battery-history.png" width="460" alt="HeadBridge settings showing Sony controls and a local 24-hour battery history chart">
</p>

## Install

HeadBridge requires macOS 14 or newer. The optional Control Center extension requires macOS 26.

Install the latest release directly into `/Applications`:

```shell
curl -fsSL https://github.com/herenickname/HeadBridge/releases/latest/download/install.sh | bash
```

The command downloads and executes the installer attached to the latest GitHub
Release. Because HeadBridge is not notarized, the installer removes Apple's
quarantine attribute from the installed `HeadBridge.app` only. That bypasses
Gatekeeper for this app. If you do not want to run a remote script unseen,
inspect it first:

```shell
curl -fsSL https://github.com/herenickname/HeadBridge/releases/latest/download/install.sh \
  -o /tmp/headbridge-install.sh
less /tmp/headbridge-install.sh
bash /tmp/headbridge-install.sh
```

### Manual installation

1. Download the app archive from the [latest GitHub Release](https://github.com/herenickname/HeadBridge/releases/latest).
2. Extract it and move `HeadBridge.app` to `/Applications`.
3. Review the source and release workflow to the degree appropriate for your threat model.
4. If macOS blocks the app because it is from an unidentified developer, remove quarantine from this bundle explicitly:

   ```shell
   sudo xattr -dr com.apple.quarantine /Applications/HeadBridge.app
   open /Applications/HeadBridge.app
   ```

5. Allow Bluetooth access and connect the headphones as a macOS audio output.

HeadBridge has no Dock icon. Open its headphones icon in the menu bar, then choose **HeadBridge Settings…** for the full settings window.

### Updating

Use **HeadBridge Settings… → Check for Updates…** for in-app updates, or run the install command again. Sparkle verifies update archives using the public key embedded in the app; this update signature is separate from Apple Developer ID signing and notarization.

## Compatibility

| Provider family | Hardware validation | Status |
| --- | --- | --- |
| Bowers & Wilkins RPC | Px7 S3, firmware `3.17.4.17` | Validated |
| Bowers & Wilkins RPC | Original Px8, RPC software `0(20.0.2.0)` | Validated on hardware; rename hidden, wear sensitivity effect not observed; bass/treble instead of five-band EQ, no True Immersion |
| Recent PX/PI models exposing the same RPC service | Not yet tested | Experimental and capability-probed |
| Sony MDR V1 | WH-1000XM3 | Validated on hardware |
| Other Sony MDR V1 models | Not yet tested | Experimental common controls |
| OPPO Enco RFCOMM | Enco Air5s, firmware `163.163.102` | Battery, noise control, spatial audio, game mode, and EQ validated on contributor hardware |
| Sony MDR V2 / Link2 | Service generation is detected | Not supported yet |
| HATOR Phoenix 2 Wireless (JieLi RCSP over BLE) | Firmware `V0.0.116`, validated on contributor hardware | ANC/Transparency, 9 EQ presets, 10-band Custom EQ, battery, RGB, microphone mute and Bluetooth-only Spatial Audio |

Firmware updates can change behavior. Please include the exact model, firmware, macOS version, and working/broken controls in a [device-support report](.github/ISSUE_TEMPLATE/device_support.yml).

## Add support for your headphones

The maintainer physically owns and tests only a Bowers & Wilkins Px7 S3 and a
Sony WH-1000XM3. I can review code for another model, but I cannot honestly
claim that it works without somebody testing it on that exact hardware.

If you want HeadBridge to support another device, the fastest path is:

1. Fork or clone this repository.
2. Open the checkout in Codex or Claude Code and select the latest capable
   coding model available to you.
3. Ask it to read [`CONTRIBUTING.md`](CONTRIBUTING.md) and
   [`docs/PROVIDERS.md`](docs/PROVIDERS.md), then adapt the closest provider or
   add a new one. Give it the exact model, firmware, and observations from your
   headphones; do not let it guess unknown protocol behavior.
4. Build HeadBridge and exercise every exposed control on the real device,
   including disconnect/reconnect and restore-on-connect.
5. Run the repository checks and open a GitHub Pull Request with the hardware
   results. A device-support issue by itself cannot make an untested model
   validated.

AI assistance is welcome, but the Pull Request author is responsible for
reviewing the resulting code and confirming its behavior on hardware. See the
[contributor workflow](CONTRIBUTING.md#ai-assisted-device-workflow) for the
full checklist.

## Features

### macOS integration

- Output selection and immediately observed Core Audio volume.
- Input devices on `Option`-click.
- Sticky Input, which restores a user-selected microphone if macOS switches it after a headset connects.
- Active-headphone battery in the menu bar: never, only below 20%, or always.
- Per-headset 24-hour, 7-day, and 30-day battery charts. While connected, one lightweight sample is stored every five minutes and retained locally for 90 days.
- Optional Launch at Login and cryptographically verified Sparkle updates from GitHub Releases.
- Per-provider restore-on-connect profiles that reapply settings after another source, such as a phone, changes them.
- A codec picker (AAC/LDAC/LHDC/LHDC V5) that restarts the link; the other
  multipoint device still negotiates its own codec.
- macOS 26 Control Center controls for active-headphone noise mode and Sticky Input.
- No continuous vendor scan while a matching Bluetooth audio output is absent.

### Bowers & Wilkins RPC

The provider targets a protocol family rather than one model. Device capabilities and command replies determine which controls are shown. Px7 S3 validation currently covers:

- ANC, pass-through, and off;
- five-band EQ and bypass;
- battery, charging state, source, codec, and sample rate;
- wear sensor, sensitivity, standby timer, quick-action button, voice prompts, and local name;
- True Immersion modes;
- optional advanced RPC values/log diagnostics, disabled by default.

Destructive operations such as factory reset, pairing-list mutation, firmware update, and DFU are intentionally not exposed.

See the independent [Bowers & Wilkins RPC wire notes](docs/BowersWilkinsRPC.md)
for transport discovery, message framing, capability probing, and contributor
safety boundaries.

### Sony MDR V1

The pure-Swift V1 stack uses `IOBluetooth` RFCOMM, incremental framing, an ACK/retry queue, and model capability profiles. WH-1000XM3 validation currently covers:

- noise cancellation, ambient sound, wind reduction, off, and ambient level where applicable;
- all WH-1000XM3 EQ presets and six manual bands, including Clear Bass;
- Surround (VPT), sound position, DSEE HX, and touch-sensor control;
- NC optimizer state and atmospheric-pressure readback;
- automatic power-off and sound-quality/stable-connection modes;
- battery, codec, and independent headset volume;
- optional one-way macOS → headphones volume synchronization (`0...30`).

See the independent [Sony MDR V1 wire notes](docs/SonyMDRV1.md) and [V2 adapter notes](docs/SonyMDRV2.md).

### OPPO Enco RFCOMM

The OPPO stack uses the buds' Bluetooth Classic RFCOMM control service with bounded framing and a model profile keyed by the product id reported over the wire. Enco Air5s validation currently covers:

- battery (left, right, and case), charging state, and connection lifecycle;
- noise cancellation, ambient, and off, with a read-back after every write;
- three noise-cancellation depths (Light, Deep, Smart), Smart's current level,
  and a selectable touch-and-hold cycle (off/ANC/ambient); continuous strength
  writes are refused by the firmware;
- fixed or head-tracking-style spatial audio (switched through the earbuds'
  direct spatial-type command), game mode, and the game-sound-effect type;
- built-in EQ presets and the custom preset stored on the earbuds;
- feature toggles for auto play/pause, dual connection, and Windows Swift Pair;
- a Hi-Res switch that forces LHDC V5 and reports when the macOS link still
  negotiates AAC, so the flag has no audible effect;
- alert volume, ring-my-earbuds, dual-device connect/disconnect/preferred, and
  gesture remapping across the 14 touch slots with every function available on
  every slot;
- a custom-EQ editor (create, update, delete a 10-band preset); the Golden
  Sound hearing-profile UI is intentionally absent because the Air5s refuses
  the hearing-test command (`0x040D`, status `01`); the three EQ presets remain;
- read-only firmware, product id, codec, wearing state, dual-connection list,
  and gesture bindings;
- restore-on-connect profiles, disconnect/reconnect, and stale-state cleanup.

Only the Air5s write table is verified; other OPPO Enco models are recognized and show battery but hide noise control until their bits are confirmed on hardware. See the [OPPO Enco RFCOMM wire notes](docs/OppoRFCOMM.md).

### HATOR Phoenix 2 Wireless

HATOR Phoenix 2 Wireless uses one authenticated BLE control connection for both Bluetooth audio and the verified JieLi USB 2.4 GHz dongle. It supports ANC/Transparency/Off, nine EQ presets and a ten-band Custom EQ editor, battery status, read-only headset volume, RGB and microphone mute; all writes are followed by readback. The headset's Spatial Audio setting is **available only when Bluetooth is the selected audio output** and is disabled and blocked for the USB dongle and wired USB. When Bluetooth audio is selected, HeadBridge automatically activates a short, completely silent audio stream on that output if no audio is playing, keeps it active through the Spatial Audio write and readback, then stops it. It never changes the default audio output or captures audio samples; when music is already playing, no extra stream is created. Spatial Audio switches optimistically in Settings and the menu bar: rapid ON/OFF taps immediately update the visible state, coalesce to the latest request, and serialize any necessary BLE writes without restarting the temporary silent stream. If verification fails or the request is cancelled, the UI returns to the last confirmed headset state. ANC/EQ and RGB/microphone commands have been tested on physical headphones with USB audio selected. The custom editor limits changes to ±12 per band; audible EQ changes through the dongle were confirmed with a controlled A/B tone test. Bluetooth Spatial Audio was verified with both normal and temporary silent playback, including rapid repeated toggles. Power cycles, dongle removal/reinsertion, physical ANC/mute notifications and restoration of differing saved settings were verified. Real out-of-range radio loss and multi-hour endurance remain untested. USB HID writes and firmware updates are not implemented. See [implementation notes](docs/HatorPhoenix2.md).

HATOR Settings and the menu-bar popover also offer a verified **Bluetooth / 2.4 GHz dongle** radio-mode selector (JieLi manufacturer field `FF/07`, values 0 and 1). It reads the physical mode, follows Mode-button notifications, and checks a fresh device readback after switching. When HATOR was the selected macOS output, HeadBridge selects the corresponding new HATOR output when available; when another output was selected, it preserves that choice even if macOS automatically selects reconnected Bluetooth audio. The Settings status displays the actual Core Audio format (sample rate and channel count); this is **not** the radio codec. HATOR supports Bluetooth SBC, AAC and LDAC, but the current negotiated codec and the dongle's proprietary over-the-air codec have not been verified through a public macOS interface. Both directions were tested end-to-end through HeadBridge with HATOR selected as the macOS default output. Both directions were also tested with Mac mini Speakers selected: the system output remained on the speakers throughout, while the headset radio switched and verified its final state. A controlled simulation of macOS unexpectedly selecting the USB HATOR output during a non-HATOR handoff confirmed that HeadBridge promptly restored the previously selected Mac speakers. Wired USB-C is now detected as a separate digital Core Audio route using USB device metadata from IOKit, without hardcoded serial numbers. All detected HATOR audio endpoints are grouped into one menu row, with wired USB-C taking priority when the cable is attached. Wired mode disables vendor controls and shows the available audio format. The cable automatically activates wired audio, but no unverified wired-mode RCSP command or USB HID control is sent.

## Known limitations

- Only the models listed as validated above have been tested on hardware, and the OPPO Enco Air5s was validated on contributor hardware rather than by the maintainer.
- Sony MDR V2/Link2 is recognized but not implemented.
- Sony volume synchronization currently flows from macOS to the headphones, not in both directions.
- Changing Sony sound-quality mode reconnects Bluetooth audio.
- The macOS Control Center extension requires macOS 26; the menu-bar app supports macOS 14 and newer.
- A provider currently owns one active control session for its protocol family. Simultaneously controlling two headphones from the same family is not yet supported.
- Common battery, connection, and noise controls flow through `HeadphoneProvider`; richer vendor controls still require a small UI registration in HeadBridge.

## Privacy

HeadBridge has no account, analytics, telemetry, or cloud sync. Headphone control happens locally over Bluetooth. Battery history includes a stable local device identifier and is stored for 90 days in `~/Library/Application Support/HeadBridge/BatteryHistory.plist`; it can be cleared from each device's settings.

Sparkle contacts GitHub Releases when update checks are enabled. Advanced diagnostic views remain local unless the user exports their contents. See [PRIVACY.md](PRIVACY.md) for details.

## Self-signed builds and security

Current public builds use the stable, project-owned **HeadBridge Self-Signed Release** identity. It is not connected to an Apple developer account, has no Apple Team Identifier, and is **not notarized by Apple**. The stable identity lets macOS recognize later HeadBridge builds as updates of the same app, so Bluetooth consent is not reset merely because the executable changed. It does not make the app Apple-trusted: macOS still quarantines a downloaded build and may refuse to launch it until quarantine is removed.

The installer verifies the ZIP checksum, bundle identifier, universal architectures, and exact public release-certificate fingerprint. It then installs `HeadBridge.app` into `/Applications` and removes quarantine from that exact bundle so macOS can launch it. This still does not establish Apple trust. Piping a network response into a shell and bypassing Gatekeeper both carry risk. The installer, public certificate, release workflow, source, and build instructions are available for inspection.

HeadBridge needs Bluetooth permission to open vendor control channels. It has no account, analytics, advertising SDK, or cloud sync. Update checks are the only routine network access; device control and battery history remain local. Security issues should be reported according to [SECURITY.md](SECURITY.md).

## Build from source

Requirements: macOS 14+ and Xcode 26 for the Control Center extension.

```shell
swift test
HEADBRIDGE_SKIP_REGISTRATION=1 ./Scripts/build-app.sh
open "dist/HeadBridge.app"
```

Omit `HEADBRIDGE_SKIP_REGISTRATION=1` when you want the local build script to register the Control Center extension. Generated products live under `.build/` and `dist/`.

The build script uses the exact HeadBridge self-signed identity when its private half is available in the maintainer's Keychain. Otherwise it deliberately falls back to an ad-hoc contributor build. It never selects an Apple Development, Distribution, or Developer ID identity.

## Architecture and contributing

Every integration conforms to `HeadphoneProvider`: it matches Core Audio devices, owns its vendor transport, publishes runtime capabilities, and implements only the commands the connected device supports. Model-specific behavior belongs in capability profiles or protocol-generation adapters, not in provider names.

Common UI is provider-driven and unknown providers receive a generic settings screen. A provider with richer controls adds its provider-owned settings/menu view through a small registration step. See [CONTRIBUTING.md](CONTRIBUTING.md) and [docs/PROVIDERS.md](docs/PROVIDERS.md) before opening a pull request.

Protocol contributions must be clean-room: document independently observed wire facts and captures, but do not copy vendor or third-party source code, assets, or decompiled implementation. Research credits are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Updates and releases

Sparkle 2 is exact-pinned through Swift Package Manager. Tagged releases are built by GitHub Actions, published to GitHub Releases, and accompanied by a signed Sparkle appcast for automatic updates. The application uses the stable HeadBridge self-signed identity and remains unnotarized; the release workflow never imports or uses an Apple signing identity.

See [docs/RELEASING.md](docs/RELEASING.md) and the [release checklist](docs/RELEASE_CHECKLIST.md) for the maintainer flow.

## License

HeadBridge is available under the [MIT License](LICENSE). Third-party notices, including the Sparkle license shipped with binary distributions, are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
