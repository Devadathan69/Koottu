"""Stage names are stored on each confirmed specification so later setup changes are safe."""

LEGACY_STEPS = ["prepare", "cut", "stitch", "pack", "deliver"]


def production_steps(fields):
    return fields.get("production_steps") or LEGACY_STEPS


def limiting_stage(fields):
    return fields.get("bottleneck") or "stitch"
