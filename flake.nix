{
  description = "GeoModel — dev shell with all build dependencies (zsh-enabled)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

    # Org -> LaTeX -> PDF pipeline (provides `build-paper`). The upstream repo is
    # private, so it is referenced by local absolute path. It pins its own
    # nixpkgs (24.11 / TeX Live 2024) internally, so it does not follow ours.
    paper.url = "path:/home/mfennelly/projects/personal/paper-template";
  };

  outputs = { self, nixpkgs, paper }:
    let
      # Systems we provide a dev shell for.
      systems = [ "x86_64-linux" "aarch64-linux" "x86_64-darwin" "aarch64-darwin" ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f system);
    in
    {
      packages = forAllSystems (system:
        # Understand is unfree, so permit it in the pkgs set used to build it.
        let pkgs = import nixpkgs { inherit system; config.allowUnfree = true; };
          # The "shipped package": GeoModel's CMake project built as a real
          # derivation so its runtime closure can be captured. Source is pinned
          # by content hash to the exact submodule commit (3f91ab70), so the
          # build is reproducible and `nix build` needs no `?submodules=1`.
          geomodelSrc = pkgs.fetchFromGitLab {
            domain = "gitlab.cern.ch";
            owner = "GeoModelDev";
            repo = "GeoModel";
            rev = "3f91ab70fff7520caf4654d5f3e7f8e4a3e9ee8d";
            hash = "sha256-1y8bW2iIaoAjy4+7mEPxFOuQB/vvKtD6gGtUo5R7IvM=";
          };

          geomodel = pkgs.callPackage ./nix/geomodel.nix { src = geomodelSrc; };

          # CMake-side SBOM of GeoModel's *declared* dependencies. This is a
          # configure-only derivation (no compile): it runs CMake with the
          # optional nix/GeoModelSBOM.cmake module injected, which writes
          # sbom-cmake.cdx.json from the find_package results. `nix build` works
          # because this part needs no store queries.
          sbom-cmake = pkgs.gcc14Stdenv.mkDerivation {
            pname = "geomodel-sbom-cmake";
            version = "6.33.0";
            src = geomodelSrc;
            nativeBuildInputs = [ pkgs.cmake pkgs.pkg-config ];
            buildInputs = [ pkgs.eigen pkgs.sqlite pkgs.xercesc pkgs.nlohmann_json pkgs.zlib ];
            # Inject the optional module into the fetched source (submodule left
            # untouched); guarded by -DGEOMODEL_SBOM so a normal build is a no-op.
            postPatch = ''
              cp ${./nix/GeoModelSBOM.cmake} cmake/GeoModelSBOM.cmake
              cat >> CMakeLists.txt <<'EOF'

              option(GEOMODEL_SBOM "Emit sbom-cmake.cdx.json for declared dependencies" OFF)
              if(GEOMODEL_SBOM)
                include(GeoModelSBOM)
              endif()
EOF
            '';
            cmakeFlags = [ (nixpkgs.lib.cmakeBool "GEOMODEL_SBOM" true) ];
            # Configure writes the manifest; we don't need to compile anything.
            dontBuild = true;
            installPhase = ''
              runHook preInstall
              mkdir -p $out
              cp "$(find . -name sbom-cmake.cdx.json -print -quit)" "$out/sbom-cmake.cdx.json"
              runHook postInstall
            '';
          };
          # Q4 scaling benchmark: a small C++ program linked against the
          # geomodel libraries that builds N-volume geometries (three variants),
          # writes/reads them and reports memory, file size and timing. Compiled
          # with the same GCC-14 the libraries were built with.
          q4-bench = pkgs.gcc14Stdenv.mkDerivation {
            pname = "geomodel-q4-bench";
            version = "1.0";
            src = ./experiments/q4-scaling;
            dontConfigure = true;
            buildPhase = ''
              runHook preBuild
              g++ -std=c++20 -O2 geo_scaling.cpp -o geo_scaling \
                -I${geomodel}/include -I${pkgs.eigen}/include/eigen3 \
                -L${geomodel}/lib -Wl,-rpath,${geomodel}/lib \
                -lGeoModelKernel -lGeoModelWrite -lGeoModelRead \
                -lGeoModelDBManager -lGeoGenericFunctions
              runHook postBuild
            '';
            installPhase = ''
              runHook preInstall
              install -Dm755 geo_scaling $out/bin/geo_scaling
              runHook postInstall
            '';
          };
          # Q1 / R-P07 round-trip test: builds a one-alignable-transform geometry
          # with and without an alignment delta, writes both plus a read-then-
          # rewrite of the delta version. The runner app diffs the SQLite dumps
          # to show the delta is never persisted. Same GCC-14 as the libraries.
          q1-roundtrip = pkgs.gcc14Stdenv.mkDerivation {
            pname = "geomodel-q1-roundtrip";
            version = "1.0";
            src = ./experiments/q1-roundtrip;
            dontConfigure = true;
            buildPhase = ''
              runHook preBuild
              g++ -std=c++20 -O2 q1_roundtrip.cpp -o q1_roundtrip \
                -I${geomodel}/include -I${pkgs.eigen}/include/eigen3 \
                -L${geomodel}/lib -Wl,-rpath,${geomodel}/lib \
                -lGeoModelKernel -lGeoModelWrite -lGeoModelRead \
                -lGeoModelDBManager -lGeoGenericFunctions
              runHook postBuild
            '';
            installPhase = ''
              runHook preInstall
              install -Dm755 q1_roundtrip $out/bin/q1_roundtrip
              runHook postInstall
            '';
          };
        in {
          # SciTools Understand (proprietary; packaged from a user-supplied
          # tarball via requireFile — see nix/understand.nix).
          understand = pkgs.callPackage ./nix/understand.nix { };

          # GeoModelCore + GeoModelIO (the shippable core). `nix build .#geomodel`
          inherit geomodel;

          # Declared-dependency CycloneDX SBOM. `nix build .#sbom-cmake`
          inherit sbom-cmake;

          # Q4 scaling benchmark binary. `nix build .#q4-bench`
          inherit q4-bench;

          # Q1 / R-P07 round-trip test binary. `nix build .#q1-roundtrip`
          inherit q1-roundtrip;
        });

      # SBOM generation is exposed as flake *apps* (not pure packages) because
      # sbomnix must query the live Nix store to compute a runtime closure — it
      # shells out to `nix build`, which cannot run inside a pure build sandbox.
      # Tools (sbomnix, cyclonedx-cli) come from the locked nixpkgs input, so
      # versions are pinned and the output is reproducible.
      apps = forAllSystems (system:
        let
          pkgs = import nixpkgs { inherit system; };
          sbomCmake = self.packages.${system}.sbom-cmake;
          # Pass sbomnix a *flakeref* (not a bare store path) so it enriches the
          # SBOM with nixpkgs metadata (licences, CPEs). `self` is this flake's
          # locked source, so the target is reproducible.
          geomodelRef = "${self}#packages.${system}.geomodel";

          # 1) Nix runtime-closure SBOM -> sbom-nix.cdx.json
          sbomApp = pkgs.writeShellApplication {
            name = "geomodel-sbom";
            runtimeInputs = [ pkgs.sbomnix pkgs.coreutils ];
            text = ''
              outdir="''${1:-$PWD}"
              mkdir -p "$outdir"
              tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
              echo ">> sbomnix: Nix runtime-closure SBOM for:"
              echo "   ${geomodelRef}"
              sbomnix "${geomodelRef}" \
                --cdx "$outdir/sbom-nix.cdx.json" \
                --csv "$tmp/sbom.csv" \
                --spdx "$tmp/sbom.spdx.json"
              echo ">> wrote $outdir/sbom-nix.cdx.json"
            '';
          };

          # 2) Full pipeline: nix SBOM + CMake SBOM -> merge -> validate -> gap report
          mergedApp = pkgs.writeShellApplication {
            name = "geomodel-sbom-merged";
            runtimeInputs = [ pkgs.sbomnix pkgs.cyclonedx-cli pkgs.coreutils pkgs.jq ];
            text = ''
              outdir="''${1:-$PWD}"
              mkdir -p "$outdir"
              tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

              echo ">> [1/5] Nix runtime-closure SBOM (sbomnix)"
              sbomnix "${geomodelRef}" \
                --cdx "$outdir/sbom-nix.cdx.json" \
                --csv "$tmp/n.csv" --spdx "$tmp/n.spdx.json"

              echo ">> [2/5] CMake declared-dependency SBOM"
              # install (not cp): the source is a read-only store file and a
              # prior run may have left a read-only copy here; install overwrites
              # and sets a writable mode so re-runs are idempotent.
              install -m 0644 "${sbomCmake}/sbom-cmake.cdx.json" "$outdir/sbom-cmake.cdx.json"

              echo ">> [3/5] Merge (dedupe by purl / name+version) via cyclonedx-cli"
              # Normalise both inputs to a common spec version first so merge accepts them.
              cyclonedx convert --input-file "$outdir/sbom-nix.cdx.json" \
                --output-file "$tmp/a.cdx.json" --output-format json --output-version v1_5
              cyclonedx convert --input-file "$outdir/sbom-cmake.cdx.json" \
                --output-file "$tmp/b.cdx.json" --output-format json --output-version v1_5
              cyclonedx merge --input-files "$tmp/a.cdx.json" "$tmp/b.cdx.json" \
                --input-format json --output-format json --output-version v1_5 \
                --output-file "$outdir/sbom.cdx.json"

              echo ">> [4/5] Validate (cyclonedx-cli validate)"
              cyclonedx validate --input-file "$outdir/sbom.cdx.json" \
                --input-format json --input-version v1_5 --fail-on-errors

              echo ">> [5/5] Components missing version / licence / purl:"
              jq -r '
                [ .components[]? | select(((.version // "") == "") or ((.purl // "") == "") or (((.licenses // []) | length) == 0)) ]
                | if length == 0 then "   (none — every component has version, licence and purl)"
                  else (.[] | "   - " + (.name // "?")
                        + "  version=" + (if ((.version//"")=="") then "MISSING" else .version end)
                        + "  purl=" + (if ((.purl//"")=="") then "MISSING" else "ok" end)
                        + "  licence=" + (if (((.licenses//[])|length)==0) then "MISSING" else "ok" end))
                  end
              ' "$outdir/sbom.cdx.json"

              echo ">> done: $outdir/sbom.cdx.json"
            '';
          };
          # 3) Org -> LaTeX -> PDF for ./paper (template layout: paper/src/).
          # Uses the baked `build-paper` from the `paper` input, which exports
          # paper/src/main.org to paper/src/build/main.tex and compiles
          # paper/src/main.pdf (lualatex + latexmk).
          paperApp = pkgs.writeShellApplication {
            name = "build-geomodel-paper";
            runtimeInputs = [ paper.packages.${system}.build-paper ];
            text = ''
              root="''${1:-paper/src/main.org}"
              if [ ! -f "$root" ]; then
                echo "expected '$root' — run 'nix run .#paper' from the repo root" >&2
                exit 1
              fi
              build-paper "$root"
              echo ">> wrote ''${root%.org}.pdf (LaTeX in $(dirname "$root")/build/)"
            '';
          };
          # 4) Q4 scaling sweep: run the benchmark over variants x N (x repeats),
          # fresh process per point (clean RSS), collect a tidy CSV.
          q4App = pkgs.writeShellApplication {
            name = "geomodel-q4-scaling";
            runtimeInputs = [ self.packages.${system}.q4-bench pkgs.coreutils pkgs.util-linux ];
            text = ''
              outdir="''${1:-results-report}"
              mkdir -p "$outdir"
              csv="$outdir/q4_scaling.csv"
              reps="''${REPS:-3}"
              ns="''${NS:-1000 2000 5000 10000 20000 50000 100000}"
              tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

              echo "rep,variant,n,built_rss_kb,peak_rss_kb,db_bytes,write_s,load_s" > "$csv"
              for r in $(seq 1 "$reps"); do
                for v in distinct shared serial; do
                  for n in $ns; do
                    echo ">> rep $r  $v  N=$n" >&2
                    geo_scaling "$v" "$n" "$tmp/g.db" 2>/dev/null | sed "s/^/$r,/" >> "$csv"
                  done
                done
              done
              echo ">> wrote $csv ($(( $(wc -l < "$csv") - 1 )) rows)"
              echo "== median-ish preview (last repeat) =="
              { head -1 "$csv"; grep "^$reps," "$csv"; } | column -s, -t
            '';
          };
          # 5) Q4 analysis: CSV -> ISO-25023-framed stats (q4_analysis.md) and a
          # log-log figure (q4_scaling.png). Pure Python + matplotlib, pinned.
          q4Analyze = pkgs.writeShellApplication {
            name = "geomodel-q4-analyze";
            runtimeInputs = [ (pkgs.python3.withPackages (ps: [ ps.matplotlib ])) ];
            text = ''
              csv="''${1:-results-report/q4_scaling.csv}"
              if [ ! -f "$csv" ]; then
                echo "no $csv — run 'nix run .#q4-scaling' first" >&2
                exit 1
              fi
              python3 ${./experiments/q4-scaling/analyze.py} "$csv"
            '';
          };
          # 6) Q1 / R-P07 round-trip: run the test, then compare the SQLite dumps.
          # Writes a transcript to <outdir>/q1_roundtrip.txt. Exit status is 0
          # only if both expected comparisons are IDENTICAL (delta not persisted,
          # round trip stable) — so this doubles as a pass/fail check for R-P07.
          q1App = pkgs.writeShellApplication {
            name = "geomodel-q1-roundtrip";
            runtimeInputs = [ self.packages.${system}.q1-roundtrip pkgs.sqlite pkgs.diffutils pkgs.coreutils ];
            text = ''
              outdir="''${1:-results-report}"
              mkdir -p "$outdir"
              log="$outdir/q1_roundtrip.txt"
              tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
              stem="$tmp/rt"

              q1_roundtrip "$stem"

              # Normalise each dump: the dbversion/metadata row carries a build
              # timestamp and version string, which legitimately differ run to
              # run and are not part of the geometry. Strip those lines so the
              # comparison is about geometry content only (this is the "identical
              # apart from the version/timestamp header" the write-up expects).
              dump() { sqlite3 "$1" .dump | grep -vE "dbversion|INSERT INTO .?Version"; }
              dump "''${stem}_delta.db"     > "$tmp/delta.sql"
              dump "''${stem}_nodelta.db"   > "$tmp/nodelta.sql"
              dump "''${stem}_roundtrip.db" > "$tmp/roundtrip.sql"

              rc=0
              # Group redirect (not a pipe) so rc set below persists in this shell.
              {
                echo "== R-P07 round-trip test =="
                echo
                echo "Test geometry: world + 1 GeoAlignableTransform (default = TranslateX3D(100mm)) + 1 child box."
                echo "  _delta.db     : delta of TranslateX3D(5000mm) applied before write"
                echo "  _nodelta.db   : identical geometry, no delta"
                echo "  _roundtrip.db : _delta.db read back and re-written"
                echo
                echo "-- stored AlignableTransforms (delta version) --"
                sqlite3 -header -column "''${stem}_delta.db" \
                  "SELECT * FROM AlignableTransforms;" 2>/dev/null \
                  || echo "(no AlignableTransforms table - see full dump)"
                echo
                echo "-- file sizes (bytes) --"
                du -b "''${stem}"_*.db | sed "s#$tmp/##"
                echo

                echo "[1] delta vs nodelta  (expect IDENTICAL: delta never stored)"
                if diff -u "$tmp/delta.sql" "$tmp/nodelta.sql" > "$tmp/d1" ; then
                  echo "    RESULT: identical - the applied delta left no trace in the file."
                else
                  echo "    RESULT: DIFFER - delta appears to have been persisted:"
                  sed "s/^/      /" "$tmp/d1"; rc=1
                fi
                echo
                echo "[2] delta vs roundtrip (expect IDENTICAL: round trip stable)"
                if diff -u "$tmp/delta.sql" "$tmp/roundtrip.sql" > "$tmp/d2" ; then
                  echo "    RESULT: identical - read-then-rewrite reproduced the file."
                else
                  echo "    RESULT: DIFFER:"
                  sed "s/^/      /" "$tmp/d2"; rc=1
                fi
                echo
                if [ "$rc" = 0 ]; then
                  echo "R-P07 HOLDS: applying an alignment delta does not change the written geometry."
                else
                  echo "R-P07 CONTRADICTED by this run (see diffs above)."
                fi
              } > "$log"
              cat "$log"
              echo ">> wrote $log"
              exit "$rc"
            '';
          };
        in {
          sbom = { type = "app"; program = "${sbomApp}/bin/geomodel-sbom"; };
          sbom-merged = { type = "app"; program = "${mergedApp}/bin/geomodel-sbom-merged"; };
          paper = { type = "app"; program = "${paperApp}/bin/build-geomodel-paper"; };
          q4-scaling = { type = "app"; program = "${q4App}/bin/geomodel-q4-scaling"; };
          q4-analyze = { type = "app"; program = "${q4Analyze}/bin/geomodel-q4-analyze"; };
          q1-roundtrip = { type = "app"; program = "${q1App}/bin/geomodel-q1-roundtrip"; };
        });

      devShells = forAllSystems (system:
        let
          pkgs = import nixpkgs { inherit system; };

          # Understand is unfree; build it from an allowUnfree pkgs set. Only the
          # `analysis` shell pulls this in, so the default build shell is
          # unaffected.
          pkgsUnfree = import nixpkgs { inherit system; config.allowUnfree = true; };
          understand = pkgsUnfree.callPackage ./nix/understand.nix { };

          # A dedicated ZDOTDIR so the dev shell's zsh loads oh-my-zsh with the
          # alanpeabody theme, without reading (or clobbering) the user's own
          # ~/.zshrc.
          zdotdir = pkgs.writeTextDir ".zshrc" ''
            export ZSH="${pkgs.oh-my-zsh}/share/oh-my-zsh"
            ZSH_THEME="alanpeabody"

            # oh-my-zsh needs a writable cache/compdump dir; the Nix store is
            # read-only, so point it at the user's cache directory.
            export ZSH_CACHE_DIR="''${XDG_CACHE_HOME:-$HOME/.cache}/geomodel-omz"
            mkdir -p "$ZSH_CACHE_DIR"
            export ZSH_COMPDUMP="$ZSH_CACHE_DIR/zcompdump"
            export ZSH_DISABLE_COMPFIX=true

            source "$ZSH/oh-my-zsh.sh"
          '';
        in
        {
          # GeoModel builds with GCC 13/14 and forces warnings-as-errors
          # (CMAKE_COMPILE_WARNING_AS_ERROR). nixpkgs' default GCC (16) emits
          # newer diagnostics (e.g. -Wsfinae-incomplete) that break that build,
          # so pin the dev shell's compiler to GCC 14.
          default = (pkgs.mkShell.override { stdenv = pkgs.gcc14Stdenv; }) {
            # Build tools that run on the build host.
            # (The C/C++ compiler comes from the stdenv above — don't add `gcc`
            # here or it would shadow GCC 14 with the default GCC 16.)
            nativeBuildInputs = with pkgs; [
              cmake
              pkg-config
              git
              wget
              unzip
              qt6.wrapQtAppsHook # sets up the Qt6 environment for find_package(Qt6)
            ];

            # Libraries the project links against.
            buildInputs = with pkgs; [
              # --- Core ---
              eigen            # maths (header-only)
              sqlite           # detector-description storage

              # --- GeoModelTools ---
              xercesc          # XML parser
              nlohmann_json    # JSON

              # --- GeoModelVisualization (gmex) ---
              coin3d           # 3D graphics kernel
              soqt             # Qt binding for Coin3D
              libGL            # OpenGL headers/libs (GL/gl.h) — needed by Coin3D
              libGLU           # OpenGL Utility (GL/glu.h) — needed by Coin3D
              qt6.qtbase
              qt6.qt5compat
              qt6.qttools

              # --- GeoModelG4 / FullSimLight / FSL ---
              geant4           # standalone simulation
              hepmc3           # event records
              pythia           # event generation (pythia8)

              # --- Misc / transitive ---
              boost
              zlib
              hdf5
              giflib
              libtiff
            ];

            # Drop into zsh when the dev shell is entered interactively.
            shellHook = ''
              export SHELL=${pkgs.zsh}/bin/zsh

              echo "GeoModel dev shell ready."
              echo "Configure:  cmake -B build -S GeoModel -DGEOMODEL_BUILD_ALL=ON"
              echo "Build:      cmake --build build -j\$(nproc)"

              # Re-exec into an interactive zsh exactly once, and only when
              # attached to a terminal (so 'nix develop -c <cmd>' stays in bash).
              # ZDOTDIR points zsh at our oh-my-zsh config (alanpeabody theme).
              if [ -z "$GEOMODEL_IN_ZSH" ] && [ -t 1 ]; then
                export GEOMODEL_IN_ZSH=1
                export ZDOTDIR=${zdotdir}
                exec ${pkgs.zsh}/bin/zsh
              fi
            '';
          };

          # Static-analysis shell: SciTools Understand + Python, for running
          # analysis/understand_analyze.sh. Kept separate from `default` so the
          # GeoModel build shell never requires the (license-gated) Understand
          # tarball.  Enter with:  nix develop .#analysis
          analysis = pkgs.mkShell {
            packages = [
              understand       # provides `und` and `upython` on PATH
              pkgs.python3
              pkgs.git
            ];
            shellHook = ''
              echo "GeoModel analysis shell (SciTools Understand)."
              echo "Run:  ./analysis/understand_analyze.sh"
            '';
          };

          # Paper-writing shell: puts `build-paper` on PATH so the mirrored
          # template layout works via its Makefile. Enter with: nix develop .#paper
          paper = pkgs.mkShell {
            packages = [ paper.packages.${system}.build-paper ];
            shellHook = ''
              echo "GeoModel paper shell (Org -> LaTeX -> PDF)."
              echo "Build with:  cd paper/src && make   (or: nix run .#paper)"
            '';
          };
        });
    };
}
