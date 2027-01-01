// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "Kivo",
    products: [.library(name: "Kivo", targets: ["Kivo"])],
    targets: [
        .target(name: "Kivo", resources: [.copy("xid-ranges.json")]),
        .testTarget(name: "KivoTests", dependencies: ["Kivo"])
    ]
)
