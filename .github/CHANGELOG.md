# v1.0.0

- Initial release
- Partial parody of [ghoti](https://github.com/trevorswan11/ghoti)'s support library
  - Didn't port domain specific components

# v1.1.0

- Change naming conventions to use snake_case like the C++ standard library does already
- Add rehash support to `fixed::hash_map`
- Make transparent hashing more robust in the `fixed::hash_map` implementation

# v1.2.0

- Add non-trivial type support to arena allocator
  - Implemented with a linked list of destructors if one is needed
- Add operator literals for memory sizes in `size_literals` namespace

# v1.3.0

- Add set implementation to fixed hash containers
  - Renamed `fixed/hash_map` to `fixed/hash_table`

# v1.3.1

- Fix an issue where the package compressor could not handle directories

# v1.3.2

- Add some more utilities to the utility steps

# v1.4.0

- Add [nlohmann/json](https://github.com/nlohmann/json) as a dependency since it is a common dependency in applications
- Add the following dependencies for fuzz testing:
  - [fuzztest](https://github.com/google/fuzztest)
  - [abseil](https://github.com/abseil/abseil-cpp)
  - [re2](https://github.com/google/re2)
  - [googletest](https://github.com/google/googletest)
- A sample fuzz test was added that uses the new fuzzer harness extension
- All of these dependencies can be brought in by your `build.zig` except for fuzztest which does not work on windows
- Improved the zig side of the harness to support both Catch2 and GTest workflows

# v1.4.1

- Make fuzztest a non-lazy dependency so that it's trivial to link against it and its dependencies in applications and libraries

# v1.4.2

- Add pop_back, erase, and resize to vector alongside some utility (front, back) helpers
- Add object_at to memory
- Add DISCARD macro for (void) pattern

# v1.4.3

- Add spdlog as an installable library and link it against stdx by default

# v1.4.4

- Fix an issue where the intrumentor could segfault on actually valid frees (very uncommon)

# v1.4.5

- Flatten `std::hash` namespace into `stdx`'s root

# v1.4.6

- Add Capacity constraints on custom data structures
- Make math's `min_bits` a helper function rather than a IILE property
- Adjust `DISCARD` utility to properly deal with result types

# v1.5.0

- Adds `T[]` support in the `stdx::box` helper class
- Updates `TODO` to have an `unreachable` call to tell the compiler that control flow terminates

# v1.5.1

- Add default constructors for `box` types

# v1.5.2

- Add standard layout concept to `type_traits`

# v1.5.3

- Unrestrict `object_at` to take any type `T`
- Update `variant` to use `object_at` instead of duplicated launder + reinterpret
- Use std algorithm for fixed::vector erase

# v1.5.4

- Make `fixed::vector` and `fixed::hash_table`'s `capacity` helper a static constexpr one

# v1.5.5

- Make `stdx::crc::crc32` no longer depend on wyhash
- Make `stdx::crc::crc32` range independent assuming the values can be converted to a u32

# v1.5.6

- Add `stdx::enum_ops` namespace for easy enum operation usage without needing to pollute the namespace with `MAKE_ENUM_OPERATORS`

# v1.5.7

- Make `stdx::fixed::vector` respect trivial types
    - Use `std::fill` when growing if trivially copyable
    - Update the field without popping elements when shrinking if trivially destructible

# v1.6.0

- Make `stdx::fixed::hash_table` respect overwrite existing in map workflows
- Make `stdx::fixed::vector` constructor use copy constructor correctly
- Add `auto_` variants to hash tables for automatic rehashing

# v1.6.1

- Make `stdx::hasher` return references to self on `combine` for 'builder' pattern

# v2.0.0

- Remove template parameter from `crc::hash`
- `fixed::hash_` and `fixed::auto_hash_` no longer default to crc32 for hashing, preferring wyhash
    - All `constexpr` string hash maps must manually specify the `crc::hash` function

# v2.0.1

- Fix a bug where `crc32` would only work with contiguous ranges despite only needing an `input_range`

# v2.1.0

- Make abseil considerably easier to install
- Upgrade abseil and fuzztest versions to latest

# v2.2.0

- Add `fixed::basic_string` for dynamically allocated strings that are not resizable

# v2.2.1

- Add missing size initialization to `fixed::basic_string`

# v2.3.0

- Add CMake support and add it to CI pipeline
- Address errors in tests and library code that prevent compilation with GCC

# v2.4.0

- Add `to_lower`/`to_upper` utilities for strings

# v2.5.0

- Add curl as a linkable library on platforms that don't support kcov

# v2.5.1

- Fix an issue where lazy imports would not be bubbled up when needed

# v2.6.0

- Add function implementation to substitute `std::function` 

# v2.6.1

- Allow enum map to be default constructed when possible to support move only types more seamlessly

# v2.6.2

- Allow overriding `addFrameworkSearchPaths` in root build

# v2.6.3

- Provide a `raw` function for compact opt for unchecked access

# v2.7.0

- Provide the ability for consumers to define pre and post hooks around Catch2's launcher

# v2.7.1

- Resolve a bug where pre-init and post-init meory tracking would crash hooked programs

# v2.8.0

- Allow leak-erroring to be disabled in strapped tests and fuzz tests orchestrated by zig

# v2.8.1

- Fix an issue where the compressor would demolish permissions for unix archives when ran on windows

# v2.8.2

- Fix a diagnostic typo in opt_size assert
- Have `LOCCounter` to take in a value for the file buffer size
- Update `ankerl/unordered_dense` to v4.11.0 (latest)

# v3.0.0

- Add build helper for forcing cache misses on header-file-only changes
- Add build helper for pruning out of date files in the cache

# v3.0.1

- Fix an issue where `utils.collectFiles` would not skip dropped files correctly

# v3.0.2

- Fix the test harness slowing to a crawl under heavy allocation churn by periodically rehashing tombstones out of its live allocation table

# v3.1.0

- Add `arena_allocator`, a copyable handle that lets `arena` back standard containers via the Allocator requirements
- Allow arena allocations larger than the block size by giving them a dedicated region released on `reset`/`clear`

# v3.1.1

- Upgrade Catch2 to v3.16.1
- Update formatter requirements to LLVM v23.1.3
- Address static analysis qualms found by clangd LLVM23

# v3.1.2

- Fixed data structures now work properly with non-trivially-destructible types
    - Used to cause double free heap corruption

# v3.2.0

- Add `raw` to `stdx::detail::ref` to get the underlying pointer value
- Pin updated Catch2 hash in CMakeLists

# v3.2.1

- `stdx::function` works with non default constructible return types

# v3.3.0

- Add monadic member functions to `stdx::option`'s dispatched types
- Prevent `stdx::variant`'s helpers from silently accepting types not in the variants type set

# v3.3.1

- Make allocator default constructible for newer libstdc++ versions

# v3.4.0

- Allow prune to optionally not destroy files in the build's install prefix

# v3.5.0

- Upgrade to Zig 0.17.1

# v3.5.1

- Fixed packager for updated zig version

# v3.5.2

- The `cloc` util now reads from a file to circumvent CLI arg limitations on windows

# v3.5.3

- `prune` resolves its project and `--protect` roots before matching them against manifest paths, so roots built from a `Build.Path` protect their entries again

# v3.5.4

- Finally allow TRY macro to be used in nested expressions without raising a showing error

# v3.5.5

- The `clang-format` step now reads from a file to circumvent CLI arg limitations on windows

# v3.6.0

- Add `PROFILE_FINE_FUNCTION` to prevent consumers' profile logs from being muddied with allocations

# v3.7.0

- Improve performance of allocation harness
