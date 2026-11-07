cmake_minimum_required(VERSION 3.16)
project(lorachat_sim CXX)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

set(MESH_CORE_DIR ${CMAKE_CURRENT_SOURCE_DIR}/../../firmware/lorachat_fw/src/mesh_core)
file(GLOB MESH_CORE_SRC CONFIGURE_DEPENDS ${MESH_CORE_DIR}/*.cpp)

add_executable(lorachat_sim main.cpp ${MESH_CORE_SRC})
target_include_directories(lorachat_sim PRIVATE ${MESH_CORE_DIR})
target_compile_options(lorachat_sim PRIVATE -Wall -Wextra -Werror)
