#!/usr/bin/env bash
# Builds and runs the loopback test against the libtorrent installed on this machine
# (Ubuntu/Debian:  sudo apt-get install libtorrent-rasterbar-dev g++).
set -euo pipefail
cd "$(dirname "$0")"
g++ -std=c++17 -O2 -Wall -Wextra -o /tmp/rs-loopback-test loopback_test.cpp ../TorrentCore.cpp \
  $(pkg-config --cflags --libs libtorrent-rasterbar) -pthread
/tmp/rs-loopback-test
