# syntax=docker/dockerfile:1
# Build: swift:6.4 (Ubuntu 24.04). Run: plain Ubuntu 24.04 with the Swift runtime linked in
# statically; FoundationNetworking still needs libcurl at run time.
FROM swift:6.4-noble AS build
WORKDIR /src
COPY Package.swift Package.resolved ./
RUN swift package resolve
COPY Sources ./Sources
COPY Tests ./Tests
RUN swift build -c release --static-swift-stdlib --product paperless-mcp \
 && cp "$(swift build -c release --show-bin-path)/paperless-mcp" /paperless-mcp

FROM ubuntu:24.04
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates libcurl4t64 \
 && rm -rf /var/lib/apt/lists/*
COPY --from=build /paperless-mcp /usr/local/bin/paperless-mcp
# Unprivileged; the root filesystem can be mounted read-only.
USER 65532:65532
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=5s --start-period=5s CMD ["/usr/local/bin/paperless-mcp", "healthcheck"]
ENTRYPOINT ["/usr/local/bin/paperless-mcp"]
