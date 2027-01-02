# PinDrop

Clean-room iOS location simulation app built with SwiftUI and upstream [`jkcoxson/idevice`](https://github.com/jkcoxson/idevice) (MIT License).

## Features

- **Direct `jkcoxson/idevice` backend (MIT):** Uses upstream `idevice-ffi` directly for `RPPairing`, `RSD`, `LocationSimulation`, and on-device `pairable_host_accept` pairing—no SideInstaller forks or code.
- **Map & Controls:** Ultra-thin glass search bar with coordinate/Google Maps/Apple Maps link paste, map style cycling (Standard / Hybrid / Satellite), animated simulated location puck with heading arrow, and floating utility rail.
- **Live Teleport, Move Here & Virtual Joystick:** Choose Teleport or Move Here for map taps. Move Here automatically routes from the current simulated or device location to the tapped destination using the current speed and route settings; it is not limited to walking. You can also steer smoothly with the draggable radial joystick.
- **Routes & GPX 1.1:** Multi-stop routes following roads or walking paths, speed presets (`Walk`, `Bike`, `City`, `Highway`), stop-and-go traffic, configurable random dwell/speed ranges, loop & back-and-forth modes, natural GPS drift, and GPX import/export.
- **On-Device Pairing & External/Built-in VPN:**
  - **Free Apple certs:** Defaults to **Use External VPN (LocalDevVPN / StosVPN)** and hides built-in VPN controls/errors.
  - **Paid Apple Developer certs:** Turn off **Use External VPN** to use the embedded `TunnelProv` loopback `NEPacketTunnelProvider`.
- **Interactive Onboarding:** 4-step animated setup flow with VPN mode switch and in-onboarding pairing file import.
- **Optional Location Shield (`.mobileconfig`):** Exportable `com.apple.dnsSettings.managed` profile for `gs-loc.apple.com` and `gs-loc-cn.apple.com`.
- **Session Telemetry & Diagnostics:** Uptime, ticks sent/failed, reconnect count, last confirmation timestamp, and copy/share diagnostics.

## Requirements

- iOS 17.4+
- Developer Mode enabled (`Settings › Privacy & Security › Developer Mode`)
- An `RPPairing` pairing file (import one or pair on-device)
- Either **LocalDevVPN** / **StosVPN** (free certs) or a paid provisioning profile with `packet-tunnel-provider` (built-in `TunnelProv`)

## Building

Requires macOS with Xcode, Rust (`aarch64-apple-ios` target), and [`xcodegen`](https://github.com/yonaskolb/XcodeGen).

```bash
cd rust
IPHONEOS_DEPLOYMENT_TARGET=17.4 cargo build --release --target aarch64-apple-ios

cd ..
HDR=$(find "$HOME/.cargo/git/checkouts" -name "idevice.h" | head -n 1)
mkdir -p rust/include
cp "$HDR" rust/include/idevice.h
cat <<'EOF' > rust/include/module.modulemap
module IDevice {
    header "idevice.h"
    export *
}
EOF

xcodebuild -create-xcframework \
  -library rust/target/aarch64-apple-ios/release/libpindrop_core_ffi.a \
  -headers rust/include \
  -output IDevice.xcframework

xcodegen
xcodebuild -project PinDrop.xcodeproj -scheme PinDrop -configuration Release -sdk iphoneos -derivedDataPath dd CODE_SIGNING_ALLOWED=NO build
```

## License

Licensed under the [MIT License](LICENSE).
Third-party notice: uses [`jkcoxson/idevice`](https://github.com/jkcoxson/idevice) (Copyright 2026 Jackson Coxson, MIT License).
