cmake_minimum_required(VERSION 3.20)
project(intercom CXX)

# ---------------------------------------------------------------------------
# intercom — TCP echo server for NuttX (ESP32-S3, KERNEL mode).
#
# Cross-built against the NuttX export. Use a toolchain file, e.g.:
#   cmake -S . -B build \
#       -DCMAKE_TOOLCHAIN_FILE=cmake/nuttx-esp32s3.cmake \
#       -DBOOST_ROOT=/opt/src/boost/install \
#       -DNUTTX_EXPORT=/opt/src/nuttx/nuttx-export-esp32s3
# ---------------------------------------------------------------------------

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

# Boost 1.93.0, cross-built for xtensa. Headers under BOOST_ROOT/include,
# compiled libboost_system under BOOST_LIBRARYDIR.
set(BOOST_ROOT "" CACHE PATH "Boost installation prefix (cross-compiled)")
set(BOOST_LIBRARYDIR "" CACHE PATH "Boost compiled libraries directory")

if(BOOST_ROOT)
  list(APPEND CMAKE_REQUIRED_INCLUDES "${BOOST_ROOT}/include")
  add_compile_options(-I"${BOOST_ROOT}/include")
endif()

add_executable(intercom src/main.cpp)

if(BOOST_LIBRARYDIR)
  # boost::asio requires boost::system (error_code). Link the cross-built lib.
  find_library(BOOST_SYSTEM_LIB NAMES boost_system
               PATHS "${BOOST_LIBRARYDIR}" NO_DEFAULT_PATH)
  if(BOOST_SYSTEM_LIB)
    target_link_libraries(intercom PRIVATE "${BOOST_SYSTEM_LIB}")
  else()
    message(FATAL_ERROR "libboost_system not found in ${BOOST_LIBRARYDIR}")
  endif()
endif()

target_compile_definitions(intercom PRIVATE
  BOOST_ASIO_NO_DEPRECATED
  BOOST_ASIO_ENABLE_HANDLER_TRACKING=0
)
