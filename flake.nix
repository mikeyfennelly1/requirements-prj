{
  description = "GeoModel — dev shell with all build dependencies (zsh-enabled)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
  };

  outputs = { self, nixpkgs }:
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
        in {
          # SciTools Understand (proprietary; packaged from a user-supplied
          # tarball via requireFile — see nix/understand.nix).
          understand = pkgs.callPackage ./nix/understand.nix { };

          # GeoModelCore + GeoModelIO (the shippable core). `nix build .#geomodel`
          inherit geomodel;

          # Declared-dependency CycloneDX SBOM. `nix build .#sbom-cmake`
          inherit sbom-cmake;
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
        in {
          sbom = { type = "app"; program = "${sbomApp}/bin/geomodel-sbom"; };
          sbom-merged = { type = "app"; program = "${mergedApp}/bin/geomodel-sbom-merged"; };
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
        });
    };
}
