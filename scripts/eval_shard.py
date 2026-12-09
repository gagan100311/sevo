#!/usr/bin/env python3
"""Splits the eval task set into shards and merges the shards' runs (Windows eval workflow).

  eval_shard.py REPO SHARD SHARDS [IDS]     prints the comma-separated task ids for one shard
                                            (every SHARDS-th task, from SHARD; IDS limits the set)
  eval_shard.py --merge DIR OUT             merges the op-eval run files under DIR (one model)
                                            into OUT, tasks in suite order
"""
import glob, json, os, sys


def task_ids(repo):
    ids = []
    for pattern in ("evals/tasks/*.json", "evals/adversarial/*.json"):
        for path in sorted(glob.glob(os.path.join(repo, pattern))):
            data = json.load(open(path, encoding="utf-8"))
            ids += [t["id"] for t in (data["tasks"] if isinstance(data, dict) else data)]
    return ids


def shard(repo, index, count, only):
    ids = task_ids(repo)
    if only:
        wanted = set(only.split(","))
        ids = [i for i in ids if i in wanted]
    return ids[index::count]


def merge(directory, out):
    files = sorted(glob.glob(os.path.join(directory, "**", "*.json"), recursive=True))
    if not files:
        sys.exit(f"no run files under {directory}")
    runs = [json.load(open(f, encoding="utf-8")) for f in files]
    keys = {r["key"] for r in runs}
    if len(keys) != 1:
        sys.exit(f"runs are from different models: {sorted(keys)}")
    merged = dict(runs[0])
    merged["tasks"] = sorted((t for r in runs for t in r["tasks"]), key=lambda t: (t["id"][0] != "T", t["id"]))
    merged["startedAt"] = min(r["startedAt"] for r in runs)
    merged["finishedAt"] = max(r["finishedAt"] for r in runs)
    merged["peakFootprintMB"] = max(r["peakFootprintMB"] for r in runs)
    merged["peakRSSMB"] = max(r["peakRSSMB"] for r in runs)
    merged["loadMs"] = max(r["loadMs"] for r in runs)
    with open(out, "w", encoding="utf-8") as f:
        json.dump(merged, f, indent=2)
    print(f"merged {len(files)} shards, {len(merged['tasks'])} tasks into {out}")


if __name__ == "__main__":
    if sys.argv[1] == "--merge":
        merge(sys.argv[2], sys.argv[3])
    else:
        print(",".join(shard(sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4] if len(sys.argv) > 4 else "")))
