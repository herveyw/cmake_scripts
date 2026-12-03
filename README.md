# cmake_scripts

Shared CMake modules for building C and C++ libraries and their host tests consistently: build
type defaults, compiler warnings and sanitizers, test framework setup, and common dependencies.

Each module is guarded with `include_guard(GLOBAL)`, so a project that includes several libraries
using these scripts loads each module once.

## Using the scripts in a project

A project finds the scripts through a small bootstrap module, `ConfigureBootstrap.cmake`, which it
keeps in its own `cmake/` directory. The bootstrap uses the first of these that applies:

1. **A copy already chosen.** If `CMAKE_SCRIPTS_DIR` is already defined, because this project
   is a subdirectory of another that has already bootstrapped or because it was given with
   `-DCMAKE_SCRIPTS_DIR=<dir>`, that copy is used.
2. **A sibling checkout.** If `../cmake_scripts` exists next to the project, it is used. This
   is the usual set-up while developing several libraries side by side.
3. **A download.** Otherwise the scripts are fetched with `FetchContent` from
   `${GIT_URL_SHARED}/cmake_scripts` into the build directory.

The project's top-level `CMakeLists.txt` then looks like this:

```cmake
cmake_minimum_required(VERSION 4.4.5)
project(mylib VERSION 1.0.0)

list(PREPEND CMAKE_MODULE_PATH ${PROJECT_SOURCE_DIR}/cmake)
include(ConfigureBootstrap)   # finds the scripts and adds them to CMAKE_MODULE_PATH
include(ConfigureBuild)       # build settings and the configure_* functions

add_library(mylib STATIC src/mylib.cpp)
configure_target_compiler(mylib)
configure_target_dependencies(mylib)
```

Copy `ConfigureBootstrap.cmake` from this repository into the project's `cmake/` directory. It
has to live in the project because it is what locates this repository.

### Choosing the git server

`GIT_URL_SHARED` is the base URL of the git server that hosts `cmake_scripts` and any shared
libraries fetched with `configure_shared_library()`; a repository's URL is `${GIT_URL_SHARED}/<name>`.
The bootstrap sets it as a cache variable, from the first of these that is set:

1. `-DGIT_URL_SHARED=<url>` on the command line or in a preset, or a parent project's value.
2. The `GIT_URL_SHARED` environment variable, for example set in a shell profile on machines
   that should use a private mirror.
3. The default in `ConfigureBootstrap.cmake`.

The value is cached when a build directory is first configured, so a later change to the
environment variable needs a new build directory or `-DGIT_URL_SHARED=<url>`. A project must not
`set(GIT_URL_SHARED ...)` itself: a normal variable hides the cache variable, so neither
override would work.

## Modules

There are two modules: `ConfigureBootstrap`, which a project copies into its own `cmake/`
directory, and `ConfigureBuild`, which it includes from this repository.

### ConfigureBootstrap

Finds the scripts as described above, sets `CMAKE_SCRIPTS_DIR`, and appends it to
`CMAKE_MODULE_PATH`. It also sets `GIT_URL_SHARED`.

### ConfigureBuild

Including `ConfigureBuild` applies these settings at once:

- **Build type.** Defaults `CMAKE_BUILD_TYPE` to `Debug` when none is given and the generator
  is single-config, and lists the standard build types for the CMake GUI.
- **Coverage option.** Declares the `BUILD_COVERAGE` option, off by default, which
  `configure_target_compiler()` uses (see below).
- **Output directories.** Executables go to `${CMAKE_BINARY_DIR}/Binaries`, shared libraries to
  `Binaries/lib` and static libraries to `Binaries/archive`.
- **Homebrew.** When `brew` is installed, appends the prefix reported by `brew --prefix`
  (normally `/opt/homebrew` on Apple silicon and `/usr/local` on Intel) to
  `CMAKE_PREFIX_PATH`, so `find_package` and `find_library` search it after any paths already
  given. The prefix is also left in `HOMEBREW_PREFIX`. If `brew --prefix` fails, a warning is
  shown and nothing is added.
- **GoogleTest module.** Includes CMake's `GoogleTest` module, for `gtest_discover_tests()`.

It also provides the functions below.

#### configure_target_compiler

`configure_target_compiler(<target>)` applies the common compiler settings to a target:

- Defines `APPLE`, `LINUX` or `WIN32` for the platform, and `CXX_COMPILER_CLANG` or
  `CXX_COMPILER_GNU` for the compiler.
- Defines `NDEBUG` in every build type except `Debug`.
- Enables AddressSanitizer in `Debug` and `RelWithDebInfo` builds.
- Enables `-Wall -Wextra`, and defines `CXX_STANDARD` as the value of `CMAKE_CXX_STANDARD` when
  that is set.
- With `BUILD_COVERAGE` set, compiles with `-fprofile-arcs -ftest-coverage` and links with
  `--coverage`, which brings in the coverage runtime.

The build-type settings use generator expressions, so they also work with multi-config
generators such as Xcode. All settings are `PRIVATE` to the target. The flags are for GCC and
clang.

#### configure_target_dependencies

`configure_target_dependencies(<target>)` links a target with the dependencies selected by
these variables, set before the call:

| Variable | Effect |
| --- | --- |
| `USES_GSL` | Links `Microsoft.GSL::GSL`, fetching the Microsoft Guidelines Support Library 4.2.0 |
| `USES_GTEST` | Links GoogleTest and GoogleMock with their `main`, fetching GoogleTest 1.18.0 |
| `USES_OPENSSL3`, `USES_OPENSSL4` | Finds OpenSSL 3 or 4 (see below) and links its `SSL` and `Crypto` libraries `PUBLIC` |

GSL and GoogleTest are fetched with `FetchContent` the first time a target needs them, so a
project that uses neither downloads neither. If a parent project already provides the
`Microsoft.GSL::GSL` or `GTest::gtest_main` target, that one is used.

#### find_openssl_backend

`find_openssl_backend(<prefix> <major>)` finds one major version of OpenSSL and creates the
imported targets `OpenSSL<major>::Crypto` and `OpenSSL<major>::SSL`, for example
`find_openssl_backend(OPENSSL3 3)`. Unlike `FindOpenSSL`, it keeps separate cache variables per
version, so a build can use OpenSSL 3 and 4 side by side. Set `OPENSSL3_ROOT_DIR` (or
`OPENSSL4_ROOT_DIR`) to where that version is installed; when Homebrew is available it defaults
to Homebrew's `openssl@3` (or `openssl@4`). Static libraries are preferred, and the configure
fails if the headers found are not the requested major version. The version found is returned
in `<prefix>_VERSION`.

#### configure_shared_library

`configure_shared_library(<target> <path> <tag>)` makes another shared library available,
unless a target of that name already exists:

- If `../<target>/CMakeLists.txt` exists next to the current source directory, that sibling
  checkout is added with `add_subdirectory`.
- Otherwise the repository at `${GIT_URL_SHARED}/<path>` is fetched at `<tag>` with
  `FetchContent`.

## Requirements

- CMake 4.4.5 or later, the version the projects using these scripts require.
- GCC or clang. `configure_target_compiler()` uses their flag syntax.
- `git`, to fetch the scripts and shared libraries.

## License

MIT No Attribution (MIT-0). See [LICENSE.md](LICENSE.md). You can copy, change and use
these scripts, including `ConfigureBootstrap.cmake` copied into your own project, without
keeping a copyright notice.
