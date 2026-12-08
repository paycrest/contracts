#!/usr/bin/env python3
"""Slots of the Gateway's new state variables, for the upgrade tests (gateway-upgrade-verify.mk).

Compares the storage layout of contracts/Gateway.sol with the previous Gateway exported to upgrade-ref/, both read
from the `upgrade` profile's build info, and prints, comma-separated, the slot of every variable the previous
layout does not hold at the same slot, offset, name and type. `__gap` arrays and mappings (whose own slot is never
written) are left out. The upgrade tests require each of these slots to be empty before the upgrade, locally and on
every live proxy: a new variable must never start out holding a value its slot kept from an older layout.

Exits non-zero if either layout is missing, so a broken build can't pass as "no new variables".

usage: gateway-new-slots.py [--build-info out_upgrade/build-info]
"""
import argparse
import glob
import json
import os
import sys

CURRENT = "contracts/Gateway.sol"
PREVIOUS = "upgrade-ref/contracts/Gateway.sol"


def layouts(build_info_dir):
    found = {}
    for path in glob.glob(os.path.join(build_info_dir, "*.json")):
        with open(path) as f:
            contracts = json.load(f).get("output", {}).get("contracts", {})
        for source in (CURRENT, PREVIOUS):
            layout = contracts.get(source, {}).get("Gateway", {}).get("storageLayout")
            if layout:
                found[source] = layout
    for source in (CURRENT, PREVIOUS):
        if source not in found:
            sys.exit(f"no storage layout for {source}:Gateway in {build_info_dir} (run `make gw-upgrade-ref`)")
    return found


def entries(layout):
    types = layout["types"]
    return [(int(s["slot"]), s["offset"], s["label"], types[s["type"]]["label"]) for s in layout["storage"]]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--build-info", default="out_upgrade/build-info")
    args = parser.parse_args()
    found = layouts(args.build_info)
    previous = set(entries(found[PREVIOUS]))
    slots = sorted(
        {slot for slot, off, label, typ in entries(found[CURRENT])
         if (slot, off, label, typ) not in previous and label != "__gap" and not typ.startswith("mapping(")}
    )
    print(",".join(str(s) for s in slots))


if __name__ == "__main__":
    main()
