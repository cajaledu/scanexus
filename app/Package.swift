// swift-tools-version:5.10
import PackageDescription

// Links a private, statically built libsane containing only the (patched) canon_dr backend.
// Build it first with ../tools/build-sane.sh (output in ../sane-local). libusb/libjpeg come from Homebrew.
let root = Context.packageDirectory + "/.."
let brew = "/opt/homebrew"
let saneSwift: [SwiftSetting] = [.unsafeFlags(["-Xcc", "-I\(root)/sane-local/include"])]
let saneLink: [LinkerSetting] = [
    .unsafeFlags(["-L\(root)/sane-local/lib", "-L\(brew)/lib", "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                  "-Xlinker", "-rpath", "-Xlinker", "\(brew)/lib"]),
    .linkedLibrary("usb-1.0"), .linkedLibrary("jpeg"),
]

let package = Package(
    name: "DRScan",
    platforms: [.macOS("27.0")],
    targets: [
        .systemLibrary(name: "CSane", path: "Sources/CSane"),
        .target(name: "ScanCore", dependencies: ["CSane"], swiftSettings: saneSwift, linkerSettings: saneLink),
        .executableTarget(name: "DRScan", dependencies: ["ScanCore"], swiftSettings: saneSwift, linkerSettings: saneLink),
        .executableTarget(name: "drscan-cli", dependencies: ["ScanCore"], swiftSettings: saneSwift, linkerSettings: saneLink),
        .testTarget(name: "ScanCoreTests", dependencies: ["ScanCore"], swiftSettings: saneSwift, linkerSettings: saneLink),
        // The app's model (scanner state, batch, saving), driven with a scanner made for the tests.
        .testTarget(name: "DRScanTests", dependencies: ["DRScan", "ScanCore"], swiftSettings: saneSwift, linkerSettings: saneLink),
    ]
)
