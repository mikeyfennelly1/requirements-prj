#!/usr/bin/env upython
"""
Extract class coupling, function complexity and dependency edges from an
Understand database, restricted to GeoModelKernel and GeoModelIO.

Run with the Understand-bundled interpreter (so the `understand` module and its
native library are importable):

    upython understand_report.py <project.und> <outdir> <root1> [root2 ...]

`upython` ships inside the Understand install. If you prefer the system Python,
set PYTHONPATH to Understand's `.../bin/linux64/Python` directory first.

Metric IDs used below are Understand's standard names; see
https://docs.scitools.com/pdf/metrics.pdf
"""

import csv
import os
import sys

try:
    import understand
except ImportError:
    sys.exit(
        "ERROR: could not import the 'understand' module.\n"
        "Run this script with Understand's bundled 'upython', or point "
        "PYTHONPATH at <understand>/bin/linux64/Python."
    )

# --- Metrics we care about -------------------------------------------------
CLASS_METRICS = [
    "CountClassBase",        # number of base classes
    "CountClassDerived",     # number of derived classes
    "CountClassCoupled",     # CBO (Chidamber & Kemerer coupling between objects)
    "CountDeclMethod",       # declared methods
    "CountDeclMethodAll",    # inherited + declared methods
    "PercentLackOfCohesion", # LCOM
    "MaxInheritanceTree",    # DIT (depth of inheritance tree)
]
FUNCTION_METRICS = [
    "Cyclomatic",            # McCabe cyclomatic complexity
    "CyclomaticModified",
    "CyclomaticStrict",
    "Essential",             # essential complexity
    "CountPath",             # number of unique execution paths
    "MaxNesting",            # deepest nesting
    "CountInput",            # fan-in
    "CountOutput",           # fan-out
    "CountLineCode",         # lines of code
]


def entity_file(ent):
    """Best-effort source file an entity is defined/declared in."""
    for kind in ("definein", "declarein", "spec", "body"):
        ref = ent.ref(kind)
        if ref:
            return ref.file().longname()
    # files themselves
    try:
        return ent.longname()
    except Exception:
        return None


def package_of(path, roots):
    """Return the matching root (package) for a path, or None if outside."""
    if not path:
        return None
    for name, root in roots.items():
        if os.path.abspath(path).startswith(root):
            return name
    return None


def metrics(ent, ids):
    """Fetch metrics, tolerating ones a given entity doesn't support."""
    try:
        vals = ent.metric(ids)
    except Exception:
        vals = {}
    return {m: vals.get(m) for m in ids}


def main():
    if len(sys.argv) < 4:
        sys.exit("usage: understand_report.py <project.und> <outdir> <root1> [root2 ...]")

    db_path, outdir = sys.argv[1], sys.argv[2]
    root_dirs = [os.path.abspath(r) for r in sys.argv[3:]]
    # Map each root to a short package label from its directory name.
    roots = {os.path.basename(r.rstrip("/")): r for r in root_dirs}
    os.makedirs(outdir, exist_ok=True)

    db = understand.open(db_path)

    # ---- 1. Class coupling --------------------------------------------------
    classes_csv = os.path.join(outdir, "class_coupling.csv")
    n_classes = 0
    with open(classes_csv, "w", newline="") as fh:
        w = csv.writer(fh)
        w.writerow(["package", "class", "file"] + CLASS_METRICS)
        for ent in db.ents("class ~unknown ~unresolved ~template"):
            f = entity_file(ent)
            pkg = package_of(f, roots)
            if pkg is None:
                continue
            m = metrics(ent, CLASS_METRICS)
            w.writerow([pkg, ent.longname(), f] + [m[k] for k in CLASS_METRICS])
            n_classes += 1

    # ---- 2. Function complexity --------------------------------------------
    funcs_csv = os.path.join(outdir, "function_complexity.csv")
    n_funcs = 0
    with open(funcs_csv, "w", newline="") as fh:
        w = csv.writer(fh)
        w.writerow(["package", "function", "file"] + FUNCTION_METRICS)
        for ent in db.ents("function ~unknown ~unresolved"):
            f = entity_file(ent)
            pkg = package_of(f, roots)
            if pkg is None:
                continue
            m = metrics(ent, FUNCTION_METRICS)
            # skip pure declarations with no body metrics
            if m.get("Cyclomatic") is None and m.get("CountLineCode") is None:
                continue
            w.writerow([pkg, ent.longname(), f] + [m[k] for k in FUNCTION_METRICS])
            n_funcs += 1

    # ---- 3. Dependency edges (file level) ----------------------------------
    deps_csv = os.path.join(outdir, "file_dependencies.csv")
    cross = {}  # (from_pkg, to_pkg) -> edge count
    n_edges = 0
    with open(deps_csv, "w", newline="") as fh:
        w = csv.writer(fh)
        w.writerow(["from_package", "from_file", "to_package", "to_file", "ref_count"])
        for fent in db.ents("file ~unknown ~unresolved"):
            src = fent.longname()
            src_pkg = package_of(src, roots)
            if src_pkg is None:
                continue
            depends = fent.depends()
            if not depends:
                continue
            for dep_ent, refs in depends.items():
                dst = dep_ent.longname()
                dst_pkg = package_of(dst, roots)
                if dst_pkg is None:
                    continue
                w.writerow([src_pkg, src, dst_pkg, dst, len(refs)])
                n_edges += 1
                key = (src_pkg, dst_pkg)
                cross[key] = cross.get(key, 0) + 1

    # ---- 4. Cross-package summary ------------------------------------------
    summary_csv = os.path.join(outdir, "package_coupling_summary.csv")
    with open(summary_csv, "w", newline="") as fh:
        w = csv.writer(fh)
        w.writerow(["from_package", "to_package", "file_edges"])
        for (a, b), c in sorted(cross.items()):
            w.writerow([a, b, c])

    db.close()

    print(f"classes analyzed : {n_classes:>6}  -> {classes_csv}")
    print(f"functions analyzed: {n_funcs:>6}  -> {funcs_csv}")
    print(f"file dep edges   : {n_edges:>6}  -> {deps_csv}")
    print(f"package summary  :         -> {summary_csv}")


if __name__ == "__main__":
    main()
