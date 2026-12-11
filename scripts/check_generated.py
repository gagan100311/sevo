"""Checks that the generated suites match their generators: running each generator over a copy
of the committed files must reproduce them byte for byte. Edit the generator, run it, commit both.

  python3 -I scripts/generators/gen_conformance.py conformance   # tools.v0.json, cases.v0.json
  python3 -I scripts/generators/gen_flows.py conformance         # flows.v0.json
  python3 -I scripts/generators/gen_evals.py evals               # tasks/core, adversarial/injection

Usage: python3 -I scripts/check_generated.py [repo root]"""
import pathlib, shutil, subprocess, sys, tempfile

root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
JOBS = [  # generator, output folder, files it writes (relative to the output folder)
    ("gen_conformance.py", "conformance", ["tools.v0.json", "cases.v0.json"]),
    ("gen_flows.py", "conformance", ["flows.v0.json"]),
    ("gen_evals.py", "evals", ["tasks/core.v0.json", "adversarial/injection.v0.json"]),
]
fail = 0
with tempfile.TemporaryDirectory() as tmp:
    for script, folder, files in JOBS:
        out = pathlib.Path(tmp) / script / folder
        for f in files:  # gen_conformance reads the committed cases to keep their ids
            (out / f).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(root / folder / f, out / f)
        run = subprocess.run([sys.executable, "-I", str(root / "scripts/generators" / script), str(out)],
                             capture_output=True, text=True)
        if run.returncode != 0:
            print(f"{script} failed:\n{run.stdout}{run.stderr}"); fail += 1; continue
        for f in files:
            if (out / f).read_bytes() != (root / folder / f).read_bytes():
                print(f"{folder}/{f} differs from what scripts/generators/{script} writes; "
                      f"run: python3 -I scripts/generators/{script} {folder}")
                fail += 1
print(f"generated suites: {sum(len(j[2]) for j in JOBS)} files checked, {fail} out of date")
sys.exit(1 if fail else 0)
