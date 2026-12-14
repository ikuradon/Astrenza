"""Momentum hold evidence of a fling phase (plan 4.5 c), for the strict candidate gate.

`check_hold(phase, step, problems, applied, requested)` appends to `problems` every reason the phase's hold
evidence is not a green result; `applied` and `requested` are the seed's workload log (`appliedMutations`)
and requested mutations (`requestedMutations`), both required (missing or not a list is a problem, never a
skipped check). It re-derives the verdict from the report instead of trusting the phase status or the
counters:

- every fling phase carries `hold` with the counters (`held`, `released`, `releasedWhileDecelerating`,
  `pendingAtEnd`), the per-release lists (`releaseSamples`, `releaseReasons`), every held item (`items`:
  number, row, kind, points, count, request; a top insert (`insert`) has no row, a gap load (`gapLoad`) the gap
  row, and both the rows they insert instead of points; an expand and a layout change (`layout`, a resolve that
  changes its row's layout) are measured when they apply and announce no points), every release (`releases`: reason, the list's scroll state when it
  released, the items, their rows and requests, the presenting sample and UI update, and the applying batch),
  the items still held when the probe closed the phase (`pending`), the hold exercise (`exercise`), the
  insert exercise (`insertExercise`), the batches that inserted or removed rows while the list decelerated
  (`structureWhileDecelerating`, which must be empty) and the outcomes of the waits before the closure
  (`waits`);
- the counters match the listed items: held = items, released = the items of the releases (each released
  once, all of them held), pending = the items neither released, releasedWhileDecelerating = the items of
  releases taken while the list decelerated with no finger on it; the hold was exercised (held > 0), nothing
  was released while decelerating or still held at the closure, and every wait succeeded;
- every release is `stopped` (the list neither decelerated nor was touched when it released) or `touch` (a
  finger was on the list, and a dumped sample at or just before the release shows the touch; at sample 0,
  that sample);
- every release is presented by a judged sample of the same UI update, followed by at least
  `SAMPLES_AFTER_RELEASE` samples; that sample's changed rows and applied requests contain the release's rows
  and requests, and so does the applying batch; the batch is exactly one entry of the workload log, logged in
  this step at the release's sample and update, with the batch's rows (height changes, inserted and removed
  rows) and requests, for every released row the logged height change is the sum of the points announced for
  it (an expand or a layout change: none), it inserts at least the rows of its held top inserts and gap loads,
  and it removes each released gap row; a layout change's row that the batch removes needs no height change
  (its post was deleted while the growth was held);
- no batch of the step's workload log inserts or removes rows unless it is a release's batch: a top insert or
  gap load applied while the list decelerated (not held) fails; only batches logged from the judged attempt's
  first sample on are judged (an earlier, repeated attempt's batches are not), and such a batch without a
  logged update fails;
- no batch of the judged attempt changes the height of a row it does not insert while the list decelerated
  (logged so, or at a sample after the lift and before the first release) unless it is a release's batch; every
  batch of the attempt logs its motion state, and a batch of the step without its height changes, or one that
  changes a row's height without a logged update, fails;
- a released row seen once in the samples before and at the release grew by at least its announced points
  (held growth of rows off the screen, above the anchor, is never in the dumped samples: those rows are
  checked through the batch and the workload log only);
- after a `stopped` release the top anchor travels at most `STOPPED_TRAVEL` points in total, reconciled
  across anchor handoffs the way the Swift judge classified each (`handoffs`, its verdict of the phase): at a
  handoff at a batch that changed the previous anchor row, by the new one in both samples; at any other handoff
  it allowed, by the previous anchor row in both samples, else the new one; a handoff it judged illegal or did
  not classify, or one without a row seen in both, cannot be reconciled and is a problem;
- the hold exercise (a tagged growth of a visible row) is exactly one `holdExercise` entry of the step's
  requested mutations (same request, row and points), one of the held items, and applied by a specific
  release whose sample presents its request; the exercise row is seen once in the sample before that
  release and once in the release sample, and grows there by at least the points announced for it;
- the insert exercise (a tagged top insert during the deceleration) is exactly one `insertExercise` entry of the
  step's requested mutations (same request, its count as points), one of the held items (an insert of that
  count), and applied by a specific release whose sample presents its request;
- every number used is finite.

The home replay (the real-data mode of the local gate) has no tagged exercises: with `exercises=False` the hold and
insert exercises are not required, and instead at least one held top insert of the trace must be applied by a
release that a judged sample presents and a batch applies; the workload log is judged for rows inserted or removed
outside a release only up to the last release's sample (after a stopped release the list is at rest, where a late
change off screen applies at once, rule R11); every other check is the same.

Phases of other kinds are not checked.
"""
import math

