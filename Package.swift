// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Tackroom",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TackroomKit", targets: ["TackroomKit"]),
        .executable(name: "TackroomApp", targets: ["TackroomApp"]),
        .executable(name: "tackroom", targets: ["tackroom"]),
    ],
    targets: [
        // All logic lives here; the app and the CLI are thin shells.
        .systemLibrary(name: "CArchive"),
        .binaryTarget(
            name: "Sparkle",
            url: "https://github.com/sparkle-project/Sparkle/releases/download/2.10.1/Sparkle-for-Swift-Package-Manager.zip",
            checksum: "4c2e48a3e50ebcc2c88a58a4c7264a1a99c3c31857ce754357afb9cdb323022a"
        ),
        .target(name: "TackroomKit", dependencies: ["CArchive"]),
        .executableTarget(name: "TackroomApp", dependencies: ["TackroomKit", "Sparkle"],
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        .executableTarget(name: "tackroom", dependencies: ["TackroomKit"]),
        .testTarget(name: "TackroomKitTests", dependencies: ["TackroomKit"]),
        .testTarget(name: "TackroomAppTests", dependencies: ["TackroomApp"]),
    ]
)
