# GeoModel "shipped package" — the CMake project built as a proper Nix
# derivation so its runtime closure can be captured for an SBOM.
#
# This does NOT change *how* GeoModel is built: it uses the project's own
# CMake with the same GCC-14 pin the dev shell already requires (GeoModel
# forces -Werror and newer GCCs emit diagnostics that break the build), and it
# relies on the default build (GeoModelCore + GeoModelIO). Flip `buildAll` to
# build every sub-package (pulls in Geant4/Qt6/Coin3D/Pythia).
#
# All dependencies are resolved from the Nix `buildInputs` via find_package
# (the GEOMODEL_USE_BUILTIN_* options default OFF), so the build is offline and
# reproducible — no ExternalProject network fetches.
{ lib
, gcc14Stdenv
, cmake
, pkg-config
, eigen
, sqlite
, xercesc
, nlohmann_json
, zlib
, src
  # Build every GeoModel sub-package (visualization, FSL, GeoModelG4, …).
  # Off by default: the extra packages drag in Geant4/Qt6/Coin3D/Pythia and a
  # very large compile. Core + IO is the shippable core and gives a real
  # runtime closure.
, buildAll ? false
}:

gcc14Stdenv.mkDerivation (finalAttrs: {
  pname = "geomodel";
  version = "6.33.0";

  inherit src;

  nativeBuildInputs = [ cmake pkg-config ];

  buildInputs = [
    eigen            # header-only maths (find_package Eigen3)
    sqlite           # detector-description storage (find_package SQLite3)
    xercesc          # XML parser (SetupXercesC -> find_package XercesC REQUIRED)
    nlohmann_json    # JSON (find_package nlohmann_json REQUIRED)
    zlib             # transitive
  ];

  cmakeFlags = [
    (lib.cmakeBool "GEOMODEL_BUILD_ALL" buildAll)
    # Keep the external-content options explicit so no ExternalProject fetch is
    # ever attempted during a sandboxed build.
    (lib.cmakeBool "GEOMODEL_USE_BUILTIN_EIGEN3" false)
    (lib.cmakeBool "GEOMODEL_USE_BUILTIN_JSON" false)
    (lib.cmakeBool "GEOMODEL_USE_BUILTIN_XERCESC" false)
  ];

  doCheck = false;

  meta = with lib; {
    description = "GeoModel detector-description toolkit (Core + IO), packaged for SBOM generation";
    homepage = "https://geomodel.web.cern.ch/";
    license = licenses.asl20;
    platforms = platforms.unix;
  };
})
