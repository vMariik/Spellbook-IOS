// swift-tools-version: 5.9

import PackageDescription

let package = Package(
  name: "vision_ocr",
  platforms: [
    .iOS("13.0")
  ],
  products: [
    .library(name: "vision-ocr", targets: ["vision_ocr"])
  ],
  dependencies: [],
  targets: [
    .target(
      name: "vision_ocr",
      dependencies: []
    )
  ]
)
