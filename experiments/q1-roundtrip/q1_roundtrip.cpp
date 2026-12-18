// Q1 / R-P07 persistence round-trip test for GeoModel alignable transforms.
//
// R-P07: "When an alignable transform is written, WriteGeoModel shall store its
// default transform, without any alignment delta." This program turns that
// code-reading inference into a measurement.
//
// Test geometry (deliberately tiny, so the .db dump is readable by eye):
//   world (GeoPhysVol)
//     └── GeoAlignableTransform(default = TranslateX3D(100 mm))   [+ delta in A]
//     └── child box (GeoPhysVol)
//
// It writes THREE databases from the same geometry:
//   <stem>_delta.db      - alignable transform with a large delta applied
//   <stem>_nodelta.db    - identical geometry, NO delta applied
//   <stem>_roundtrip.db  - read <stem>_delta.db back, then write it out again
//
// The comparison (done by the runner script, run_roundtrip.sh) is:
//   1. dump(_delta) vs dump(_nodelta)   -> expect IDENTICAL  (delta never stored)
//   2. dump(_delta) vs dump(_roundtrip) -> expect IDENTICAL  (round trip stable)
// If R-P07 holds, applying a delta leaves no trace in the written file.
//
// Usage:  q1_roundtrip <out-stem>
// e.g.    q1_roundtrip /tmp/rt   ->  /tmp/rt_delta.db, /tmp/rt_nodelta.db, /tmp/rt_roundtrip.db

#include <cstdio>
#include <filesystem>
#include <memory>
#include <string>

#include "GeoModelKernel/GeoPhysVol.h"
#include "GeoModelKernel/GeoLogVol.h"
#include "GeoModelKernel/GeoBox.h"
#include "GeoModelKernel/GeoMaterial.h"
#include "GeoModelKernel/GeoElement.h"
#include "GeoModelKernel/GeoAlignableTransform.h"
#include "GeoModelKernel/GeoIntrusivePtr.h"
#include "GeoModelKernel/GeoDefinitions.h"

#include "GeoModelDBManager/GMDBManager.h"
#include "GeoModelWrite/WriteGeoModel.h"
#include "GeoModelRead/ReadGeoModel.h"

// Build the one-alignable-transform test geometry. If applyDelta is true, a
// large (5000 mm) alignment delta is applied on top of the 100 mm default.
static PVLink buildGeometry(bool applyDelta) {
  auto steel = make_intrusive<GeoMaterial>("Steel", 7.87 * GeoMaterial::s_volDensity);
  auto iron  = make_intrusive<GeoElement>("Iron", "Fe", 26., 55.845 * GeoElement::s_atomicDensity);
  steel->add(iron);
  steel->lock();

  auto worldBox = make_intrusive<GeoBox>(1.0e6, 1.0e6, 1.0e6);
  auto worldLog = make_intrusive<GeoLogVol>("World", worldBox, steel);
  PVLink world  = make_intrusive<GeoPhysVol>(worldLog);

  auto childBox = make_intrusive<GeoBox>(10.0, 10.0, 10.0);
  auto childLog = make_intrusive<GeoLogVol>("child", childBox, steel);

  // Default transform of the alignable node: translate +100 mm in X.
  const GeoTrf::Transform3D defaultXf = GeoTrf::TranslateX3D(100.0);
  auto axf = make_intrusive<GeoAlignableTransform>(defaultXf);

  if (applyDelta) {
    // A large, obvious delta. If WriteGeoModel stored it, the written transform
    // would read 100+5000 = 5100 mm instead of the 100 mm default.
    const GeoTrf::Transform3D delta = GeoTrf::TranslateX3D(5000.0);
    axf->setDelta(delta);
  }

  world->add(axf);
  world->add(make_intrusive<GeoPhysVol>(childLog));
  return world;
}

static void writeTree(const PVLink& world, const std::string& path) {
  std::error_code ec;
  std::filesystem::remove(path, ec);
  auto db = std::make_shared<GMDBManager>(path);
  if (!db->checkIsDBOpen()) {
    std::fprintf(stderr, "db not open for write: %s\n", path.c_str());
    std::exit(1);
  }
  GeoModelIO::WriteGeoModel writer{*db};
  world->exec(&writer);
  writer.saveToDB();
}

int main(int argc, char** argv) {
  if (argc < 2) {
    std::fprintf(stderr, "usage: q1_roundtrip <out-stem>\n");
    return 2;
  }
  const std::string stem = argv[1];
  const std::string dbDelta     = stem + "_delta.db";
  const std::string dbNoDelta   = stem + "_nodelta.db";
  const std::string dbRoundtrip = stem + "_roundtrip.db";

  // 1. Geometry WITH a delta applied, written to disk.
  writeTree(buildGeometry(/*applyDelta=*/true), dbDelta);

  // 2. Identical geometry WITHOUT a delta, written to disk (the control).
  writeTree(buildGeometry(/*applyDelta=*/false), dbNoDelta);

  // 3. Read the delta-applied file back, then write the restored tree out again.
  {
    auto db = std::make_shared<GMDBManager>(dbDelta);
    if (!db->checkIsDBOpen()) {
      std::fprintf(stderr, "db not open for read: %s\n", dbDelta.c_str());
      return 1;
    }
    GeoModelIO::ReadGeoModel reader{db};
    PVConstLink restored = reader.buildGeoModel();
    if (!restored) {
      std::fprintf(stderr, "read-back produced a null world\n");
      return 1;
    }
    // Restored tree is const; re-exec the writer over it.
    std::error_code ec;
    std::filesystem::remove(dbRoundtrip, ec);
    auto outdb = std::make_shared<GMDBManager>(dbRoundtrip);
    if (!outdb->checkIsDBOpen()) {
      std::fprintf(stderr, "db not open for rewrite: %s\n", dbRoundtrip.c_str());
      return 1;
    }
    GeoModelIO::WriteGeoModel writer{*outdb};
    const_cast<GeoPhysVol*>(dynamic_cast<const GeoPhysVol*>(restored.get()))->exec(&writer);
    writer.saveToDB();
  }

  std::printf("wrote:\n  %s\n  %s\n  %s\n",
              dbDelta.c_str(), dbNoDelta.c_str(), dbRoundtrip.c_str());
  return 0;
}
