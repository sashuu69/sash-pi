#!/usr/bin/env bash

docker run \
    --rm \
    --privileged \
    -v $(pwd):/build \
    -w /build \
    --name sash-pi-image-builder \
    debian:bookworm \
    bash src/build.sh
