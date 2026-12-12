// swift-tools-version: 5.9
import PackageDescription

// Sparkle dependency removed: it was unused by the Xcode app target and
// `from: "2.6.0"` allowed versions affected by CVE-2025-0509 / CVE-2025-10015.
// Updates are handled by UpdateChecker with codesign/spctl verification.

let package = Package(
    name: "MP3Joiner",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "MP3Joiner", targets: ["MP3Joiner"])
    ],
    targets: [
        .executableTarget(
            name: "MP3Joiner"
        )
    ]
)
