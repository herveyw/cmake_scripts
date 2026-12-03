#
# Copyright (c) 2026, Hervey Wilson
# SPDX-License-Identifier: MIT-0
#
# Part of cmake_scripts. See LICENSE.md in that repository for the full license text.
#
# The common build settings for a project: build type and output directories, the Homebrew
# prefix, and the functions configure_target_compiler(), configure_target_dependencies(),
# find_openssl_backend() and configure_shared_library(). Include it after ConfigureBootstrap.
#

include_guard(GLOBAL)

include(FetchContent)
include(GoogleTest)

#
# Build type
#
# Defaults to Debug for single-config generators when no build type is given.
#
if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE "Debug" CACHE STRING "Choose the type of the build" FORCE)
    set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
        "Debug" "Release" "MinSizeRel" "RelWithDebInfo")
endif()

option(BUILD_COVERAGE "Build with code coverage instrumentation" OFF)

#
# Output directories
#
set(CMAKE_RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/Binaries/)
set(CMAKE_LIBRARY_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/Binaries/lib)
set(CMAKE_ARCHIVE_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/Binaries/archive)

#
# Homebrew
#
# Ask brew for its prefix rather than guessing it from the architecture: /opt/homebrew on Apple
# silicon, /usr/local on Intel, or wherever a custom installation lives. Appended, so a
# CMAKE_PREFIX_PATH given on the command line or by a parent project is searched first.
#
find_program(BREW_EXECUTABLE brew)

if(BREW_EXECUTABLE)
    execute_process(
        COMMAND ${BREW_EXECUTABLE} --prefix
        OUTPUT_VARIABLE HOMEBREW_PREFIX
        OUTPUT_STRIP_TRAILING_WHITESPACE
        RESULT_VARIABLE _brew_result
        ERROR_QUIET)

    if(_brew_result EQUAL 0 AND IS_DIRECTORY "${HOMEBREW_PREFIX}")
        list(APPEND CMAKE_PREFIX_PATH "${HOMEBREW_PREFIX}")
    else()
        message(WARNING "brew --prefix failed, so the Homebrew prefix is not searched")
        unset(HOMEBREW_PREFIX)
    endif()

    unset(_brew_result)
endif()

#
# configure_target_compiler(<target>)
#
# Applies the common compiler settings to a target. All settings are PRIVATE.
#
function(configure_target_compiler target)
    set(compile_definitions)

    if(APPLE)
        list(APPEND compile_definitions APPLE)
    elseif(LINUX)
        list(APPEND compile_definitions LINUX)
    elseif(WIN32)
        list(APPEND compile_definitions WIN32)
    endif()

    if(CMAKE_CXX_COMPILER_ID MATCHES "Clang$")
        list(APPEND compile_definitions CXX_COMPILER_CLANG)
    elseif(CMAKE_CXX_COMPILER_ID STREQUAL "GNU")
        list(APPEND compile_definitions CXX_COMPILER_GNU)
    endif()

    if(CMAKE_CXX_STANDARD)
        list(APPEND compile_definitions CXX_STANDARD=${CMAKE_CXX_STANDARD})
    endif()

    # Generator expressions, so multi-config generators get the right settings per configuration
    set(asan_configs "$<CONFIG:Debug,RelWithDebInfo>")

    target_compile_definitions(${target} PRIVATE
        ${compile_definitions}
        $<$<NOT:$<CONFIG:Debug>>:NDEBUG>)

    target_compile_options(${target} PRIVATE
        -Wall -Wextra
        $<${asan_configs}:-fsanitize=address>)

    target_link_options(${target} PRIVATE
        $<${asan_configs}:-fsanitize=address>)

    if(BUILD_COVERAGE)
        target_compile_options(${target} PRIVATE -fprofile-arcs -ftest-coverage)
        target_link_options(${target} PRIVATE --coverage)
    endif()
endfunction()

