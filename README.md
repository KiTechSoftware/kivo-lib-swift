# Kivo for Swift

A native Swift implementation of Kivo 1.0. The library reads and resolves Kivo documents, emits canonical Kivo, formats source, and validates native and JSON schemas. It has no Rust backend or third-party runtime dependencies.

## Requirements

Swift 5.9 or later and Swift Package Manager.

## Installation

Add the repository to your package dependencies.

```swift
.package(url: "https://github.com/KiTechSoftware/kivo-lib-swift.git", from: "0.1.0")
```

Then add the Kivo product to your target dependencies. The version above is an example for use once a release is published. Until then, use a local package path.

## Usage

```swift
import Kivo

let document = try Kivo.read("host = \"localhost\"\nport = 8080\n")
let canonical = Kivo.canonical(document)
let formatted = try Kivo.format("port=8080\n")
```

For schema validation, explicit resource authority, configurable limits, and structured diagnostics, use `Kivo.execute(_:)` with a request dictionary.

## Development

Run `swift test` for unit tests.

## License

Apache License 2.0. Unicode identifier range data is covered by the included Unicode license.
