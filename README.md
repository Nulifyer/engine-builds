# Engine builds

Linux x86-64 builds of the inference engines [Juiced](https://github.com/Nulifyer/Juiced)
installs, one release per upstream release.

Each engine has a config in `engines/`. A config names the upstream repository and the tags
to follow. It also says how to get the builds, in one or both of two ways:

- `build`: compiled unchanged from the upstream source with `scripts/build-cmake.sh`. Each
  variant (CPU, Vulkan, one CUDA architecture or one ROCm target) becomes its own archive
  with the libraries it needs beside the binaries.
- `copy`: upstream's own release files, copied unmodified and checked against the digests
  GitHub records for them.

A release is tagged `<engine>-<upstream tag>`, such as `llama.cpp-b13046`, and holds every
variant of that upstream release with a `SHA256SUMS` file.

## Updates

The `Daily` workflow checks each engine's upstream every day and builds the newest release
that isn't here yet. To build a specific release, run the `Engine release` workflow with an
engine name and, optionally, an upstream tag.

After each release, the workflow rewrites `index.json` on the `index` branch. The file lists
the newest five releases of every engine in the shape of GitHub's releases API. Juiced reads
it to find updates, because the API's first page would hold only the busiest engines:

```
https://raw.githubusercontent.com/Nulifyer/engine-builds/index/index.json
```

The `Daily` workflow then runs `scripts/prune.sh`. It keeps the newest five releases of each
engine and every release that a version of Juiced installs, and deletes the rest. Without
`APPLY=1` the script only lists what it would delete.

## Adding an engine

Add `engines/<name>.json`. No engine name may be another's name followed by `-`, because
the index groups releases by tag prefix.

```json
{
  "upstream": "owner/repo",
  "title": "Display name",
  "tag_pattern": "^v[0-9.]+$",
  "copy": ["^asset-name-regex$"],
  "build": {
    "name": "asset-prefix",
    "targets": "cmake targets",
    "binaries": "files to ship",
    "packages": "extra apt packages",
    "licenses": "LICENSE",
    "submodules": false,
    "common_flags": "-DOPTION=ON",
    "cpu_flags": "", "vulkan_flags": "", "cuda_flags": "", "rocm_flags": "",
    "cuda_version": "13-5",
    "rocm_version": "10.2.0",
    "variants": [{"kind": "cuda", "target": "sm_120", "arch": "120a-real"}]
  }
}
```

In the flags, `{target}` becomes the variant's target, `{arch}` the CUDA architecture,
`{gpus}` the list of gfx targets in a ROCm family such as `gfx110X`, and `{number}` the
trailing number of the upstream tag. A variant's own `flags` apply to it alone.

An upstream that publishes no releases sets `"branch": "main"` instead of `tag_pattern`.
Its branch head is built and tagged `b<commit count>`.

## Licenses

The scripts in this repository are under the Apache License 2.0. Each engine keeps its own
license, which every built archive carries under `licenses/`.
