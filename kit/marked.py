"""Leaves out what belongs to a feature that isn't ready yet. The listing, review notes, pictures, site and policy use it.

    [[streaks]]• See how long you've kept going       one line, kept once app.toml says streaks = "ready"
    [[!streaks]]• Streaks are coming                  the opposite: kept until then
    [[streaks]]                                       alone on a line, it covers everything down to [[end]]
    ...
    [[end]]
"""
import re

MARK = re.compile(r"\s*\[\[(!?)([\w-]+)\]\]")
TO_FILL = "FILL IN"


class Problem(Exception):
    pass


def ready(name, features, where):
    if name not in features: raise Problem(f'{where}: "{name}" isn\'t listed under [features] in app.toml')
    if features[name] not in ("building", "ready"):
        raise Problem(f'app.toml: {name} is "{features[name]}", but only "building" and "ready" mean something')
    return features[name] == "ready"


def building(features):
    return [name for name in features if not ready(name, features, "app.toml")]


def show(text, features, where):
    """The text without the marks, and without what isn't ready."""
    lines, block, keep = [], None, True
    for number, line in enumerate(text.splitlines(), 1):
        place = f"{where} line {number}"
        mark = MARK.match(line)
        if not mark:
            if keep: lines.append(line)
            continue
        rest = line[mark.end():]
        if mark[2] == "end":
            if block is None: raise Problem(f"{place}: [[end]] without a start")
            block, keep = None, True
            continue
        wanted = ready(mark[2], features, place) != bool(mark[1])
        if rest.strip():
            if keep and wanted: lines.append(rest)
        elif block is not None: raise Problem(f"{place}: a block inside the block from line {block}")
        else: block, keep = number, wanted
    if block is not None: raise Problem(f"{where} line {block}: no [[end]] for this block")
    return "\n".join(lines).strip("\n")


def to_fill(text, where):
    return [f"{where} line {number}: {line.strip()[:90]}" for number, line in enumerate(text.splitlines(), 1) if TO_FILL in line]