#
# configure_target_dependencies(<target>)
#
# Links a target with the dependencies selected by USES_GSL, USES_GTEST, USES_OPENSSL3 and
# USES_OPENSSL4, set before the call. GSL and GoogleTest are fetched the first time a target
# needs them.
#
function(configure_target_dependencies target)
    if(USES_GSL)
        _fetch_microsoft_gsl()
        target_link_libraries(${target} PRIVATE Microsoft.GSL::GSL)
    endif()

    if(USES_GTEST)
        _fetch_googletest()
        target_link_libraries(${target} PRIVATE GTest::gtest_main GTest::gmock_main)
    endif()

    # One block per crypto backend, enabled by the backend's USES_<BACKEND> flag. Each block finds
    # its crypto library itself; only the first target pays for the search.
    if(USES_OPENSSL3)
        find_openssl_backend(OPENSSL3 3)
        target_link_libraries(${target} PUBLIC OpenSSL3::SSL OpenSSL3::Crypto)
    endif()

    if(USES_OPENSSL4)
        find_openssl_backend(OPENSSL4 4)
        target_link_libraries(${target} PUBLIC OpenSSL4::SSL OpenSSL4::Crypto)
    endif()
endfunction()

# Fetches GoogleTest unless a parent project has already provided it
function(_fetch_googletest)
    if(TARGET GTest::gtest_main)
        return()
    endif()

    FetchContent_Declare(googletest
        URL https://github.com/google/googletest/archive/refs/tags/v1.18.0.zip)

    # For Windows: prevent overriding the parent project's compiler/linker settings
    set(gtest_force_shared_crt ON CACHE BOOL "" FORCE)
    FetchContent_MakeAvailable(googletest)
endfunction()

# Fetches the Microsoft Guidelines Support Library unless a parent project has already provided it
function(_fetch_microsoft_gsl)
    if(TARGET Microsoft.GSL::GSL)
        return()
    endif()

    FetchContent_Declare(GSL
        GIT_REPOSITORY "https://github.com/microsoft/GSL"
        GIT_TAG "v4.2.0"
        GIT_SHALLOW ON)
    FetchContent_MakeAvailable(GSL)
endfunction()

#
# find_openssl_backend(<prefix> <major>)
#
# Finds one major version of OpenSSL for a crypto backend and creates the imported targets
# <prefix>::Crypto and <prefix>::SSL, for example find_openssl_backend(OPENSSL3 3) creates
# OpenSSL3::Crypto and OpenSSL3::SSL.
#
# FindOpenSSL is not used because it keeps its results in one shared set of cache variables and
# target names, so two OpenSSL versions cannot be found in the same build. Here each version has
# its own cache variables, and only <prefix>_ROOT_DIR is searched: the unversioned OpenSSL in the
# default search paths (for example Homebrew's /opt/homebrew/include and /opt/homebrew/lib) may
# be a different major version.
#
# <prefix>_ROOT_DIR  Where this version of OpenSSL is installed. Defaults to the Homebrew prefix of
#                    openssl@<major> when Homebrew is available.
#
# The configure fails if the headers found are not version <major>. Static libraries are
# preferred, so the tests do not depend on a shared OpenSSL at run time.
#
# Sets <prefix>_VERSION in the caller's scope to the version found, for example 3.5.9. Calling it
# again for the same <prefix> in the same configure returns at once, with <prefix>_VERSION set.
#
function(find_openssl_backend prefix major)
    string(REGEX REPLACE "^OPENSSL" "OpenSSL" target_prefix ${prefix})

    # Already found in this configure: return the version recorded on the target
    if(TARGET ${target_prefix}::Crypto)
        get_target_property(version ${target_prefix}::Crypto OPENSSL_BACKEND_VERSION)
        set(${prefix}_VERSION ${version} PARENT_SCOPE)
        return()
    endif()

    # Default the root to Homebrew's openssl@<major>
    if(NOT ${prefix}_ROOT_DIR AND BREW_EXECUTABLE)
        execute_process(
            COMMAND ${BREW_EXECUTABLE} --prefix openssl@${major}
            OUTPUT_VARIABLE brew_prefix
            OUTPUT_STRIP_TRAILING_WHITESPACE
            RESULT_VARIABLE brew_result
            ERROR_QUIET)

        if(brew_result EQUAL 0 AND EXISTS ${brew_prefix}/include/openssl/opensslv.h)
            set(${prefix}_ROOT_DIR ${brew_prefix} CACHE PATH "Where OpenSSL ${major} is installed")
        endif()
    endif()

    if(NOT ${prefix}_ROOT_DIR)
        message(FATAL_ERROR "OpenSSL ${major} not found: set ${prefix}_ROOT_DIR to where it is installed")
    endif()

    set(root ${${prefix}_ROOT_DIR})

    # Search again if the root has changed since the last configure
    if(NOT "${root}" STREQUAL "${${prefix}_FOUND_ROOT_DIR}")
        unset(${prefix}_INCLUDE_DIR CACHE)
        unset(${prefix}_CRYPTO_LIBRARY CACHE)
        unset(${prefix}_SSL_LIBRARY CACHE)
        set(${prefix}_FOUND_ROOT_DIR ${root} CACHE INTERNAL "")
    endif()

    find_path(${prefix}_INCLUDE_DIR openssl/opensslv.h PATHS ${root}/include NO_DEFAULT_PATH)
    find_library(${prefix}_CRYPTO_LIBRARY NAMES libcrypto.a crypto PATHS ${root}/lib ${root}/lib64 NO_DEFAULT_PATH)
    find_library(${prefix}_SSL_LIBRARY NAMES libssl.a ssl PATHS ${root}/lib ${root}/lib64 NO_DEFAULT_PATH)

    if(NOT ${prefix}_INCLUDE_DIR OR NOT ${prefix}_CRYPTO_LIBRARY OR NOT ${prefix}_SSL_LIBRARY)
        message(FATAL_ERROR "OpenSSL ${major} not found under ${prefix}_ROOT_DIR=${root}")
    endif()

    # Check that the headers are the version this backend is written for
    file(STRINGS ${${prefix}_INCLUDE_DIR}/openssl/opensslv.h version_lines
        REGEX "^#[ \t]*define[ \t]+OPENSSL_VERSION_(MAJOR|MINOR|PATCH)[ \t]+[0-9]+")

    foreach(part MAJOR MINOR PATCH)
        string(REGEX MATCH "OPENSSL_VERSION_${part}[ \t]+([0-9]+)" _ "${version_lines}")
        set(version_${part} ${CMAKE_MATCH_1})
    endforeach()

    set(version "${version_MAJOR}.${version_MINOR}.${version_PATCH}")

    if(NOT version_MAJOR STREQUAL "${major}")
        message(FATAL_ERROR "${prefix}_ROOT_DIR=${root} is OpenSSL ${version}, not OpenSSL ${major}")
    endif()

    message(STATUS "Found OpenSSL ${version} for ${prefix}: ${root}")

    add_library(${target_prefix}::Crypto UNKNOWN IMPORTED GLOBAL)
    set_target_properties(${target_prefix}::Crypto PROPERTIES
        IMPORTED_LOCATION ${${prefix}_CRYPTO_LIBRARY}
        INTERFACE_INCLUDE_DIRECTORIES ${${prefix}_INCLUDE_DIR}
        OPENSSL_BACKEND_VERSION ${version})

    # A static libcrypto needs the threading and dynamic loading libraries on Linux
    if(NOT APPLE)
        find_package(Threads REQUIRED)
        set_property(TARGET ${target_prefix}::Crypto APPEND PROPERTY
            INTERFACE_LINK_LIBRARIES Threads::Threads ${CMAKE_DL_LIBS})
    endif()

    add_library(${target_prefix}::SSL UNKNOWN IMPORTED GLOBAL)
    set_target_properties(${target_prefix}::SSL PROPERTIES
        IMPORTED_LOCATION ${${prefix}_SSL_LIBRARY}
        INTERFACE_INCLUDE_DIRECTORIES ${${prefix}_INCLUDE_DIR}
        INTERFACE_LINK_LIBRARIES ${target_prefix}::Crypto)

    set(${prefix}_VERSION ${version} PARENT_SCOPE)
endfunction()

#
# configure_shared_library(<target> <path> <tag>)
#
# Makes another shared library available, unless a target of that name already exists (for
# example because a parent project added it). A sibling checkout at ../<target> is used when
# there is one; otherwise ${GIT_URL_SHARED}/<path> is fetched at <tag>.
#
function(configure_shared_library target path tag)
    if(TARGET ${target})
        return()
    endif()

    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/../${target}/CMakeLists.txt")
        add_subdirectory("${CMAKE_CURRENT_SOURCE_DIR}/../${target}" "${CMAKE_BINARY_DIR}/_deps/${target}")
    else()
        FetchContent_Declare(${target} GIT_REPOSITORY ${GIT_URL_SHARED}/${path} GIT_TAG ${tag})
        FetchContent_MakeAvailable(${target})
    endif()
endfunction()