COUNT_FIELDS = ("held", "released", "releasedWhileDecelerating", "pendingAtEnd")
HOLD_FIELDS = COUNT_FIELDS + ("releaseSamples", "releaseReasons", "items", "releases", "pending", "exercise",
                              "insertExercise", "structureWhileDecelerating", "waits")
WAITS = ("listStopped", "drained", "releaseSettled")
RELEASE_REASONS = {"stopped", "touch"}
ITEM_KINDS = {"resolve", "growth", "expand", "layout", "insert", "gapLoad"}
# Held items whose height is not known up front: the batch that applies them measures their rows.
MEASURED_KINDS = {"expand", "layout"}
# Held items that insert or remove rows instead of resizing one (decision 0002 "Hold").
STRUCTURE_KINDS = {"insert", "gapLoad"}
# Points the top anchor may travel in total after a `stopped` release (the anchor threshold of the gate).
STOPPED_TRAVEL = 1.0
# Samples a release must be followed by: the harness waits for more than four quiet commits after the
# release (`quietCommits`), each of them sampled while the phase is active.
SAMPLES_AFTER_RELEASE = 5
# Points a released row's observed height may fall short of its announced growth (pixel rounding).
HEIGHT_TOLERANCE = 0.5
# Height difference of one row between two samples that counts as a change (`MutationWindows.heightTolerance`).
ROW_HEIGHT_CHANGE = 0.01


def raw_id(value):
    """A row id as the report encodes it ({"rawValue": ...} or a plain string)."""
    return value.get("rawValue") if isinstance(value, dict) else value


def is_count(value):
    return isinstance(value, int) and not isinstance(value, bool) and value >= 0


def is_finite(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)


def item_numbers(release):
    """The release's item numbers that are counts (malformed entries are reported elsewhere)."""
    numbers = release.get("items")
    return [number for number in numbers if is_count(number)] if isinstance(numbers, list) else []


def layout_rows(release):
    """The release's rows that are rows of the list (a top insert's empty row is not one)."""
    return {row for row in release.get("rows") or [] if row}


def withdrawn_rows(release, items, removed):
    """Rows of the release's layout changes that its batch removes: a deletion removed the post while its growth was
    held, and its row leaves in the release (a layout change whose row stays is measured like any other)."""
    rows = {items[number].get("row") for number in item_numbers(release)
            if (items.get(number) or {}).get("kind") == "layout"}
    return rows & set(removed)


def structure_rows(release, items):
    """Rows the release's held top inserts and gap loads insert, and the gap rows they remove."""
    inserted, removed = 0, set()
    for number in item_numbers(release):
        item = items.get(number) or {}
        if item.get("kind") in STRUCTURE_KINDS and is_count(item.get("count")):
            inserted += item["count"]
        if item.get("kind") == "gapLoad":
            removed.add(item.get("row"))
    return inserted, removed


def row_entry(sample, row):
    """The single observation of `row` in a sample's rows, or None (missing or seen more than once)."""
    found = [entry for entry in sample.get("rows") or [] if raw_id(entry.get("rowID")) == row]
    return found[0] if len(found) == 1 else None


def is_id(value):
    """A row id as the report encodes it."""
    return isinstance(raw_id(value), str)


def is_list_of(value, check):
    return isinstance(value, list) and all(check(entry) for entry in value)


def bad_sample(sample):
    """Why a dumped sample cannot be used (malformed, or geometry not finite), or None."""
    if not isinstance(sample, dict):
        return "not a sample"
    if not is_finite(sample.get("timestamp")):
        return "timestamp"
    top = sample.get("topAnchor")
    if top is not None and (not isinstance(top, dict) or not is_id(top.get("rowID"))):
        return "topAnchor"
    for field in ("minY", "height"):
        if top and top.get(field) is not None and not is_finite(top[field]):
            return f"topAnchor.{field}"
    rows = sample.get("rows")
    if not is_list_of(rows, lambda entry: isinstance(entry, dict) and is_id(entry.get("rowID"))):
        return "rows"
    for entry in rows:
        if not is_finite(entry.get("minY")) or not is_finite(entry.get("height")):
            return f"row {raw_id(entry.get('rowID'))}"
    if not is_list_of(sample.get("changedRows", []), is_id) \
            or not is_list_of(sample.get("appliedRequests", []), is_count):
        return "changes"
    return None


def bad_release(release):
    """Why a release record is malformed, or None."""
    if not isinstance(release, dict):
        return "not a release"
    if not is_list_of(release.get("rows"), lambda row: isinstance(row, str)) \
            or not is_list_of(release.get("requests"), is_count):
        return "rows or requests"
    batch = release.get("batch")
    if batch is not None and (not isinstance(batch, dict)
                              or not is_list_of(batch.get("rows"), lambda row: isinstance(row, str))
                              or not is_list_of(batch.get("requests"), is_count)):
        return "batch"
    return None


