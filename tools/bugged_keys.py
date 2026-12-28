"""Why some keys do not count (see bugged in build_keys.py): how fast each dungeon was finished before
and after the fixes of 2026-11-09 13:35 UTC, for all of them, not only the two left out.

    python tools/bugged_keys.py <leaderboard-folder>

Each key of +10 and up is compared with the keys of the same level and period in the other dungeons
(never Court of Stars or Black Rook Hold, which would move the reference). The number is the
difference in points of the timer: -10 is finishing with 10% more of the timer left.
"""
import collections
import json
import os
import statistics
import sys

from build_keys import BUGGED_DUNGEONS, BUGGED_LEVEL, BUGGED_UNTIL, values


def main(src):
    keys, names = [], {}  # keys: (dungeon, level, before the fixes, part of the timer used)
    for f in sorted(os.listdir(src)):
        if not f.endswith('.json'):
            continue
        with open(os.path.join(src, f), encoding='utf-8') as h:
            r = json.load(h)['response']
        m = r['mapdata']
        names[m['challengeid']] = m['challengemapname']
        for run in values(r.get('challengesdata')):
            if run['level'] >= BUGGED_LEVEL and run.get('completiontime') and m.get('bronzemedaltime'):
                keys.append((m['challengeid'], run['level'], run['completedtime'] < BUGGED_UNTIL,
                             run['completiontime'] / 1000 / m['bronzemedaltime']))
    # Sum and count by dungeon, level and period, so each dungeon is left out of its own reference.
    cell = collections.defaultdict(lambda: [0, 0])
    for d, level, before, used in keys:
        c = cell[(d, level, before)]
        c[0] += used
        c[1] += 1
    print('%-24s %-28s %s' % ('', '+10 to +12: before, after', '+13 and up: before, after'))
    for d in sorted(names, key=lambda d: names[d]):
        row = []
        for low, high in ((10, 12), (13, 99)):
            for before in (True, False):
                diffs = []
                for d2, level, b, used in keys:
                    if d2 != d or b != before or not low <= level <= high:
                        continue
                    ref = [cell[(o, level, b)] for o in names if o != d and o not in BUGGED_DUNGEONS and (o, level, b) in cell]
                    n = sum(c[1] for c in ref)
                    if n >= 3:
                        diffs.append(used - sum(c[0] for c in ref) / n)
                row.append('%+6.1f (%d)' % (100 * statistics.fmean(diffs), len(diffs)) if diffs else '-')
        print('%-24s %s' % (names[d], '  '.join('%-14s' % x for x in row)))


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    main(sys.argv[1])
