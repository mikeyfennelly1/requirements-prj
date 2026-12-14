{
  description = "GeoModel — dev shell with all build dependencies (zsh-enabled)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs = { self, nixpkgs }:
    let
      # Systems we provide a dev shell for.
      systems = [ "x86_64-linux" "aarch64-linux" "x86_64-darwin" "aarch64-darwin" ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f system);
    in
    {
      # SciTools Understand (proprietary; packaged from a user-supplied tarball
      # via requireFile — see nix/understand.nix).
      packages = forAllSystems (system:
        # Understand is unfree, so permit it in the pkgs set used to build it.
        let pkgs = import nixpkgs { inherit system; config.allowUnfree = true; };
        in {
          understand = pkgs.callPackage ./nix/understand.nix { };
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
