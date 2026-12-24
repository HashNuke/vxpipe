"""Compare single-test witnesses. Keep equal sets separate from strict subsets."""

from itertools import combinations


def contains(ordered, sequence):
    remaining = iter(sequence)
    return all(item in remaining for item in ordered)


def compare(first, second, checks):
    if not first or first.keys() != second.keys() or first.keys() != checks.keys():
        raise ValueError("incomplete or mismatched case inventory")
    stable = {}
    report = {
        key: []
        for key in ("unstable", "empty", "no_checks", "equal", "strict", "review")
    }
    for name in sorted(first):
        if not checks[name]:
            report["no_checks"].append(name)
        if set(first[name]) != set(second[name]):
            report["unstable"].append(name)
        elif not first[name]:
            report["empty"].append(name)
        else:
            stable[name] = set(first[name])

    for left, right in combinations(stable, 2):
        if stable[left] == stable[right]:
            report["equal"].append([left, right])
        for a, b in ((left, right), (right, left)):
            if stable[a] < stable[b]:
                report["strict"].append([a, b])
            if stable[a] <= stable[b] and checks[a] and contains(checks[a], checks[b]):
                report["review"].append([a, b])
    return report


def read_pilot(rows):
    if len(rows) < 3 or "stats" not in rows[-1]:
        raise ValueError("incomplete coverage run")
    start, *tests, finish = rows
    stats = finish["stats"]
    cases = {test["name"]: test for test in tests}
    if (
        len(cases) != len(tests)
        or set(start["expected"]) != cases.keys()
        or stats["total"] != len(cases)
        or stats["failures"]
        or stats.get("skipped")
        or stats.get("excluded")
    ):
        raise ValueError("failed, duplicate or missing cases in coverage run")
    return start, cases