def grew_at_batch(before, after, row):
    """The later sample presents a batch that changed `row`'s height, the evidence the probe's handoff at a batch
    needs (`AnchorHandoff.batchSuccessor`): a batch logged as applied, a layout change, `row` among the changed rows
    (which also hold inserts, removals and rows measured at an unchanged height) and still in the store, and seen
    once in both samples at heights that differ."""
    if after.get("batchApplied") is not True or after.get("heightChangeApplied") is not True:
        return False
    if row not in [raw_id(item) for item in after.get("changedRows") or []]:
        return False
    earlier, later = row_entry(before, row), row_entry(after, row)
    orders = [item.get("order") for item in after.get("anchorOrders") or [] if raw_id(item.get("rowID")) == row]
    in_store = is_count((orders or [later.get("order") if later else None])[0])
    return (in_store and earlier is not None and later is not None and is_finite(earlier.get("height"))
            and is_finite(later.get("height")) and abs(later["height"] - earlier["height"]) > ROW_HEIGHT_CHANGE)


def handoff_kind(handoffs, index):
    """How the Swift judge classified a change of the pinned anchor at sample `index` (`handoffs`: its verdict of
    the phase, with `handoffs`, `batchHandoffs` and `illegalHandoffs`): "batch", "allowed", "illegal", or None when
    it saw no handoff there (or there is no verdict)."""
    if not isinstance(handoffs, dict):
        return None
    listed = lambda key: index in (handoffs.get(key) if isinstance(handoffs.get(key), list) else [])
    if not listed("handoffs"):
        return None
    if listed("illegalHandoffs"):
        return "illegal"
    return "batch" if listed("batchHandoffs") else "allowed"


def anchor_step(before, after, handoff=None):
    """Movement of the content between two consecutive samples, read from the top anchor: the same row in
    both; at a handoff (`handoff`, how the Swift judge classified it, `handoff_kind`) at a batch that changed the
    previous anchor row's height, the new anchor row in both, when the samples show that batch (`grew_at_batch`):
    the batch moved the previous row by its growth, and the new one is the row the list kept in place; at any other
    handoff the judge allowed, the previous anchor row's position in the later sample, else the new anchor row's
    position in the earlier sample. None when the step cannot be reconciled: a handoff the judge found illegal or
    did not classify, or no anchor row seen in both."""
    top_before, top_after = before.get("topAnchor") or {}, after.get("topAnchor") or {}
    id_before, id_after = raw_id(top_before.get("rowID")), raw_id(top_after.get("rowID"))
    if id_before is not None and id_before == id_after:
        if handoff is None and is_finite(top_before.get("minY")) and is_finite(top_after.get("minY")):
            return top_after["minY"] - top_before["minY"]
        return None
    old_later = row_entry(after, id_before) if id_before is not None else None
    new_earlier = row_entry(before, id_after) if id_after is not None else None
    from_new = new_earlier is not None and is_finite(top_after.get("minY"))
    if handoff == "batch":
        if from_new and id_before is not None and grew_at_batch(before, after, id_before):
            return top_after["minY"] - new_earlier["minY"]
        return None
    if handoff != "allowed":
        return None
    if old_later is not None and is_finite(top_before.get("minY")):
        return old_later["minY"] - top_before["minY"]
    if from_new:
        return top_after["minY"] - new_earlier["minY"]
    return None


def anchor_travel_after(samples, index, handoffs=None):
    """Total movement of the top anchor after sample `index`, across handoffs classified as in `handoffs` (the
    Swift judge's verdict of the phase); (travel, unreconciled sample)."""
    travel = 0.0
    for position in range(index, len(samples) - 1):
        step = anchor_step(samples[position], samples[position + 1], handoff_kind(handoffs, position + 1))
        if step is None:
            return travel, position + 1
        travel += abs(step)
    return travel, None


