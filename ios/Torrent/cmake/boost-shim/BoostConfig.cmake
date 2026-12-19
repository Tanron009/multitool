# Stand-in for Boost's own CMake config. libtorrent only needs Boost's headers, and the headers we build with
# (a Boost source tree after `b2 headers`) have no CMake config of their own. Newer CMake versions also no longer
# ship the old FindBoost module, so this keeps the build independent of the CMake version.
# Pass -DBoost_DIR=<this folder> -DBOOST_HEADERS_DIR=<folder that contains boost/>.
if(NOT BOOST_HEADERS_DIR)
  set(Boost_FOUND FALSE)
  set(Boost_NOT_FOUND_MESSAGE "BOOST_HEADERS_DIR is not set")
  return()
endif()
set(Boost_FOUND TRUE)
set(Boost_MAJOR_VERSION 1)
set(Boost_MINOR_VERSION 83)
set(Boost_SUBMINOR_VERSION 0)
set(Boost_VERSION "1.83.0")
set(Boost_INCLUDE_DIRS "${BOOST_HEADERS_DIR}")
if(NOT TARGET Boost::headers)
  add_library(Boost::headers INTERFACE IMPORTED)
  set_target_properties(Boost::headers PROPERTIES INTERFACE_INCLUDE_DIRECTORIES "${BOOST_HEADERS_DIR}")
endif()
if(NOT TARGET Boost::boost)
  add_library(Boost::boost INTERFACE IMPORTED)
  set_target_properties(Boost::boost PROPERTIES INTERFACE_LINK_LIBRARIES Boost::headers)
endif()
