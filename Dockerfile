# syntax=docker/dockerfile:1@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183
# Adapted from Phoenix phx.gen.release for the VxPipe umbrella.
FROM rust:1.99.1-slim-trixie@sha256:f6c4a35d21dbb3c89d7a8d056c193e94fc09037f2b58dd858b09c39a47dd02d7 AS rust
FROM node:26.8.1-trixie-slim@sha256:c0753125a3789977aefe869cbebccf70e3cfd7ea84ca48547458f02e4f1d7146 AS node
FROM node AS assets
WORKDIR /app
COPY package.json package-lock.json ./
COPY --parents packages/*/package.json apps/vxpipe_console/assets/package*.json ./
RUN npm ci && npm ci --prefix apps/vxpipe_console/assets
COPY packages packages
RUN npm run build

FROM hexpm/elixir:1.20.5-erlang-29.1.3-debian-trixie-20261218-slim@sha256:492a35b16b7014536cbcebbc4aa614b5845b0a733279b020d85fe6e3e833d554 AS builder
RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential git libssl-dev pkg-config python3 ca-certificates \
    && rm -rf /var/lib/apt/lists/*
COPY --from=rust /usr/local/cargo/ /usr/local/cargo/
COPY --from=rust /usr/local/rustup/ /usr/local/rustup/
ENV CARGO_HOME=/usr/local/cargo RUSTUP_HOME=/usr/local/rustup PATH="/usr/local/cargo/bin:${PATH}"
COPY --from=node /usr/local/ /usr/local/
WORKDIR /app
ENV MIX_ENV=prod
RUN mix local.hex --force && mix local.rebar --force
COPY mix.exs mix.lock VERSION ./
COPY --parents apps/*/mix.exs ./
COPY config/config.exs config/prod.exs config/
COPY bin/patch-hex-diagnostics bin/
RUN mix deps.get --only prod --check-locked && bin/patch-hex-diagnostics
RUN mix deps.compile ortex --include-children
RUN mix deps.compile --skip-umbrella-children

COPY --from=assets /app/ ./
COPY apps apps
COPY docs docs
COPY examples examples
RUN mix compile
RUN mix assets.deploy
COPY config/runtime.exs config/
COPY rel rel
RUN mix release vxpipe

# Keep all Phoenix asset URLs, sharing bytes between identical files. Remove
# build intermediates before the release ever enters a runtime layer.
WORKDIR /app/_build/prod/rel/vxpipe
RUN find lib -path '*/priv/bundlex/*' -type f \( -name '*.o' -o -name '*.a' \) -delete \
    && find lib -name '*.so' -type f -exec strip --strip-unneeded {} + \
    && hardlink --ignore-time lib \
    && printf 'nocookie' > releases/COOKIE \
    && chmod -R a+rX,go-w .

# Mix release scripts require a POSIX shell and a few commands. Preserve
# Debian package records for vulnerability scanners and license notices.
FROM debian:trixie-20261218-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979 AS tools
RUN apt-get update && apt-get install -y --no-install-recommends libsctp1 libtinfo6
RUN set -eu; \
    mkdir -p /runtime/usr/bin /runtime/var/lib/dpkg/status.d; \
    for cmd in dash mawk grep sed basename cat cut date dd dirname id mkdir od readlink; do \
      cp "/usr/bin/$cmd" /runtime/usr/bin/; \
    done; \
    ln -s dash /runtime/usr/bin/sh; \
    ln -s mawk /runtime/usr/bin/awk; \
    cp -a --parents /usr/lib/locale/C.utf8 /runtime; \
    for pkg in libc-bin coreutils dash mawk sed grep libacl1 libpcre2-8-0 libselinux1 libsctp1 libtinfo6; do \
      dpkg-query -s "$pkg" > "/runtime/var/lib/dpkg/status.d/$pkg"; \
      cp -L --parents "/usr/share/doc/$pkg/copyright" /runtime; \
      dpkg-query -L "$pkg" | grep -E '^/usr/lib/.*[.]so[.]' | xargs -r cp -a --parents -t /runtime; \
    done

FROM gcr.io/distroless/cc-debian13:nonroot@sha256:147226966a55b5d45e282d5c504872f2b0abcc2ef2a3a7eba44f8e175f872bdd
COPY --from=tools /runtime/ /
LABEL org.opencontainers.image.source="https://github.com/vxpipe/vxpipe"
WORKDIR /app
ENV LANG=C.UTF-8 ERL_CRASH_DUMP=/dev/null RELEASE_TMP=/tmp RELEASE_DISTRIBUTION=none
COPY LICENSE NOTICE ./
COPY --from=builder /app/_build/prod/rel/vxpipe/ ./
USER 65532:65532
CMD ["/app/bin/vxpipe", "start"]