def check_items(hold, step, problems):
    """The held items; returns them by number (None when the list is unusable)."""
    items = hold["items"]
    if not isinstance(items, list):
        problems.append(f"{step} hold: no item list")
        return None
    by_number = {}
    for item in items:
        number = item.get("item") if isinstance(item, dict) else None
        if not is_count(number) or number == 0 or number in by_number:
            problems.append(f"{step} hold: item {item} has no unique number")
            return None
        by_number[number] = item
        kind, points, request = item.get("kind"), item.get("points"), item.get("request")
        count, row = item.get("count"), item.get("row")
        why = None
        if not isinstance(kind, str) or kind not in ITEM_KINDS or not isinstance(row, str) \
                or (row == "") != (kind == "insert"):
            why = f"has an unknown kind {kind} or a row {row!r} that does not fit it"
        elif kind in STRUCTURE_KINDS and (points is not None or not is_count(count) or count == 0):
            why = f"is a {kind} without a row count ({count}) or with points ({points})"
        elif kind not in STRUCTURE_KINDS and count is not None:
            why = f"is a {kind} with a row count ({count})"
        elif kind in MEASURED_KINDS and points is not None:
            why = f"is a measured {kind} that announces points"
        elif kind not in STRUCTURE_KINDS and kind not in MEASURED_KINDS and (not is_finite(points) or points == 0):
            why = f"has no finite growth ({points})"
        elif request is not None and not is_count(request):
            why = f"has an invalid request {request}"
        if why:
            problems.append(f"{step} hold: item {number} {why}")
            return None
    return by_number


def check_counts(hold, items, releases, step, problems):
    """Counters against the listed items and releases."""
    released = [number for release in releases for number in item_numbers(release)]
    pending = hold["pending"]
    if not isinstance(pending, list) or not all(is_count(number) for number in pending):
        problems.append(f"{step} hold: invalid pending list {pending}")
        pending = []
    coasting = sum(len(item_numbers(release)) for release in releases
                   if release.get("decelerating") is True and release.get("tracking") is False)
    derived = {"held": len(items), "released": len(released), "releasedWhileDecelerating": coasting,
               "pendingAtEnd": len(pending)}
    for field, value in derived.items():
        if hold[field] != value:
            problems.append(f"{step} hold: {field} {hold[field]} but the listed items give {value}")
    if len(set(released)) != len(released) or set(released) - set(items):
        problems.append(f"{step} hold: released items {released} are not distinct held items")
    if set(pending) & set(released) or set(pending) - set(items) or set(items) - set(released) - set(pending):
        problems.append(f"{step} hold: held items {sorted(items)} are not exactly the released {released} and "
                        f"the pending {pending}")
    if derived["held"] == 0:
        problems.append(f"{step} hold: no growth was held (the hold was not exercised)")
    if derived["releasedWhileDecelerating"] > 0:
        problems.append(f"{step} hold: {derived['releasedWhileDecelerating']} held items released while "
                        f"decelerating")
    if derived["pendingAtEnd"] > 0:
        problems.append(f"{step} hold: {derived['pendingAtEnd']} held items pending at the phase end")
    if derived["held"] > 0 and not releases:
        problems.append(f"{step} hold: no release presented in the phase")


def check_release_state(release, position, step, problems):
    """Reason and the scroll state the list released with."""
    reason, decelerating, tracking = release.get("reason"), release.get("decelerating"), release.get("tracking")
    if not isinstance(reason, str) or reason not in RELEASE_REASONS:
        problems.append(f"{step} hold: release {position} reason {reason} (only {sorted(RELEASE_REASONS)})")
    if not isinstance(decelerating, bool) or not isinstance(tracking, bool):
        problems.append(f"{step} hold: release {position} has no scroll state")
    elif reason == "stopped" and (decelerating or tracking):
        problems.append(f"{step} hold: release {position} is `stopped` but the list was "
                        f"{'decelerating' if decelerating else 'touched'}")
    elif reason == "touch" and not tracking:
        problems.append(f"{step} hold: release {position} is `touch` but no finger was on the list")


def check_release_items(release, position, items, step, problems):
    """The release's rows and requests are those of its items."""
    numbers = release.get("items")
    if not isinstance(numbers, list) or not numbers or numbers != item_numbers(release) \
            or not all(number in items for number in numbers):
        problems.append(f"{step} hold: release {position} lists no held items ({numbers})")
        return
    rows = [items[number]["row"] for number in numbers]
    requests = sorted(items[number]["request"] for number in numbers if items[number].get("request") is not None)
    if release.get("rows") != rows:
        problems.append(f"{step} hold: release {position} rows {release.get('rows')} are not its items' {rows}")
    if sorted(release.get("requests") or []) != requests:
        problems.append(f"{step} hold: release {position} requests {release.get('requests')} are not its items' "
                        f"{requests}")


