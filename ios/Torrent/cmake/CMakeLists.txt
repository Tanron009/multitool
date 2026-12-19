# Builds libtorrent and our TorrentCore.cpp together, so TorrentCore is compiled with exactly the same
# definitions libtorrent was built with (a mismatch there causes hard-to-find crashes).
# Used by ios/scripts/build-torrent-lib.sh; the options are passed on its command line.
cmake_minimum_required(VERSION 3.16)
project(rs_torrent LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

if(NOT LT_SOURCE_DIR)
  message(FATAL_ERROR "Pass -DLT_SOURCE_DIR=<libtorrent-rasterbar source folder>")
endif()

add_subdirectory("${LT_SOURCE_DIR}" libtorrent EXCLUDE_FROM_ALL)

add_library(torrentcore STATIC "${CMAKE_CURRENT_LIST_DIR}/../TorrentCore.cpp")
target_link_libraries(torrentcore PUBLIC torrent-rasterbar)
