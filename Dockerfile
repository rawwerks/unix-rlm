FROM ubuntu:24.04 AS bwrap-builder

# Build bubblewrap from source — overlay support requires >= 0.10.0,
# but Ubuntu 24.04 ships 0.9.0.
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        curl \
        ca-certificates \
        meson \
        gcc \
        libc6-dev \
        pkg-config \
        libcap-dev \
        xz-utils \
    && rm -rf /var/lib/apt/lists/*

RUN curl -fsSL https://github.com/containers/bubblewrap/releases/download/v0.11.0/bubblewrap-0.11.0.tar.xz \
        | tar xJ \
    && cd bubblewrap-0.11.0 \
    && meson setup _build --prefix=/usr \
    && meson compile -C _build \
    && meson install -C _build

FROM ubuntu:24.04

# Install runtime dependencies
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        bash \
        jq \
        curl \
        python3 \
        git \
        ca-certificates \
        libcap2 \
    && rm -rf /var/lib/apt/lists/*

# Install bubblewrap 0.11.0 (with overlay support)
COPY --from=bwrap-builder /usr/bin/bwrap /usr/bin/bwrap

# Create the rlm directory structure
RUN mkdir -p /rlm/tree /context

# Install rlm, llm, and shared library
COPY bin/rlm bin/llm bin/_rlm-common.sh /usr/local/bin/
RUN chmod +x /usr/local/bin/rlm /usr/local/bin/llm

# Install plugins
COPY plugins/ /usr/local/lib/rlm/plugins/
ENV RLM_PLUGINS_DIR=/usr/local/lib/rlm/plugins

ENTRYPOINT ["rlm"]
