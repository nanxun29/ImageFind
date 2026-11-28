ARG NODE_IMAGE=docker.m.daocloud.io/library/node:22-bookworm-slim
ARG PYTHON_IMAGE=docker.m.daocloud.io/library/python:3.12-slim-bookworm
ARG PIP_INDEX_URL=https://pypi.tuna.tsinghua.edu.cn/simple
ARG NPM_REGISTRY=https://registry.npmmirror.com

FROM ${NODE_IMAGE} AS frontend-build
ARG NPM_REGISTRY
WORKDIR /src/frontend
COPY frontend/package.json frontend/package-lock.json ./
RUN npm ci --registry="$NPM_REGISTRY"
COPY frontend/ ./
RUN npm run build

# Build the pinned extension from source: old binary packages are removed
# from PostgreSQL's rolling apt pool even when their version is pinned.
FROM ${PYTHON_IMAGE} AS pgvector-build
ARG PGVECTOR_VERSION=0.8.6
ARG PGVECTOR_SOURCE_SHA256=10bf9938906e5d643bbc4a7eea104b6f57ba4898e5b76b20e60484ea1d5a7f8f
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl build-essential postgresql-server-dev-15 \
    && curl --fail --location --retry 4 --retry-all-errors \
      "https://github.com/pgvector/pgvector/archive/refs/tags/v${PGVECTOR_VERSION}.tar.gz" -o /tmp/pgvector.tar.gz \
    && printf '%s  /tmp/pgvector.tar.gz\n' "$PGVECTOR_SOURCE_SHA256" | sha256sum --check --status \
    && mkdir -p /src/pgvector && tar -xzf /tmp/pgvector.tar.gz -C /src/pgvector --strip-components=1 \
    && make -C /src/pgvector OPTFLAGS="" \
    && make -C /src/pgvector DESTDIR=/out install

FROM ${PYTHON_IMAGE} AS wheel-build
ARG PIP_INDEX_URL
WORKDIR /src
COPY pyproject.toml README.md ./
COPY backend/ ./backend/
RUN python -m pip install --no-cache-dir --index-url "$PIP_INDEX_URL" 'hatchling>=1.25,<2' \
    && python -m hatchling build -t wheel -d /wheels

FROM ${PYTHON_IMAGE}
ARG PIP_INDEX_URL
ARG DEBIAN_MIRROR=https://mirrors.tuna.tsinghua.edu.cn/debian
ARG DEBIAN_SECURITY_MIRROR=https://mirrors.tuna.tsinghua.edu.cn/debian-security
RUN sed -i \
      -e "s|http://deb.debian.org/debian-security|$DEBIAN_SECURITY_MIRROR|g" \
      -e "s|http://deb.debian.org/debian|$DEBIAN_MIRROR|g" \
      /etc/apt/sources.list /etc/apt/sources.list.d/*.sources 2>/dev/null || true \
    && mkdir -p /etc/postgresql-common \
    && printf 'create_main_cluster = false\n' >/etc/postgresql-common/createcluster.conf \
    && apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl ffmpeg postgresql-15 postgresql-client-15 rclone tini \
    && rm -rf /var/lib/apt/lists/*
COPY --from=pgvector-build /out/usr/lib/postgresql/15/lib/vector.so /usr/lib/postgresql/15/lib/vector.so
COPY --from=pgvector-build /out/usr/share/postgresql/15/extension/ /usr/share/postgresql/15/extension/
COPY requirements/runtime-core.txt /opt/imagefind/runtime-core.txt
COPY --from=wheel-build /wheels/imagefind-*.whl /opt/imagefind/
RUN python -m pip install --no-cache-dir --index-url "$PIP_INDEX_URL" \
      -r /opt/imagefind/runtime-core.txt /opt/imagefind/imagefind-*.whl \
    && useradd --system --home-dir /nonexistent --shell /usr/sbin/nologin imagefind
COPY --from=frontend-build /src/frontend/dist/ /opt/imagefind/frontend/
COPY scripts/docker-entrypoint.sh /usr/local/bin/imagefind-entrypoint
RUN chmod 0755 /usr/local/bin/imagefind-entrypoint && mkdir -p /data
ENV IMAGEFIND_DATA_DIR=/data/imagefind \
    IMAGEFIND_FRONTEND_DIR=/opt/imagefind/frontend \
    IMAGEFIND_HOST=0.0.0.0 \
    IMAGEFIND_PORT=8765 \
    IMAGEFIND_DIRECT_ACCESS=true \
    IMAGEFIND_POSTGRES_CONF=/data/postgres-client.conf \
    TZ=Asia/Shanghai
VOLUME ["/data"]
EXPOSE 8765
HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=4 \
  CMD pg_isready -h 127.0.0.1 -p 5432 -d imagefind -q \
      && curl -fsS http://127.0.0.1:8765/ >/dev/null || exit 1
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/imagefind-entrypoint"]