def check_presentation(release, position, items, samples, step, problems):
    """The sample that presents the release, the samples after it, and the applying batch."""
    count, index = len(samples), release.get("sample")
    if not is_count(index) or index >= count:
        problems.append(f"{step} hold: release {position} sample {index} is not a judged sample (0..{count - 1})")
        return False
    if count - 1 - index < SAMPLES_AFTER_RELEASE:
        problems.append(f"{step} hold: release {position} at sample {index} is followed by {count - 1 - index} "
                        f"samples (at least {SAMPLES_AFTER_RELEASE})")
    sample = samples[index]
    if not is_count(release.get("frame")) or sample.get("frame") != release["frame"]:
        problems.append(f"{step} hold: release {position} was applied in update {release.get('frame')} but sample "
                        f"{index} presents update {sample.get('frame')}")
    rows, requests = layout_rows(release), set(release.get("requests") or [])
    changed = {raw_id(row) for row in sample.get("changedRows") or []}
    if not changed or not rows <= changed:
        problems.append(f"{step} hold: release sample {index} presents no layout change of {sorted(rows - changed)}")
    if not requests <= set(sample.get("appliedRequests") or []):
        problems.append(f"{step} hold: release sample {index} does not present requests {sorted(requests)}")
    batch = release.get("batch")
    if not isinstance(batch, dict) or not is_count(batch.get("sequence")) or not rows <= set(batch.get("rows") or []) \
            or not requests <= set(batch.get("requests") or []):
        problems.append(f"{step} hold: release {position} has no batch that applied its rows and requests")
    if release.get("reason") == "touch" \
            and not any(samples[at].get("touching") is True for at in (index - 1, index) if at >= 0):
        problems.append(f"{step} hold: touch release {position} at sample {index} without a touch in the samples")
    if index > 0:
        check_observed_growth(release, position, items, samples[index - 1], sample, step, problems)
    return True


def announced_growth(release, items):
    """Points announced per released row: the sum over its items (None when one of them is measured)."""
    announced = {}
    for number in item_numbers(release):
        if number not in items or items[number].get("kind") in STRUCTURE_KINDS:
            continue
        points = items[number].get("points")
        row = items[number]["row"]
        announced[row] = None if points is None or announced.get(row, 0) is None else announced.get(row, 0) + points
    return announced


def check_observed_growth(release, position, items, before, after, step, problems):
    """A released row seen once in both samples grew by at least the points announced for it."""
    for row, points in announced_growth(release, items).items():
        first, second = row_entry(before, row), row_entry(after, row)
        if points is None or points <= 0 or first is None or second is None:
            continue
        grown = second["height"] - first["height"]
        if grown < points - HEIGHT_TOLERANCE:
            problems.append(f"{step} hold: release {position} row {row} grew {grown:.3f} pt in its sample, "
                            f"announced {points:.3f}")


def check_applied(release, position, items, applied, phase_step, step, problems):
    """The applying batch: exactly one entry of the seed's workload log (`appliedMutations`), logged in this
    step at the release's sample and update, with the batch's rows and requests and, for every released row,
    the announced growth."""
    batch = release.get("batch") or {}
    entries = [entry for entry in applied if entry.get("batch") == batch.get("sequence")]
    if not is_count(batch.get("sequence")) or len(entries) != 1:
        problems.append(f"{step} hold: release {position} batch {batch.get('sequence')} is not exactly one entry "
                        f"of the workload log")
        return
    entry = entries[0]
    if entry.get("step") != phase_step or entry.get("sample") != release.get("sample") \
            or entry.get("frame") != release.get("frame"):
        problems.append(f"{step} hold: release {position} batch was logged in step {entry.get('step')} at sample "
                        f"{entry.get('sample')} update {entry.get('frame')}")
    changes, requests = entry.get("heightChanges"), entry.get("requests")
    inserted, removed = entry.get("inserted"), entry.get("removed")
    if not isinstance(changes, dict) or not is_list_of(requests, is_count) \
            or not is_list_of(inserted, lambda row: isinstance(row, str)) \
            or not is_list_of(removed, lambda row: isinstance(row, str)):
        problems.append(f"{step} hold: release {position} batch has no height changes, inserted or removed rows or "
                        f"requests in the workload log")
        return
    logged_rows = set(changes) | set(inserted) | set(removed)
    if logged_rows != set(batch.get("rows") or []) or set(requests) != set(batch.get("requests") or []):
        problems.append(f"{step} hold: release {position} batch rows {batch.get('rows')} and requests "
                        f"{batch.get('requests')} differ from the workload log's {sorted(logged_rows)} and "
                        f"{requests}")
    held_inserts, held_gaps = structure_rows(release, items)
    resized = layout_rows(release) - held_gaps - withdrawn_rows(release, items, removed)
    if not resized <= set(changes) or not held_gaps <= set(removed) or len(inserted) < held_inserts \
            or not set(release.get("requests") or []) <= set(requests):
        problems.append(f"{step} hold: release {position} batch in the workload log does not apply its items "
                        f"(inserts {len(inserted)} of {held_inserts} held rows, removed {removed})")
        return
    for row, points in announced_growth(release, items).items():
        logged = changes.get(row)
        if (points is None) != (logged is None) or (points is not None and (
                not is_finite(logged) or abs(logged - points) > 1e-6)):
            problems.append(f"{step} hold: release {position} row {row} was logged with {logged} pt, announced "
                            f"{points}")


