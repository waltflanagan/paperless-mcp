// swift-tools-version: 6.2
// A Paperless-ngx MCP server: Streamable HTTP, bearer token, no delete operations.
// PaperlessAPI is generated from Sources/PaperlessAPI/openapi.json (pruned: no DELETE paths).
import PackageDescription

let package = Package(
  name: "paperless-mcp",
  platforms: [.macOS(.v15)],
  products: [
    .executable(name: "paperless-mcp", targets: ["paperless-mcp"])
  ],
  dependencies: [
    .package(url: "https://github.com/modelcontextprotocol/swift-sdk", exact: "1.0.0-rc.1"),
    .package(url: "https://github.com/apple/swift-nio", from: "2.65.0"),
    .package(url: "https://github.com/apple/swift-crypto", "3.12.0"..<"5.0.0"),
    .package(url: "https://github.com/apple/swift-openapi-generator", from: "1.6.0"),
    .package(url: "https://github.com/apple/swift-openapi-runtime", from: "1.7.0"),
    .package(url: "https://github.com/apple/swift-openapi-urlsession", from: "1.0.0"),
  ],
  targets: [
    .target(
      name: "PaperlessAPI",
      dependencies: [
        .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
        .product(name: "OpenAPIURLSession", package: "swift-openapi-urlsession"),
      ],
      plugins: [.plugin(name: "OpenAPIGenerator", package: "swift-openapi-generator")]
    ),
    .target(
      name: "PaperlessMCP",
      dependencies: [
        "PaperlessAPI",
        .product(name: "MCP", package: "swift-sdk"),
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOPosix", package: "swift-nio"),
        .product(name: "NIOHTTP1", package: "swift-nio"),
        .product(name: "Crypto", package: "swift-crypto"),
        .product(name: "_CryptoExtras", package: "swift-crypto"),
      ]
    ),
    .executableTarget(name: "paperless-mcp", dependencies: ["PaperlessMCP"]),
    .testTarget(
      name: "PaperlessMCPTests",
      dependencies: [
        "PaperlessMCP", "PaperlessAPI", .product(name: "MCP", package: "swift-sdk"),
        .product(name: "_CryptoExtras", package: "swift-crypto"),
      ]
    ),
  ]
)
