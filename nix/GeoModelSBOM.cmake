# GeoModelSBOM.cmake — OPTIONAL CycloneDX manifest of GeoModel's *declared*
# dependencies (find_package / SetupXxx results).
#
# This is intentionally NOT the upstream cyclonedx-cmake module: that module
# pulls itself in via FetchContent, which would require a network fetch at
# configure time (forbidden in the Nix sandbox and against the task's
# constraints). Instead we emit a small, self-contained CycloneDX 1.5 document
# from the versions CMake already resolved — no network, no extra tooling.
#
# It is included only when -DGEOMODEL_SBOM=ON, runs at configure time, and has
# no effect on how any target is compiled. It writes:
#     ${CMAKE_BINARY_DIR}/sbom-cmake.cdx.json
#
# Fields emitted per component: name, version, purl and a website URL. Hashes
# are deliberately omitted (not knowable from find_package) and will show up in
# the downstream "components missing version/licence/purl" review.

include_guard(GLOBAL)

set(_sbom_comps "")

# macro (not function) so appends land in this file's scope.
macro(_sbom_add _name _version _url _purl)
  if(NOT "${_version}" STREQUAL "" AND NOT "${_version}" STREQUAL "_version-NOTFOUND")
    set(_c "{ \"type\": \"library\", \"name\": \"${_name}\", \"version\": \"${_version}\"")
    if(NOT "${_purl}" STREQUAL "")
      string(APPEND _c ", \"purl\": \"${_purl}\"")
    endif()
    if(NOT "${_url}" STREQUAL "")
      string(APPEND _c ", \"externalReferences\": [ { \"type\": \"website\", \"url\": \"${_url}\" } ]")
    endif()
    string(APPEND _c " }")
    list(APPEND _sbom_comps "${_c}")
  else()
    message(STATUS "GEOMODEL_SBOM: skipping '${_name}' (no version resolved by find_package)")
  endif()
endmacro()

# Declared dependencies of GeoModelCore + GeoModelIO (the default build).
_sbom_add("eigen"         "${Eigen3_VERSION}"        "https://eigen.tuxfamily.org"           "pkg:generic/eigen@${Eigen3_VERSION}")
_sbom_add("sqlite"        "${SQLite3_VERSION}"       "https://www.sqlite.org"                "pkg:generic/sqlite@${SQLite3_VERSION}")
_sbom_add("nlohmann_json" "${nlohmann_json_VERSION}" "https://github.com/nlohmann/json"      "pkg:github/nlohmann/json@${nlohmann_json_VERSION}")
_sbom_add("xerces-c"      "${XercesC_VERSION}"       "https://xerces.apache.org/xerces-c"    "pkg:generic/xerces-c@${XercesC_VERSION}")

list(JOIN _sbom_comps ",\n    " _sbom_comps_json)

set(_sbom_doc "{
  \"bomFormat\": \"CycloneDX\",
  \"specVersion\": \"1.5\",
  \"version\": 1,
  \"metadata\": {
    \"component\": {
      \"type\": \"application\",
      \"name\": \"GeoModel\",
      \"version\": \"${GeoModel_VERSION}\",
      \"purl\": \"pkg:generic/geomodel@${GeoModel_VERSION}\",
      \"externalReferences\": [ { \"type\": \"website\", \"url\": \"https://geomodel.web.cern.ch/\" } ]
    }
  },
  \"components\": [
    ${_sbom_comps_json}
  ]
}
")

file(WRITE "${CMAKE_BINARY_DIR}/sbom-cmake.cdx.json" "${_sbom_doc}")
message(STATUS "GEOMODEL_SBOM: wrote ${CMAKE_BINARY_DIR}/sbom-cmake.cdx.json")
