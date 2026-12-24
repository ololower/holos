// swift-tools-version: 5.10
import Foundation
import PackageDescription

// TinyASR — за бажанням: scripts/fetch-deps.sh збирає його, якщо є Rust. Без нього Holos працює, лише без цього рушія
let hasTinyASR = FileManager.default.fileExists(atPath: Context.packageDirectory + "/Vendor/tinyasr.xcframework")

// Sparkle — оновлення готових збірок (scripts/fetch-deps.sh). Без нього Holos просто не оновлюється сам
let hasSparkle = FileManager.default.fileExists(atPath: Context.packageDirectory + "/Vendor/Sparkle.xcframework")

let package = Package(
    name: "Holos",
    platforms: [.macOS(.v14)],
    targets: [
        // whisper.cpp b5130 (v1.9.4), офіційний xcframework з GitHub releases
        .binaryTarget(name: "whisper", path: "Vendor/whisper.xcframework"),
        .executableTarget(
            name: "Holos",
            dependencies: ["whisper"] + (hasTinyASR ? ["CTinyASR"] : []) + (hasSparkle ? ["Sparkle"] : []),
            swiftSettings: (hasTinyASR ? [.define("TINYASR")] : []) + (hasSparkle ? [.define("SPARKLE")] : []),
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
        ),
    ] + (hasTinyASR ? [.binaryTarget(name: "CTinyASR", path: "Vendor/tinyasr.xcframework")] : [])
        + (hasSparkle ? [.binaryTarget(name: "Sparkle", path: "Vendor/Sparkle.xcframework")] : [])
)
