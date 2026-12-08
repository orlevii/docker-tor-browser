### Build stage
FROM jlesage/baseimage-gui:ubuntu-22.04-v4 AS builder

ARG LOCALE="en-US"

ENV TOR_VERSION_X64="16.0.3"
ENV TOR_VERSION_ARM64="17.0a1"

# automatic; passed in by Docker buildx
ARG TARGETARCH
# x64 Tor Browser official build
ENV TOR_BINARY_X64="https://archive.torproject.org/tor-package-archive/torbrowser/${TOR_VERSION_X64}/tor-browser-linux-x86_64-${TOR_VERSION_X64}.tar.xz"
ENV TOR_SIGNATURE_X64="https://archive.torproject.org/tor-package-archive/torbrowser/${TOR_VERSION_X64}/tor-browser-linux-x86_64-${TOR_VERSION_X64}.tar.xz.asc"
ENV TOR_GPG_KEY_X64="https://openpgpkey.torproject.org/.well-known/openpgpkey/torproject.org/hu/kounek7zrdx745qydx6p59t9mqjpuhdf"
ENV TOR_FINGERPRINT_X64="0xEF6E286DDA85EA2A4BA7DE684E2C6E8793298290"
# arm64 Tor Browser official build
ENV TOR_BINARY_ARM64="https://archive.torproject.org/tor-package-archive/torbrowser/${TOR_VERSION_ARM64}/tor-browser-linux-aarch64-${TOR_VERSION_ARM64}.tar.xz"
ENV TOR_SIGNATURE_ARM64="https://archive.torproject.org/tor-package-archive/torbrowser/${TOR_VERSION_ARM64}/tor-browser-linux-aarch64-${TOR_VERSION_ARM64}.tar.xz.asc"
ENV TOR_GPG_KEY_ARM64="https://openpgpkey.torproject.org/.well-known/openpgpkey/torproject.org/hu/kounek7zrdx745qydx6p59t9mqjpuhdf"
ENV TOR_FINGERPRINT_ARM64="0xEF6E286DDA85EA2A4BA7DE684E2C6E8793298290"

