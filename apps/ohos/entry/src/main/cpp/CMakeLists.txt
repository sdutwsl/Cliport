cmake_minimum_required(VERSION 3.16)
project(cliport)
set(CMAKE_SKIP_RPATH TRUE)
add_library(cliport_ffi SHARED IMPORTED)
set_target_properties(cliport_ffi PROPERTIES IMPORTED_NO_SONAME TRUE IMPORTED_LOCATION
  "${CMAKE_CURRENT_SOURCE_DIR}/../../../libs/${OHOS_ARCH}/libcliport_ffi.so")
add_library(cliport SHARED bridge.cpp)
target_link_libraries(cliport PUBLIC libace_napi.z.so cliport_ffi)