def check_exercise_request(exercise, requested, phase_step, step, problems):
    """The exercise is exactly one `holdExercise` request of this step (request, row and points)."""
    matches = [entry for entry in requested if isinstance(entry, dict) and entry.get("step") == phase_step
               and entry.get("kind") == "holdExercise" and entry.get("request") == exercise.get("request")
               and entry.get("rowID") == exercise.get("row") and is_finite(entry.get("points"))
               and is_finite(exercise.get("points")) and abs(entry["points"] - exercise["points"]) <= 1e-9]
    if len(matches) != 1:
        problems.append(f"{step} hold: the exercise {exercise} is not exactly one holdExercise request of step "
                        f"{phase_step} ({len(matches)} match)")


def check_exercise_growth(exercise, release, items, samples, step, problems):
    """The exercise row is seen once in the sample before the release and once in the release sample, and
    grows there by at least the points announced for it."""
    index, row = release.get("sample"), exercise["row"]
    if not is_count(index) or index == 0 or index >= len(samples):
        problems.append(f"{step} hold: the exercise release at sample {index} has no sample before it")
        return
    before, after = row_entry(samples[index - 1], row), row_entry(samples[index], row)
    if before is None or after is None:
        problems.append(f"{step} hold: the exercise row {row} is not seen once in samples {index - 1} and {index}")
        return
    points = announced_growth(release, items).get(row)
    grown = after["height"] - before["height"]
    if points is None or grown < points - HEIGHT_TOLERANCE:
        problems.append(f"{step} hold: the exercise row {row} grew {grown:.3f} pt at its release, announced {points}")


def check_structure(hold, releases, applied, samples, phase_step, step, problems, until_release=False):
    """No batch inserted or removed rows while the list decelerated: the harness's own record is empty, and every
    batch of the step's workload log that inserts or removes rows in the judged attempt is a release's batch.
    `until_release` (the home replay): only the batches up to the last release's sample are judged; after a stopped
    release the list is at rest, where a late change off screen applies at once (rule R11)."""
    recorded = hold["structureWhileDecelerating"]
    if not is_list_of(recorded, is_count) or recorded:
        problems.append(f"{step} hold: batches {recorded} inserted or removed rows while the list decelerated")
    if applied is None:
        return
    released = {(release.get("batch") or {}).get("sequence") for release in releases}
    # The phase is its judged attempt: an interaction repeated after an inconclusive attempt logs the earlier
    # attempt's batches (its own stop release among them) under the same step, but that attempt's hold evidence
    # was discarded with it, so `releases` cannot account for them. Every other check here finds its batch by
    # sequence from this attempt's releases; this one scans the step, so it judges only the batches logged from
    # the judged attempt's first sample's update on. An entry without a logged update cannot be placed and fails.
    first = samples[0].get("frame") if samples and isinstance(samples[0], dict) else None
    last = max((release.get("sample") for release in releases if is_count(release.get("sample"))), default=None)
    for entry in applied:
        if entry.get("step") != phase_step or not (entry.get("inserted") or entry.get("removed")):
            continue
        if until_release and last is not None and is_count(first) and is_count(entry.get("frame")) \
                and entry["frame"] >= first and not (is_count(entry.get("sample")) and entry["sample"] <= last):
            continue
        frame = entry.get("frame")
        if not is_count(frame):
            problems.append(f"{step} hold: batch {entry.get('batch')} inserted or removed rows but has no logged "
                            f"update ({frame!r}) to place it in an attempt")
            continue
        if is_count(first) and frame < first:
            continue
        if entry.get("batch") not in released:
            problems.append(f"{step} hold: batch {entry.get('batch')} at sample {entry.get('sample')} inserted "
                            f"{len(entry.get('inserted') or [])} and removed {entry.get('removed')} rows outside a "
                            f"release (not held while the list decelerated)")


