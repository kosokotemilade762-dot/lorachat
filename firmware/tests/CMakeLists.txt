cmake_minimum_required(VERSION 3.16)
project(mesh_core_tests CXX)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# doctest 2.4.11 declares an old CMake minimum that CMake 4.x rejects.
set(CMAKE_POLICY_VERSION_MINIMUM 3.5)
include(FetchContent)
FetchContent_Declare(doctest
  URL https://github.com/doctest/doctest/archive/refs/tags/v2.4.11.tar.gz
  DOWNLOAD_EXTRACT_TIMESTAMP TRUE)
FetchContent_Declare(json
  URL https://github.com/nlohmann/json/releases/download/v3.11.3/json.tar.xz
  DOWNLOAD_EXTRACT_TIMESTAMP TRUE)
FetchContent_MakeAvailable(doctest json)

set(MESH_CORE_DIR ${CMAKE_CURRENT_SOURCE_DIR}/../lorachat_fw/src/mesh_core)
file(GLOB MESH_CORE_SRC CONFIGURE_DEPENDS ${MESH_CORE_DIR}/*.cpp)
add_library(mesh_core STATIC ${MESH_CORE_SRC})
target_include_directories(mesh_core PUBLIC ${MESH_CORE_DIR})
target_compile_options(mesh_core PRIVATE -Wall -Wextra -Werror)

file(GLOB TEST_SRC CONFIGURE_DEPENDS ${CMAKE_CURRENT_SOURCE_DIR}/*_test.cpp)
add_executable(mesh_core_tests test_main.cpp ${TEST_SRC})
target_link_libraries(mesh_core_tests PRIVATE mesh_core doctest::doctest nlohmann_json::nlohmann_json)
target_compile_definitions(mesh_core_tests PRIVATE
  VECTORS_PATH="${CMAKE_CURRENT_SOURCE_DIR}/../../protocol/vectors.json")

enable_testing()
add_test(NAME mesh_core_tests COMMAND mesh_core_tests)
