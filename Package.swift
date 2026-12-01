// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Wet Sign",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "WetSign", targets: ["WetSign"])],
    targets: [.executableTarget(name: "WetSign")]
)