def check_growth_while_decelerating(releases, applied, phase, step, problems):
    """No batch of the judged attempt changed a row's height while the list decelerated, unless a release applies it:
    every held height change waits for the momentum's end. A batch counts as applied in the momentum when it is
    logged as applied while the list coasted (`decelerating`, which every batch of the attempt logs) or at a sample
    after the lift and before the attempt's first release. A row the same batch inserts is measured for the first
    time there, which is no change of a shown row. Only batches logged from the judged attempt's first sample's update
    on are judged (`check_structure`); a batch of the step without its height changes, or one that changes a row's
    height without a logged update to place it in an attempt, fails."""
    if applied is None:
        return
    samples = phase.get("samples") or []
    released = {(release.get("batch") or {}).get("sequence") for release in releases}
    first = samples[0].get("frame") if samples and isinstance(samples[0], dict) else None
    lift = phase.get("liftIndex")
    end = min((release.get("sample") for release in releases
               if is_count(release.get("sample")) and is_count(lift) and release["sample"] > lift), default=None)
    for entry in applied:
        if entry.get("step") != phase.get("stepIndex"):
            continue
        frame = entry.get("frame")
        placed = is_count(frame)
        if placed and (not is_count(first) or frame < first):
            continue
        if placed and not isinstance(entry.get("decelerating"), bool):
            problems.append(f"{step} hold: batch {entry.get('batch')} has no logged motion state (decelerating)")
            continue
        if entry.get("batch") in released:
            continue
        changes = entry.get("heightChanges")
        if not isinstance(changes, dict):
            problems.append(f"{step} hold: batch {entry.get('batch')} has no logged height changes ({changes!r})")
            continue
        inserted = set(entry.get("inserted") or [])
        rows = sorted(row for row in changes if row not in inserted)
        if not rows:
            continue
        if not placed:
            problems.append(f"{step} hold: batch {entry.get('batch')} has no logged update ({frame!r}) to place its "
                            f"height change of {rows[:3]} in an attempt")
            continue
        sample = entry.get("sample")
        coasting = is_count(lift) and is_count(sample) and sample > lift and (end is None or sample < end)
        if entry["decelerating"] or coasting:
            problems.append(f"{step} hold: batch {entry.get('batch')} at sample {sample} changed the height of "
                            f"{rows[:3]} while the list decelerated, outside a release (not held)")


def check_insert_exercise(hold, items, releases, samples, requested, phase_step, step, problems):
    """The insert exercise: a requested top insert, held, and applied by one specific release that presents it."""
    exercise = hold["insertExercise"]
    if not isinstance(exercise, dict):
        problems.append(f"{step} hold: no insert exercise")
        return
    request, count = exercise.get("request"), exercise.get("count")
    if requested is not None:
        matches = [entry for entry in requested if isinstance(entry, dict) and entry.get("step") == phase_step
                   and entry.get("kind") == "insertExercise" and entry.get("request") == request
                   and is_count(count) and entry.get("points") == count]
        if len(matches) != 1:
            problems.append(f"{step} hold: the insert exercise {exercise} is not exactly one insertExercise request "
                            f"of step {phase_step} ({len(matches)} match)")
    number, position = exercise.get("item"), exercise.get("release")
    item = items.get(number) if is_count(number) else None
    if item is None or item.get("kind") != "insert" or item.get("request") != request or item.get("count") != count:
        problems.append(f"{step} hold: the insert exercise {exercise} is not a held top insert")
        return
    if not is_count(position) or position >= len(releases) or number not in item_numbers(releases[position]):
        problems.append(f"{step} hold: the insert exercise item {number} is not applied by release {position}")
        return
    index = releases[position].get("sample")
    if not is_count(index) or index >= len(samples) or request not in (samples[index].get("appliedRequests") or []):
        problems.append(f"{step} hold: the insert exercise request {request} is not presented by its release")


def check_exercise(hold, items, releases, samples, requested, phase_step, step, problems):
    """The hold exercise: a requested, held tagged growth applied by one specific release and observed."""
    exercise = hold["exercise"]
    if not isinstance(exercise, dict):
        problems.append(f"{step} hold: no hold exercise")
        return
    if requested is not None:
        check_exercise_request(exercise, requested, phase_step, step, problems)
    number, position = exercise.get("item"), exercise.get("release")
    item = items.get(number) if is_count(number) else None
    if item is None or item.get("request") != exercise.get("request") or item.get("row") != exercise.get("row") \
            or item.get("kind") != "growth" or not is_finite(exercise.get("points")) \
            or not is_finite(item.get("points")) or abs(item["points"] - exercise["points"]) > 1e-9:
        problems.append(f"{step} hold: the exercise {exercise} is not a held item")
        return
    if not is_count(position) or position >= len(releases) or number not in item_numbers(releases[position]):
        problems.append(f"{step} hold: the exercise item {number} is not applied by release {position}")
        return
    index = releases[position].get("sample")
    if not is_count(index) or index >= len(samples) \
            or exercise["request"] not in (samples[index].get("appliedRequests") or []):
        problems.append(f"{step} hold: the exercise request {exercise['request']} is not presented by its release")
        return
    check_exercise_growth(exercise, releases[position], items, samples, step, problems)


