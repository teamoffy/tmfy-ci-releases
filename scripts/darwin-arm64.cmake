set(CMAKE_SYSTEM_NAME Darwin)
set(CMAKE_SYSTEM_PROCESSOR arm64)
set(CMAKE_OSX_ARCHITECTURES arm64)
set(CMAKE_OSX_DEPLOYMENT_TARGET 13.0)
set(CMAKE_OSX_SYSROOT "$ENV{DARWIN_SYSROOT}")
# Emit final install names at link time. Rewriting a signed Mach-O during
# installation can invalidate its signature, and zstd otherwise keeps @rpath.
set(CMAKE_BUILD_WITH_INSTALL_NAME_DIR ON)
# GNU ar can archive Mach-O objects but its symbol table breaks Apple ld.
set(CMAKE_AR "/usr/lib/llvm-21/bin/llvm-ar")
set(CMAKE_RANLIB "/usr/lib/llvm-21/bin/llvm-ranlib")
set(CMAKE_ASM_COMPILER clang)
foreach(lang C CXX ASM)
  set(CMAKE_${lang}_COMPILER_TARGET "$ENV{DARWIN_TARGET}")
endforeach()

# Host build tools run on Linux. Headers and libraries must be for Darwin.
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
