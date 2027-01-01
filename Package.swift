// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "NyxPlayer",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "NyxPlayer", targets: ["NyxPlayer"])],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle.git", exact: "2.11.2")
    ],
    targets: [
        .executableTarget(
            name: "NyxPlayer",
            dependencies: [.product(name: "Sparkle", package: "Sparkle")],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(name: "NyxPlayerTests", dependencies: ["NyxPlayer"])
    ]
)
