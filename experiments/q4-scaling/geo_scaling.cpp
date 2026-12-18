// Q4 scaling benchmark for GeoModel.
//
// Measures how three observables scale with the number of placed volumes N:
//   * in-memory footprint of the geometry tree (VmRSS delta, kB)
//   * on-disk .db file size (bytes)
//   * write time and read-back (load) time (seconds)
//
// across three construction variants that exercise the documented
// memory-saving techniques:
//   distinct - N unique GeoLogVol/GeoBox placed once each  (NO sharing: baseline)
//   shared   - one GeoLogVol placed N times                (reference counting / shared instancing, R-P09, R-D07)
//   serial   - one volume placed N times via GeoSerialTransformer (R-P10, R-D15)
//
// Usage:  geo_scaling <distinct|shared|serial> <N> <out.db>
// Output: one CSV row on stdout (no header):
//   variant,n,built_rss_kb,peak_rss_kb,db_bytes,write_s,load_s
//
// Each run is a fresh process, so VmRSS/VmHWM baselines are clean. The runner
// script (see flake app `q4-scaling`) sweeps variants x N and collects the CSV.

#include <cstdio>
#include <cstdlib>
#include <chrono>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <memory>
#include <string>

#include <fcntl.h>
#include <unistd.h>

#include "GeoModelKernel/GeoPhysVol.h"
#include "GeoModelKernel/GeoLogVol.h"
#include "GeoModelKernel/GeoBox.h"
#include "GeoModelKernel/GeoMaterial.h"
#include "GeoModelKernel/GeoElement.h"
#include "GeoModelKernel/GeoTransform.h"
#include "GeoModelKernel/GeoSerialTransformer.h"
#include "GeoModelKernel/GeoIntrusivePtr.h"
#include "GeoModelKernel/GeoXF.h"
#include "GeoModelKernel/GeoDefinitions.h"
#include "GeoGenericFunctions/Variable.h"

#include "GeoModelDBManager/GMDBManager.h"
#include "GeoModelWrite/WriteGeoModel.h"
#include "GeoModelRead/ReadGeoModel.h"

using namespace std::chrono;

// Read a kB field from /proc/self/status, e.g. VmRSS (current) or VmHWM (peak).
static long proc_status_kb(const char *key) {
  std::ifstream f("/proc/self/status");
  std::string line;
  const std::string k = std::string(key) + ":";
  while (std::getline(f, line)) {
    if (line.rfind(k, 0) == 0) {
      long v = 0;
      std::sscanf(line.c_str() + k.size(), "%ld", &v);
      return v;
    }
  }
  return -1;
}

int main(int argc, char **argv) {
  if (argc < 4) {
    std::fprintf(stderr, "usage: geo_scaling <distinct|shared|serial> <N> <out.db>\n");
    return 2;
  }
  const std::string variant = argv[1];
  const long n = std::strtol(argv[2], nullptr, 10);
  const std::string dbpath = argv[3];
  std::error_code ec;
  std::filesystem::remove(dbpath, ec);

  const long rss0 = proc_status_kb("VmRSS");

  // GeoModel's Read/Write print progress to stdout. Silence fd 1 for the whole
  // build/write/read section (stderr stays live for real errors), then restore
  // it just before emitting the single CSV row — so stdout carries data only.
  std::fflush(stdout);
  const int saved_stdout = dup(STDOUT_FILENO);
  const int devnull = open("/dev/null", O_WRONLY);
  dup2(devnull, STDOUT_FILENO);

  // One material, shared by all variants (material sharing is normal in GeoModel).
  auto steel = make_intrusive<GeoMaterial>("Steel", 7.87 * GeoMaterial::s_volDensity);
  auto iron = make_intrusive<GeoElement>("Iron", "Fe", 26., 55.845 * GeoElement::s_atomicDensity);
  steel->add(iron);
  steel->lock();

  // World: a large box holding the placements.
  auto worldBox = make_intrusive<GeoBox>(1.0e6, 1.0e6, 1.0e6);
  auto worldLog = make_intrusive<GeoLogVol>("World", worldBox, steel);
  PVLink world = make_intrusive<GeoPhysVol>(worldLog);

  if (variant == "distinct") {
    // No sharing: a unique shape + logical volume for every placement.
    for (long i = 0; i < n; ++i) {
      auto box = make_intrusive<GeoBox>(1.0 + 1.0e-6 * i, 1.0, 1.0);
      auto log = make_intrusive<GeoLogVol>("box_" + std::to_string(i), box, steel);
      world->add(make_intrusive<GeoTransform>(GeoTrf::TranslateX3D(2.0 * i)));
      world->add(make_intrusive<GeoPhysVol>(log));
    }
  } else if (variant == "shared") {
    // One shared logical volume (shape+material) placed N times.
    auto box = make_intrusive<GeoBox>(1.0, 1.0, 1.0);
    auto log = make_intrusive<GeoLogVol>("sharedBox", box, steel);
    for (long i = 0; i < n; ++i) {
      world->add(make_intrusive<GeoTransform>(GeoTrf::TranslateX3D(2.0 * i)));
      world->add(make_intrusive<GeoPhysVol>(log));
    }
  } else if (variant == "serial") {
    // One volume placed N times by a single GeoSerialTransformer.
    auto box = make_intrusive<GeoBox>(1.0, 1.0, 1.0);
    auto log = make_intrusive<GeoLogVol>("serialBox", box, steel);
    auto child = make_intrusive<GeoPhysVol>(log);
    GeoGenfun::Variable K;
    GeoXF::TRANSFUNCTION T = GeoXF::Pow(GeoTrf::TranslateX3D(2.0), K);
    world->add(make_intrusive<GeoSerialTransformer>(child, &T, static_cast<unsigned>(n)));
  } else {
    std::fprintf(stderr, "unknown variant: %s\n", variant.c_str());
    return 2;
  }

  const long rssBuilt = proc_status_kb("VmRSS");

  // Write to SQLite .db and time it.
  const auto t0 = steady_clock::now();
  {
    auto db = std::make_shared<GMDBManager>(dbpath);
    if (!db->checkIsDBOpen()) {
      std::fprintf(stderr, "db not open for write\n");
      return 1;
    }
    GeoModelIO::WriteGeoModel writer{*db};
    world->exec(&writer);
    writer.saveToDB();
  }
  const auto t1 = steady_clock::now();
  const double write_s = duration<double>(t1 - t0).count();

  const long db_bytes = static_cast<long>(std::filesystem::file_size(dbpath, ec));

  // Drop the in-memory tree so the read measures a cold rebuild.
  world = PVLink{};

  // Read back and time it.
  const auto t2 = steady_clock::now();
  {
    auto db = std::make_shared<GMDBManager>(dbpath);
    if (!db->checkIsDBOpen()) {
      std::fprintf(stderr, "db not open for read\n");
      return 1;
    }
    GeoModelIO::ReadGeoModel reader{db};
    PVConstLink restored = reader.buildGeoModel();
    (void)restored;
  }
  const auto t3 = steady_clock::now();
  const double load_s = duration<double>(t3 - t2).count();

  const long peak = proc_status_kb("VmHWM");

  // Restore stdout and emit exactly one CSV row.
  std::cout.flush();
  std::fflush(stdout);
  dup2(saved_stdout, STDOUT_FILENO);
  close(devnull);
  close(saved_stdout);

  std::printf("%s,%ld,%ld,%ld,%ld,%.6f,%.6f\n",
              variant.c_str(), n, rssBuilt - rss0, peak, db_bytes, write_s, load_s);
  return 0;
}
