# Mai An Companion as a container (5.0 B.7), from the Linux bundle.
#
#   tar -xzf Mai-An-Companion-<v>-linux-<arch>.tar.gz
#   docker build -t mai-an-companion -f docker/Dockerfile .
#
# (the build context is the folder holding the unpacked mai-an-companion/).
# See docker/README.md and docker/compose.yaml for running it.
FROM debian:12-slim

# ffmpeg: analysis and AAC conversion. libusb: the phone on a USB cable
# (needs the device passed in). curl: the health check.
RUN apt-get update \
 && apt-get install -y --no-install-recommends ffmpeg libusb-1.0-0 ca-certificates curl iproute2 \
 && rm -rf /var/lib/apt/lists/*

COPY mai-an-companion /opt/mai-an-companion

# Its own user; /data holds the catalogue, settings and pairing, /music
# the songs received from the phone.
RUN useradd --uid 1000 --create-home maian \
 && mkdir -p /data /music && chown maian:maian /data /music
USER maian
# MAIAN_CONTAINER: the page leaves out what a container can't do (its own
# update, starting with the computer).
ENV MAIAN_HOME=/data MAIAN_CONTAINER=1
VOLUME ["/data", "/music"]

# Phone link 8945, control page 8946 (on 127.0.0.1: reach it from the host
# with host networking, or through an SSH tunnel), discovery 54545/udp.
EXPOSE 8945 8946 54545/udp

HEALTHCHECK --interval=1m --timeout=5s --start-period=30s \
  CMD curl -fsS -o /dev/null http://127.0.0.1:8946/ || exit 1

ENTRYPOINT ["/opt/mai-an-companion/bin/maian", "serve", "--headless"]
CMD ["--receive-dir", "/music"]
