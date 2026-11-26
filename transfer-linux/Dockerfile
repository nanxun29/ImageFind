ARG GO_VERSION=1.26.1
ARG NODE_VERSION=24
ARG BASE_REGISTRY=docker.io/library
FROM --platform=$BUILDPLATFORM ${BASE_REGISTRY}/node:${NODE_VERSION}-bookworm-slim AS web
WORKDIR /src
COPY transfer-linux/web/package*.json ./
RUN npm ci --no-audit --no-fund
COPY transfer-linux/web/ ./
RUN npm test && npm run build
RUN mkdir -p /licenses/web && find node_modules -type f \( -iname 'LICENSE' -o -iname 'LICENSE.txt' -o -iname 'LICENSE.md' -o -iname 'COPYING' \) \
    -exec sh -c 'for f do mkdir -p "/licenses/web/$(dirname "$f")"; cp "$f" "/licenses/web/$f"; done' sh {} +

FROM --platform=$TARGETPLATFORM ${BASE_REGISTRY}/golang:${GO_VERSION}-bookworm AS server
ARG TARGETARCH
RUN apt-get update && apt-get install -y --no-install-recommends cmake ca-certificates curl xz-utils \
    && rm -rf /var/lib/apt/lists/*
COPY transfer-app/android/app/src/main/cpp/libsmb2 /src/libsmb2
RUN cmake -S /src/libsmb2 -B /tmp/smb-build -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_LIBDIR=lib -DBUILD_SHARED_LIBS=ON -DENABLE_LIBKRB5=OFF \
    -DENABLE_GSSAPI=OFF -DENABLE_LIBDCERPC=OFF -DENABLE_UTILS=OFF -DENABLE_EXAMPLES=OFF \
    && cmake --build /tmp/smb-build --parallel 2 && cmake --install /tmp/smb-build \
    && ldconfig \
    && mkdir -p /licenses/libsmb2 \
    && cp /src/libsmb2/COPYING /src/libsmb2/LICENCE-LGPL-2.1.txt /src/libsmb2/IMAGEFIND_SOURCE.json /licenses/libsmb2/ \
    && tar -czf /licenses/libsmb2/corresponding-source.tar.gz -C /src libsmb2
RUN case "$TARGETARCH" in \
      amd64) arch=x64; sha=2b539cf067b2ad48e1baa5093dbaa8818b73542d1222a0ffde9dc5f2922ea62e ;; \
      arm64) arch=arm64; sha=edcc408aacce77da5223728f2eceb5e9f6dc713b8a9df934ad21e2a7f7560627 ;; \
      *) exit 2 ;; \
    esac \
    && curl -fsSL --retry 3 "https://github.com/ip7z/7zip/releases/download/26.06/7z2606-linux-${arch}.tar.xz" -o /tmp/7zip.tar.xz \
    && printf '%s  /tmp/7zip.tar.xz\n' "$sha" | sha256sum -c - \
    && mkdir -p /tmp/7zip /licenses/7zip && tar -xJf /tmp/7zip.tar.xz -C /tmp/7zip \
    && install -m 0755 /tmp/7zip/7zz /usr/local/bin/7zz \
    && cp -R /tmp/7zip/License.txt /tmp/7zip/readme.txt /licenses/7zip/ \
    && rm -rf /tmp/7zip /tmp/7zip.tar.xz
WORKDIR /src/server
COPY transfer-linux/server/go.mod transfer-linux/server/go.sum ./
RUN go mod download
COPY transfer-linux/server/ ./
ENV CGO_ENABLED=1 LD_LIBRARY_PATH=/usr/local/lib
RUN --mount=type=cache,target=/root/.cache/go-build \
    TRANSFER_TEST_7ZIP=/usr/local/bin/7zz go test ./... -count=1 -timeout 5m \
    && go build -trimpath -ldflags='-s -w' -o /out/transferd ./cmd/transferd \
    && mkdir -p /licenses/go \
    && go version -m /out/transferd > /licenses/go/modules.txt \
    && find /go/pkg/mod -type f \( -iname 'LICENSE' -o -iname 'LICENSE.txt' -o -iname 'COPYING' \) \
       -exec sh -c 'for f do p=${f#/go/pkg/mod/}; mkdir -p "/licenses/go/$(dirname "$p")"; cp "$f" "/licenses/go/$p"; done' sh {} +

FROM ${BASE_REGISTRY}/debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates imagemagick libheif1 libde265-0 \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd --gid 1000 transfer && useradd --uid 1000 --gid 1000 --no-create-home transfer \
    && mkdir -p /app/web /data /files && chown 1000:1000 /data /files
COPY --from=server /usr/local/lib/ /usr/local/lib/
RUN ldconfig
COPY --from=server /usr/local/bin/7zz /usr/local/bin/7zz
COPY --from=server /out/transferd /app/transferd
COPY --from=web /src/dist/ /app/web/
COPY --from=server /licenses/ /app/web/licenses/
COPY --from=web /licenses/web/ /app/web/licenses/web/
COPY transfer-linux/imagemagick-policy.xml /etc/ImageMagick-6/policy.xml
ENV TRANSFER_ADDR=:8080 TRANSFER_DATA_DIR=/data TRANSFER_WEB_DIR=/app/web TRANSFER_7ZIP=/usr/local/bin/7zz \
    LD_LIBRARY_PATH=/usr/local/lib MAGICK_THREAD_LIMIT=1
USER 1000:1000
WORKDIR /app
EXPOSE 8080
VOLUME ["/data"]
HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 CMD ["/app/transferd", "healthcheck"]
ENTRYPOINT ["/app/transferd"]
