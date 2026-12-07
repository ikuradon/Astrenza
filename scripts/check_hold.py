"""Momentum hold evidence of a fling phase (plan 4.5 c), for the strict candidate gate.

`check_hold(phase, step, problems)` appends to `problems` every reason the phase's hold evidence is not a
green result, re-deriving the verdict from the report instead of trusting the phase status:

- every fling phase carries `hold: {held, released, releasedWhileDecelerating, pendingAtEnd,
  releaseSamples, releaseReasons}` (counts are hold events per row and growth item);
- the list held growth in the phase (held > 0: the seeded hold exercise always reaches the hold), released
  all of it (released == held), never while decelerating (releasedWhileDecelerating == 0), and nothing
  was still pending at the phase's last sample (pendingAtEnd == 0);
- every release has a sample and a reason, the reason is `stopped` or `touch`, and the release sample is
  one of the phase's judged samples;
- from the dumped samples: the release sample presents a layout change, and after a `stopped` release the
  top anchor does not travel more than `STOPPED_TRAVEL` points (the list had stopped; a release while the
  list still moves shows up as travel after it, whatever the counters say).

Phases of other kinds are not checked.
"""

HOLD_FIELDS = ("held", "released", "releasedWhileDecelerating", "pendingAtEnd", "releaseSamples", "releaseReasons")
RELEASE_REASONS = {"stopped", "touch"}
# Points the top anchor may travel in total after a `stopped` release (the anchor threshold of the gate).
STOPPED_TRAVEL = 1.0


def raw_id(value):
    """A row id as the report encodes it ({"rawValue": ...} or a plain string)."""
    return value.get("rawValue") if isinstance(value, dict) else value


def is_count(value):
    return isinstance(value, int) and not isinstance(value, bool) and value >= 0


def anchor_travel_after(samples, index):
    """Total movement of the top anchor between consecutive samples after `index` (same row only)."""
    travel = 0.0
    for previous, sample in zip(samples[index:], samples[index + 1:]):
        before, after = previous.get("topAnchor") or {}, sample.get("topAnchor") or {}
        if raw_id(before.get("rowID")) is None or raw_id(before.get("rowID")) != raw_id(after.get("rowID")):
            continue
        if isinstance(before.get("minY"), (int, float)) and isinstance(after.get("minY"), (int, float)):
            travel += abs(after["minY"] - before["minY"])
    return travel


def check_hold(phase, step, problems):
    """Appends the reasons the fling phase's momentum hold evidence is not green to `problems`."""
    if phase.get("kind") != "fling":
        return
    hold = phase.get("hold")
    if not isinstance(hold, dict) or any(field not in hold for field in HOLD_FIELDS):
        problems.append(f"{step} has no hold evidence")
        return
    counts = {field: hold[field] for field in HOLD_FIELDS[:4]}
    if not all(is_count(value) for value in counts.values()):
        problems.append(f"{step} hold evidence has invalid counts {counts}")
        return
    samples_at, reasons = hold["releaseSamples"], hold["releaseReasons"]
    if not isinstance(samples_at, list) or not isinstance(reasons, list):
        problems.append(f"{step} hold evidence has no release lists")
        return
    if counts["held"] == 0:
        problems.append(f"{step} hold: no growth was held (the hold was not exercised)")
    if counts["releasedWhileDecelerating"] > 0:
        problems.append(f"{step} hold: {counts['releasedWhileDecelerating']} held growth items released while "
                        f"decelerating")
    if counts["pendingAtEnd"] > 0:
        problems.append(f"{step} hold: {counts['pendingAtEnd']} held growth items pending at the phase end")
    if counts["released"] != counts["held"]:
        problems.append(f"{step} hold: {counts['held']} held but {counts['released']} released")
    if counts["held"] > 0 and not samples_at:
        problems.append(f"{step} hold: no release presented in the phase")
    if len(samples_at) != len(reasons):
        problems.append(f"{step} hold: {len(samples_at)} release samples but {len(reasons)} reasons")
    unknown = [reason for reason in reasons if reason not in RELEASE_REASONS]
    if unknown:
        problems.append(f"{step} hold: release reasons {unknown} (only {sorted(RELEASE_REASONS)})")
    count = phase.get("sampleCount")
    dumped = phase.get("samples")
    if not isinstance(dumped, list) or not dumped or len(dumped) != count:
        problems.append(f"{step} hold: no dumped samples to re-derive the release from")
        return
    for position, index in enumerate(samples_at):
        if not is_count(index) or index >= count:
            problems.append(f"{step} hold: release sample {index} is not a judged sample (0..{count - 1})")
            continue
        if not dumped[index].get("changedRows"):
            problems.append(f"{step} hold: release sample {index} presents no layout change")
        reason = reasons[position] if position < len(reasons) else None
        travel = anchor_travel_after(dumped, index)
        if reason == "stopped" and travel > STOPPED_TRAVEL:
            problems.append(f"{step} hold: the top anchor travelled {travel:.3f} pt after the release at sample "
                            f"{index} (released while the list still moved)")
