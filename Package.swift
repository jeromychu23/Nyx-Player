// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "NyxPlayer",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "NyxPlayer", targets: ["NyxPlayer"])],
    targets: [
        .executableTarget(name: "NyxPlayer"),
        .testTarget(name: "NyxPlayerTests", dependencies: ["NyxPlayer"])
    ]
)
