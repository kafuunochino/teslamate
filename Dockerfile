FROM node:22-bookworm-slim AS node
FROM elixir:1.19.5-otp-28 AS builder

# Keep the Node toolchain out of the runtime and avoid configuring a
# third-party package repository just to compile the assets.
COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/npm
RUN ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
    && apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates brotli \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

RUN mix local.rebar --force && mix local.hex --force

ENV MIX_ENV=prod
WORKDIR /opt/app

COPY mix.exs mix.lock ./
RUN mix deps.get --only $MIX_ENV

COPY config/$MIX_ENV.exs config/$MIX_ENV.exs
COPY config/config.exs config/config.exs
RUN mix deps.compile

COPY assets/package.json assets/package-lock.json ./assets/
RUN npm ci --prefix ./assets --progress=false --no-audit --loglevel=error

COPY assets assets
COPY priv/static priv/static
RUN mix assets.deploy

COPY lib lib
COPY priv/repo/migrations priv/repo/migrations
COPY priv/gettext priv/gettext
COPY grafana/dashboards grafana/dashboards
COPY VERSION VERSION
ARG TESLAMATE_REVISION
ENV TESLAMATE_REVISION=${TESLAMATE_REVISION}
RUN mix compile

COPY config/runtime.exs config/runtime.exs
RUN SKIP_LOCALE_DOWNLOAD=true mix release --path /opt/built

########################################################################

FROM debian:trixie-slim AS app

ENV LANG=C.UTF-8 \
    SRTM_CACHE=/opt/app/.srtm_cache \
    HOME=/opt/app

WORKDIR $HOME

RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates \
        libodbc2 \
        libsctp1 \
        libssl3t64 \
        libstdc++6 \
        netcat-openbsd \
        tini \
        tzdata \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd --gid 10001 --system nonroot \
    && useradd  --uid 10000 --system --gid nonroot --home-dir /home/nonroot --shell /sbin/nologin nonroot \
    && chown -R nonroot:nonroot .

USER nonroot:nonroot
COPY --chown=nonroot:nonroot --chmod=555 entrypoint.sh /
COPY --from=builder --chown=nonroot:nonroot --chmod=555 /opt/built .
RUN mkdir $SRTM_CACHE

EXPOSE 3000

ENTRYPOINT ["tini", "--", "/bin/dash", "/entrypoint.sh"]
CMD ["bin/teslamate", "start"]

# The optional "single" target bundles the official signing proxy and
# receiver, without exposing keys or credentials during the image build.
FROM golang:1.26-trixie AS fleet-commands
ARG TESLA_COMMAND_REVISION=c5bdbc35ed54bd62d68b0db997c189b6fdffbf2f
WORKDIR /src
RUN git clone https://github.com/teslamotors/vehicle-command.git . \
    && git checkout --detach "$TESLA_COMMAND_REVISION" \
    && CGO_ENABLED=0 go build -p 2 -trimpath -ldflags '-s -w' -o /tesla-http-proxy ./cmd/tesla-http-proxy

FROM golang:1.26-trixie AS fleet-telemetry
ARG FLEET_TELEMETRY_REVISION=8fbaa100bd365936dab6ecbf0e2d7070c4d765cb
WORKDIR /src
RUN apt-get update && apt-get install -y --no-install-recommends libzmq3-dev libsodium-dev python3 \
    && git clone https://github.com/teslamotors/fleet-telemetry.git . \
    && git checkout --detach "$FLEET_TELEMETRY_REVISION"
COPY deployment/fleet-telemetry/timestamp_mqtt.py /tmp/
ENV CGO_ENABLED=1 GOMAXPROCS=2 GOMEMLIMIT=768MiB CGO_LDFLAGS="-lstdc++"
RUN python3 /tmp/timestamp_mqtt.py && go test -p 1 ./datastore/mqtt \
    && go build -p 1 -trimpath -ldflags '-s -w' -o /fleet-telemetry ./cmd/main.go

# Preserve the 2.1 password-file and persistence formats used by the
# existing Fleet broker. Keep the Alpine loader and its libraries private.
FROM eclipse-mosquitto@sha256:6f8d8a947c506f8a2290ec65cd4bd2bc7cb4d43fb5f6271f861cb013e2ef9797 AS fleet-mqtt
RUN set -eu; mkdir -p /opt/broker; \
    cp /usr/sbin/mosquitto /opt/broker/; \
    cp /lib/ld-musl-*.so.1 /opt/broker/loader; \
    ldd /usr/sbin/mosquitto | awk '$2 == "=>" && $3 ~ /^\/usr\/lib\// {print $3}' | \
      while read -r file; do cp -L "$file" /opt/broker/; done

FROM app AS single
USER root
RUN apt-get update && apt-get install -y --no-install-recommends \
        libzmq5 libsodium23 curl util-linux bash \
    && apt-get clean && rm -rf /var/lib/apt/lists/*
COPY --from=fleet-mqtt /opt/broker/ /opt/broker/
COPY --from=fleet-commands --chmod=555 /tesla-http-proxy /usr/local/bin/
COPY --from=fleet-telemetry --chmod=555 /fleet-telemetry /usr/local/bin/
COPY --chmod=444 deployment/single/mosquitto.conf /etc/teslamate-mqtt.conf
COPY --chmod=555 deployment/single/*.sh /usr/local/bin/
# Mosquitto resolves the broker UID while checking mounted file ownership.
RUN groupadd --gid 1883 mosquitto \
    && useradd --system --uid 1883 --gid 1883 --home-dir /mosquitto --shell /sbin/nologin mosquitto \
    && mkdir -p /mosquitto/data && chown 1883:1883 /mosquitto/data
ENV DISABLE_MQTT=true TESLAMATE_DEFAULT_PASSIVE=true TESLAMATE_ACTIVITY_ONLY=true
EXPOSE 8444
HEALTHCHECK --interval=30s --timeout=10s --start-period=90s --retries=3 CMD ["/usr/local/bin/health.sh"]
ENTRYPOINT ["tini", "--", "/usr/local/bin/start.sh"]
CMD ["bin/teslamate", "start"]

# Keep the original image contract for non-Fleet and split deployments.
FROM app AS standard
