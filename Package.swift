// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "OpenPad",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "CLink",
            path: "Sources/CLink",
            cxxSettings: [
                .headerSearchPath("../../Vendor/link/include"),
                .headerSearchPath("../../Vendor/link/modules/asio-standalone/asio/include"),
                .define("LINK_PLATFORM_MACOSX", to: "1"),
                .unsafeFlags(["-Wno-everything"]),
            ]
        ),
        .target(
            name: "CRubberBand",
            path: "Sources/CRubberBand",
            cxxSettings: [
                .define("USE_BUILTIN_FFT"), .define("NO_THREAD_CHECKS"), .define("USE_PTHREADS"),
                .unsafeFlags(["-Wno-everything"]),
            ],
            linkerSettings: [.linkedFramework("Accelerate")]
        ),
        // The engine: MIDI, LEDs, Link, audio + stretch, config, library. No AppKit / WebKit.
        .target(
            name: "OpenPadCore",
            dependencies: ["CLink", "CRubberBand"],
            path: "Sources/OpenPadCore",
            linkerSettings: [
                .linkedFramework("CoreMIDI"), .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"), .linkedFramework("AudioToolbox"),
            ]
        ),
        // Headless engine tests (fake controller over virtual MIDI ports).
        .executableTarget(name: "openpad-test", dependencies: ["OpenPadCore"], path: "Sources/openpad-test"),
        // The app: a thin window (WKWebView) over the engine.
        .executableTarget(
            name: "OpenPad",
            dependencies: ["OpenPadCore"],
            path: "Sources/OpenPad",
            linkerSettings: [.linkedFramework("WebKit"), .linkedFramework("AppKit")]
        ),
    ],
    cxxLanguageStandard: .cxx17
)