def check_held_insert(items, releases, step, problems):
    """The home replay's fling (no tagged exercises): at least one held top insert of the trace, applied by a
    release that a judged sample presents and a batch applies."""
    applied = {number for release in releases if is_count(release.get("sample")) and isinstance(release.get("batch"), dict)
               for number in item_numbers(release)}
    if not any(item.get("kind") == "insert" and number in applied for number, item in items.items()):
        problems.append(f"{step} hold: no top insert was held during the deceleration and released in the phase")


def check_hold(phase, step, problems, applied=None, requested=None, exercises=True, handoffs=None):
    """Appends the reasons the fling phase's momentum hold evidence is not green to `problems`. `applied` and
    `requested`: the seed's `appliedMutations` and `requestedMutations`; each is required, and a missing one
    (or one that is not a list of entries) is a problem. `handoffs`: the Swift judge's verdict of the phase, whose
    handoff classification reconciles the anchor's travel after a release (without it no handoff is). `exercises`: the synthetic scenario's tagged hold and insert
    exercises are required; the home replay (`exercises=False`) has none and requires a held top insert of its
    trace instead (`check_held_insert`); every other check is the same."""
    if phase.get("kind") != "fling":
        return
    if not is_list_of(applied, lambda entry: isinstance(entry, dict)):
        problems.append(f"{step} hold: no workload log (appliedMutations) to check the releases against")
        applied = None
    if not is_list_of(requested, lambda entry: isinstance(entry, dict)):
        problems.append(f"{step} hold: no requested mutations to check the hold exercise against")
        requested = None
    hold = phase.get("hold")
    fields = HOLD_FIELDS if exercises else tuple(f for f in HOLD_FIELDS if f not in ("exercise", "insertExercise"))
    if not isinstance(hold, dict) or any(field not in hold for field in fields):
        problems.append(f"{step} has no hold evidence")
        return
    counts = {field: hold[field] for field in COUNT_FIELDS}
    if not all(is_count(value) for value in counts.values()):
        problems.append(f"{step} hold evidence has invalid counts {counts}")
        return
    waits = hold["waits"]
    if not isinstance(waits, dict) or any(waits.get(field) is not True for field in WAITS):
        problems.append(f"{step} hold: a wait before the phase closed timed out {waits}")
    items = check_items(hold, step, problems)
    releases = hold["releases"]
    if items is None or not isinstance(releases, list) or any(bad_release(entry) for entry in releases):
        problems.append(f"{step} hold evidence has no item list or malformed releases")
        return
    check_counts(hold, items, releases, step, problems)
    if hold["releaseSamples"] != [release.get("sample") for release in releases] \
            or hold["releaseReasons"] != [release.get("reason") for release in releases]:
        problems.append(f"{step} hold: release samples {hold['releaseSamples']} and reasons "
                        f"{hold['releaseReasons']} differ from the releases")
    count, samples = phase.get("sampleCount"), phase.get("samples")
    if not isinstance(samples, list) or not samples or len(samples) != count:
        problems.append(f"{step} hold: no dumped samples to re-derive the release from")
        return
    bad = [(index, why) for index, why in ((index, bad_sample(sample)) for index, sample in enumerate(samples)) if why]
    if bad:
        problems.append(f"{step} hold: samples with malformed or non-finite geometry {bad[:3]}")
        return
    for position, release in enumerate(releases):
        check_release_state(release, position, step, problems)
        check_release_items(release, position, items, step, problems)
        if not check_presentation(release, position, items, samples, step, problems):
            continue
        if applied is not None:
            check_applied(release, position, items, applied, phase.get("stepIndex"), step, problems)
        if release.get("reason") == "stopped":
            travel, unreconciled = anchor_travel_after(samples, release["sample"], handoffs)
            if unreconciled is not None:
                problems.append(f"{step} hold: the anchor handoff at sample {unreconciled} after the release at "
                                f"sample {release['sample']} cannot be reconciled (no anchor row in both samples)")
            if travel > STOPPED_TRAVEL:
                problems.append(f"{step} hold: the top anchor travelled {travel:.3f} pt after the release at sample "
                                f"{release['sample']} (released while the list still moved)")
    check_structure(hold, releases, applied, samples, phase.get("stepIndex"), step, problems,
                    until_release=not exercises)
    check_growth_while_decelerating(releases, applied, phase, step, problems)
    if not exercises:
        check_held_insert(items, releases, step, problems)
        return
    check_exercise(hold, items, releases, samples, requested, phase.get("stepIndex"), step, problems)
    check_insert_exercise(hold, items, releases, samples, requested, phase.get("stepIndex"), step, problems)
