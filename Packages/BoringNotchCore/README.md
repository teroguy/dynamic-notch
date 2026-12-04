# BoringNotchCore (test-only Swift package)

Unit tests for the app's pure logic. The target's source files in
`Sources/BoringNotchCore/` are **symlinks** to the real files under `boringNotch/`,
so `swift test` compiles exactly the code that ships in the app target — there is no
duplicated implementation to keep in sync.

Linked production files:

| Package file | Production source |
|---|---|
| `SppMessage.swift` | `boringNotch/Buds/Protocol/SppMessage.swift` |
| `SppFrameAssembler.swift` | `boringNotch/Buds/Protocol/SppFrameAssembler.swift` |
| `BudsMessageId.swift` | `boringNotch/Buds/Protocol/BudsMessageId.swift` |
| `CRC16.swift` | `boringNotch/Buds/Protocol/CRC16.swift` |
| `TapMixerRender.swift` | `boringNotch/managers/CoreAudioTap/TapMixerRender.swift` |
| `SnappyDecompressor.swift` | `boringNotch/managers/SnappyDecompressor.swift` |
| `LRCParser.swift` | `boringNotch/managers/LRCParser.swift` |
| `ScrollWheelMath.swift` | `boringNotch/Mouse/ScrollWheelMath.swift` |
| `AgentPresenceLogic.swift` | `boringNotch/Agents/AgentPresenceLogic.swift` |

Keep those production files platform-independent (no AppKit/SwiftUI types) and do not
move them without updating the corresponding symlink.

Run the tests:

```sh
cd Packages/BoringNotchCore
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

The package is not linked into `boringNotch.xcodeproj`; `xcodebuild` continues to
compile the same sources directly into the app target.