ARG DEBIAN_FRONTEND="noninteractive"
RUN apt-get update \
  && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    gnupg \
    gpg \
    jq \
    unzip \
    xz-utils \
  && rm -rf /var/lib/apt/lists/*

# Generate Tor onion favicons (needs curl)
ENV ONION_ICON_URL="https://raw.githubusercontent.com/DomiStyle/docker-tor-browser/master/icon.png"
RUN install_app_icon.sh "${ONION_ICON_URL}"


WORKDIR /app

RUN if [ "$TARGETARCH" = "amd64" ]; then \
      echo "Downloading Tor Browser for amd64" && \
      curl -fsSLO "${TOR_BINARY_X64}" && \
      curl -fsSLO "${TOR_SIGNATURE_X64}" && \
      echo "Verifying GPG signature for amd64" && \
      curl -fsSL "${TOR_GPG_KEY_X64}" | gpg --import - && \
      gpg --output ./tor.keyring --export "${TOR_FINGERPRINT_X64}" && \
      gpgv --keyring ./tor.keyring "${TOR_SIGNATURE_X64##*/}" "${TOR_BINARY_X64##*/}" && \
      du -sh "${TOR_BINARY_X64##*/}" "${TOR_SIGNATURE_X64##*/}" && \
      echo "Installing Tor Browser for amd64" && \
      tar --strip 1 -xvJf "${TOR_BINARY_X64##*/}" && \
      chown -R "${USER_ID}:${GROUP_ID}" /app && \
      rm "${TOR_BINARY_X64##*/}" "${TOR_SIGNATURE_X64##*/}"; \
    elif [ "$TARGETARCH" = "arm64" ]; then \
      set -x && \
      echo "Downloading Tor Browser for arm64" && \
      curl -fsSLO "${TOR_BINARY_ARM64}" && \
      curl -fsSLO "${TOR_SIGNATURE_ARM64}" && \
      echo "Verifying GPG signature for arm64" && \
      curl -fsSL "${TOR_GPG_KEY_ARM64}" | gpg --import - && \
      echo "export fingerprint" && \
      gpg --output ./tor.keyring --export "${TOR_FINGERPRINT_ARM64}" && \
      echo "verify file" && \
      gpgv --keyring ./tor.keyring "${TOR_SIGNATURE_ARM64##*/}" "${TOR_BINARY_ARM64##*/}" && \
      echo "show files" && \
      du -sh "${TOR_BINARY_ARM64##*/}" "${TOR_SIGNATURE_ARM64##*/}" && \
      echo "Installing Tor Browser for arm64" && \
      tar --strip 1 -xvJf "${TOR_BINARY_ARM64##*/}" && \
      chown -R "${USER_ID}:${GROUP_ID}" /app && \
      rm "${TOR_BINARY_ARM64##*/}" "${TOR_SIGNATURE_ARM64##*/}"; \
    else \
      echo "CRITICAL: Architecture '${TARGETARCH}' not in [amd64, arm64]" && \
      exit 1; \
    fi

# Preinstall extensions into the global distribution folder, and pre-grant them
# private-browsing access.
#
# Tor Browser runs in permanent private browsing (browser.privatebrowsing.autostart
# is true in browser/defaults/preferences/000-tor-browser.js). An extension without
# "internal:privateBrowsingAllowed" is therefore inert in every window: no toolbar
# button, no filtering. Tor Browser ships NoScript with that grant already seeded;
# anything we side-load needs the same. The store does not exist in the tarball --
# Firefox creates it on first boot -- so we create it and let Firefox merge its own
# entries in on top.
ENV UBO_ID="uBlock0@raymondhill.net"
ENV UBO_URL="https://addons.mozilla.org/firefox/downloads/latest/ublock-origin/latest.xpi"
RUN set -eu; \
    PROFILE=/app/Browser/TorBrowser/Data/Browser/profile.default; \
    PREFS="$PROFILE/extension-preferences.json"; \
    mkdir -p /app/Browser/distribution/extensions; \
    curl -sSLf -o "/app/Browser/distribution/extensions/${UBO_ID}.xpi" "${UBO_URL}"; \
    unzip -p "/app/Browser/distribution/extensions/${UBO_ID}.xpi" manifest.json \
      | jq -e '.manifest_version' > /dev/null; \
    [ -f "$PREFS" ] || echo '{}' > "$PREFS"; \
    jq --arg id "$UBO_ID" \
       '.[$id] = {permissions:["internal:privateBrowsingAllowed"],origins:[],data_collection:[]}' \
       "$PREFS" > "$PREFS.tmp"; \
    mv "$PREFS.tmp" "$PREFS"; \
    chown -R "${USER_ID}:${GROUP_ID}" /app/Browser/distribution "$PROFILE"

### Final image
FROM jlesage/baseimage-gui:ubuntu-22.04-v4

ENV APP_NAME="Tor Browser"

ENV show_output=1

ARG DEBIAN_FRONTEND="noninteractive"
# add-pkg rather than raw apt-get: it seeds the user/group database first.
# /etc/passwd is a symlink to /tmp/.passwd, which only exists at runtime, so
# systemd's postinst (pulled in by libgtk-3-0) fails at build time without it.
#
# libavcodec/libavformat/libavutil: HTML5 video. Tor Browser bundles
# libmozavcodec, which only covers VP8/VP9/Opus; H.264/AAC needs system ffmpeg.
# libpulse0: Firefox's cubeb PulseAudio backend dlopens libpulse.so.0. The
# baseimage runs a PulseAudio server (WEB_AUDIO=1) but ships no client library,
# and Firefox dropped its ALSA backend, so libasound2 alone yields no sound.
RUN add-pkg \
    file \
    libdbus-glib-1-2 \
    libgtk-3-0 \
    libx11-xcb1 \
    libxt6 \
    libasound2 \
    libpulse0 \
    libavcodec58 \
    libavformat58 \
    libavutil56

COPY --from=builder /app /app
COPY --from=builder /opt/noVNC/app/images/icons/*.png /opt/noVNC/app/images/icons/favicon.ico /opt/noVNC/app/images/icons/
COPY --from=builder /opt/noVNC/index.html /opt/noVNC/index.html

COPY browser-cfg /browser-cfg
COPY startapp.sh /startapp.sh

EXPOSE 5800
EXPOSE 5900

