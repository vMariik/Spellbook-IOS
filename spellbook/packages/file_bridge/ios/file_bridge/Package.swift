// swift-tools-version: 5.9

import PackageDescription

let package = Package(
  name: "file_bridge",
  platforms: [
    .iOS("14.0")
  ],
  products: [
    .library(name: "file-bridge", targets: ["file_bridge"])
  ],
  dependencies: [],
  targets: [
    .target(
      name: "file_bridge",
      dependencies: []
    )
  ]
)
