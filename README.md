# requirements-prj

A reproducible build and static-analysis environment for
[GeoModel](https://gitlab.cern.ch/GeoModelDev/GeoModel).

GeoModel is vendored as a git **submodule** under [`GeoModel/`](GeoModel),
pinned to commit
[`3f91ab70`](https://gitlab.cern.ch/GeoModelDev/GeoModel/-/commit/3f91ab70fff7520caf4654d5f3e7f8e4a3e9ee8d)
(`6.31.0-44-g3f91ab70`). The Nix flake (`flake.nix` / `flake.lock`) provides a
pinned toolchain so the build is reproducible.

## Clone

```bash
git clone --recurse-submodules <this-repo-url>
# or, after a plain clone:
git submodule update --init --recursive
```

## Build (Nix dev shell)

```bash
nix develop                                            # pinned GCC 14 + deps
cmake -B build -S GeoModel -DGEOMODEL_BUILD_ALL=ON
cmake --build build -j"$(nproc)"
```

## Static analysis (SciTools Understand)

See [`REPRODUCIBILITY.org`](REPRODUCIBILITY.org). In short:

```bash
nix develop .#analysis
./analysis/understand_analyze.sh        # writes CSVs to analysis/out/
```
