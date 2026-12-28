"""Builds Data/Keys.lua, the Mythic+ stars and leagues Vetted shows in the group finder.

Input: a folder with one Tauri API `challenge-leaderboard` response per dungeon (<id>.json).
Every finished key of the season comes in those files, in time or not.

    python tools/build_keys.py <leaderboard-folder> [Data/Keys.lua]

The stars (approved formula):
  1. Each key is compared with what is normal at its level in its dungeon: chests it got minus
     the server's average chests for that dungeon and level (levels 20+ pooled).
  2. Fair average: the player's last 40 keys plus 10 "normal" keys (worth 0), so a few keys
     weigh little and many weigh almost everything. Under 5 keys the player shows as new.
  3. To stars: -0.45 or less is 1 star, +0.35 or more is 5, filled continuously in between.

Best key per dungeon is kept twice, for Tyrannical weeks and for Fortified weeks: those affixes
only come at +10 and up, so a key below +10 counts for both.

Two systems, as in League of Legends: the stars are the last keys (how they play now, like
op.gg); the league is the season (like the ranked ladder). The league comes from the season
score, the formula LKH and Tauri Achievements use: each key scores
  in time:   50 + 7.5 x level + 12.5 x fraction of the timer left
  over time: 50 + 7.5 x (level - 1) - 20 x fraction over the timer (0 past 40% over)
and the score is the sum of the best key of each dungeon. Players with stars are also numbered
by score: the top 200 are the top league, whatever their score (the leagues are in Keys.lua).

Keys made with the server's bugs (see bugged) count for nothing but the number of keys played: the
player's next best key takes their place.

The top 200 is for those who keep playing: each player has a bank of days that every day uses up and
keys fill, most of all those that help lower leagues. With the bank empty they lose points, only for
their place in the top 200 (see activity). It is worked out again from the whole season every time.
"""
import collections
import json
import os
import re
import statistics
import sys

WINDOW = 40        # last keys that count for the stars
PRIOR_KEYS = 10    # imaginary "normal" keys added to the average
MIN_KEYS = 5       # below this the player is new: no stars
LEVEL_CAP = 20     # levels from here up share one "normal"
LOW, HIGH = -0.45, 0.35  # 1 star and 5 stars
TYRANNICAL, FORTIFIED = 9, 10  # affix ids
TOP = 200  # players numbered by score, the top league

# Until this fix the last boss of Black Rook Hold was as in normal at any key level, and Court of
# Stars had several exploits and enemies whose health did not scale: they helped every group.
BUGGED_UNTIL = 1794231300  # 2026-11-09 13:35 UTC
BUGGED_DUNGEONS = {199, 210}
BUGGED_LEVEL = 10

# Activity, for the top 200.
DAY = 86400
BANK_START, BANK_MAX = 10, 10  # days
LOSS, LOSS_MAX = 5, 150        # points a day with the bank empty, and the most they lose
GIVE_BACK = 10                 # points each key that counts gives back
HELP_BELOW = 1200              # helping: someone Fresh, Casual or Pugger in the group (Keys.lua)

Run = collections.namedtuple('Run', 'time level chests dungeon players week score counts')

# API realm names -> the realm part of the name in the game (Vetted keys are "name-realm").
REALMS = {
    '[EN] Evermoon': 'evermoon',
    '[HU] Tauri WoW Server': 'tauri',
    '[HU] Warriors of Darkness': 'wod',
}


def ascii_lower(s):
    # The game's string.lower only changes A-Z; keys must match it exactly.
    return ''.join(chr(ord(c) + 32) if 'A' <= c <= 'Z' else c for c in s)


def values(x):
    return list(x.values()) if isinstance(x, dict) else (x or [])


def lua_str(s):
    return '"' + s.replace('\\', '\\\\').replace('"', '\\"') + '"'


def key_score(level, seconds, timer):
    if timer <= 0 or seconds <= 0 or seconds > timer * 1.4:
        return 0
    ratio = seconds / timer
    s = 50 + 7.5 * level + 12.5 * (1 - ratio) if ratio <= 1 else 50 + 7.5 * (level - 1) - 20 * (ratio - 1)
    return max(0, s)


def newest_version():
    """The newest release of the addon, for its "new version" notice; from the workflow, or none."""
    v = os.environ.get('VETTED_LATEST', '').strip().lstrip('v')
    return v if re.fullmatch(r'\d+\.\d+\.\d+', v) else ''


def bugged(challenge_id, level, time):
    return challenge_id in BUGGED_DUNGEONS and level >= BUGGED_LEVEL and time < BUGGED_UNTIL


def key_days(level, helps):
    """Days a key puts in the bank."""
    if helps and level >= 6:
        return 3 if level >= 10 else 2
    return 3 if level >= 15 else 2 if level >= 13 else 1 if level >= 10 else 0


def helping(group, me, scores):
    """Someone else in the group is below Pumper (players without a score are new)."""
    return any(p != me and scores.get(p, 0) < HELP_BELOW for p in group)


def activity(keys, now):
    """keys: (time, level, helps), oldest first. Returns (days left in the bank, points lost)."""
    bank, lost, last = BANK_START, 0, None
    for time, level, helps in keys:
        days = key_days(level, helps)
        if not days:
            continue
        if last is not None:
            bank, lost = spend(bank, lost, time - last)
        bank, lost, last = min(BANK_MAX, bank + days), max(0, lost - GIVE_BACK), time
    if last is None:
        return 0, LOSS_MAX
    return spend(bank, lost, now - last)


def spend(bank, lost, seconds):
    days = seconds / DAY
    if days <= bank:
        return bank - days, lost
    return 0, min(LOSS_MAX, lost + LOSS * (days - bank))


def main(src, out):
    dungeons, runs = [], []  # runs: Run; week is the affix 9/10/None, counts is False for bugged keys
    skipped_realms = collections.Counter()
    latest = 0
    latest_week = [0, None]  # affix of the newest key that has one: this week's, as of the data
    for f in sorted(os.listdir(src), key=lambda n: (len(n), n)):
        if not f.endswith('.json'):
            continue
        r = json.load(open(os.path.join(src, f), encoding='utf-8'))['response']
        data = values(r.get('challengesdata'))
        if not data:
            continue  # dungeon not in this season
        m = r['mapdata']
        idx = len(dungeons)
        dungeons.append((m['challengeid'], m['challengemapname']))
        for run in data:
            keys = []
            for p in values(run.get('players')):
                info = p.get('playerinfo')
                if not info:
                    continue
                realm = REALMS.get(info.get('realm'))
                if not realm:
                    skipped_realms[info.get('realm')] += 1
                    continue
                keys.append(ascii_lower(info['charname']) + '-' + realm)
            t = run.get('completedtime') or 0
            ids = [a.get('id') for a in values(run.get('affixes'))]
            week = TYRANNICAL if TYRANNICAL in ids else FORTIFIED if FORTIFIED in ids else None
            if week and t > latest_week[0]:
                latest_week[:] = [t, week]
            latest = max(latest, t)
            runs.append(Run(t, run['level'], run['medal'], idx, keys, week,
                            key_score(run['level'], (run.get('completiontime') or 0) / 1000, m.get('bronzemedaltime') or 0),
                            not bugged(m['challengeid'], run['level'], t)))

    # What is normal: average chests per dungeon and level, from every key on the server that counts.
    good = [r for r in runs if r.counts]
    agg = collections.defaultdict(lambda: [0, 0])
    for r in good:
        a = agg[(r.dungeon, min(r.level, LEVEL_CAP))]
        a[0] += r.chests
        a[1] += 1
    normal = {k: s / n for k, (s, n) in agg.items()}
    # The server as a whole, every key of the season that counts: average chests and % in time.
    server_chests10 = round(10 * sum(r.chests for r in good) / len(good)) if good else 0
    server_timed = round(100 * sum(1 for r in good if r.chests > 0) / len(good)) if good else 0

    players = collections.defaultdict(list)
    for run in runs:
        for k in run[4]:
            players[k].append(run)

    recs = []  # (key, score, record without the score and number)
    stars_seen = collections.Counter()
    for key in sorted(players):
        n = len(players[key])
        mine = sorted((r for r in players[key] if r.counts), key=lambda r: r[0])
        recent = mine[-WINDOW:]
        if not mine:  # only bugged keys: new
            recs.append((key, 0, (0, n, 0, 0, 0, '/'.join([''] * len(dungeons)))))
            continue
        if n >= MIN_KEYS:
            avg = sum(r[2] - normal[(r[3], min(r[1], LEVEL_CAP))] for r in recent) / (len(recent) + PRIOR_KEYS)
            stars = max(1.0, min(5.0, 1 + 4 * (avg - LOW) / (HIGH - LOW)))
            stars10 = round(stars * 10)
            stars_seen[stars10 // 10] += 1
        else:
            stars10 = 0
        in_time = sum(1 for r in recent if r[2] > 0)  # % in time, last keys (like the chests)
        chests10 = round(10 * statistics.mean(r[2] for r in recent))  # avg chests, last keys
        # What the server gets in those same keys (dungeon and level), to compare with.
        normal10 = round(10 * statistics.mean(normal[(r[3], min(r[1], LEVEL_CAP))] for r in recent))
        # Season score: the best key of each dungeon, both weeks together.
        top = {}
        for r in mine:
            top[r[3]] = max(top.get(r[3], 0), r[6])
        score = round(sum(top.values()))
        # Best key per dungeon: highest in time (most chests on a tie); if none in time, the
        # highest one, with 0 chests. Once for Tyrannical weeks and once for Fortified.
        def bests(week):
            best = [''] * len(dungeons)
            for d in range(len(dungeons)):
                here = [r for r in mine if r[3] == d and r[5] in (None, week)]
                if not here:
                    continue
                timed = [r for r in here if r[2] > 0]
                b = max(timed or here, key=lambda r: (r[1], r[2]))
                best[d] = '%d.%d' % (b[1], b[2])
            return '/'.join(best)
        tyr, fort = bests(TYRANNICAL), bests(FORTIFIED)
        best = tyr if fort == tyr else tyr + ';' + fort  # same list both weeks (no +10 keys) is written once
        recs.append((key, score if stars10 else 0, (stars10, n, round(100 * in_time / len(recent)), chests10, normal10, best)))

    # Number the players with stars by score, less what they lost by not playing (the top TOP); ties
    # keep name order. The score of the top TOP is written with that already taken, so the list adds
    # up; everyone else keeps their whole score.
    scores = {key: score for key, score, _ in recs}
    days_left, lost = {}, {}
    for key, _, (stars10, *_) in recs:
        if stars10:
            keys = [(r.time, r.level, helping(r.players, key, scores)) for r in sorted(players[key], key=lambda r: r.time)]
            left, points = activity(keys, latest)
            days_left[key], lost[key] = round(left * 10), round(points)
    starred = [r for r in recs if r[2][0]]
    ranked = sorted(starred, key=lambda r: lost[r[0]] - r[1])[:TOP]
    number = {r[0]: i + 1 for i, r in enumerate(ranked)}
    whole = sorted(starred, key=lambda r: -r[1])[:TOP]  # the top TOP if everyone kept playing
    lines = []
    for key, score, (stars10, n, pct, chests10, normal10, best) in recs:
        shown = score - lost[key] if key in number else score
        rec = '%d:%d:%d:%d:%d:%d:%d:%s' % (stars10, n, pct, chests10, normal10, shown, number.get(key, 0), best)
        lines.append(' [%s]=%s,' % (lua_str(key), lua_str(rec)))
    active = [' [%s]="%d:%d",' % (lua_str(k), days_left[k], lost[k]) for k in sorted(set(number) | {r[0] for r in whole})]

    with open(out, 'w', encoding='utf-8', newline='\n') as f:
        f.write('-- Generated by tools/build_keys.py from the Tauri API. Do not edit by hand.\n')
        f.write('-- Player: "stars*10:keys in the season:%in time, last keys:avg chests*10, last keys:server avg chests*10 in those keys:season score:number (top 200, else 0):best per dungeon on Tyrannical weeks[;on Fortified]"\n')
        f.write('-- (each best is level.chests, / between dungeons; one list when both weeks are the same).\n')
        f.write('-- Activity, only for the top 200 and those who left it by not playing: "days left*10:points lost" (the score of the top 200 already has them taken).\n')
        f.write('VettedKeys={updated=%d,latest=%s,week=%d,serverChests=%d,serverTimed=%d,dungeons={%s},players={\n' % (
            latest, lua_str(newest_version()), latest_week[1] or 0, server_chests10, server_timed, ','.join('{%d,%s}' % (i, lua_str(n)) for i, n in dungeons)))
        f.write('\n'.join(lines))
        f.write('\n},activity={\n')
        f.write('\n'.join(active))
        f.write('\n}}\n')

    total = sum(stars_seen.values())
    print('dungeons: %d | keys: %d | players: %d (%d with stars) | %s | %.1f MB' % (
        len(dungeons), len(runs), len(players), total,
        ' '.join('%d*: %d%%' % (s, round(100 * c / max(1, total))) for s, c in sorted(stars_seen.items())),
        os.path.getsize(out) / 1e6))
    cuts = [0, 706, 1000, 1200, 1400]  # leagues 1-5 (as in Keys.lua); 6 is the top TOP
    league = collections.Counter(6 if r[0] in number else max(k + 1 for k, c in enumerate(cuts) if r[1] >= c) for r in starred)
    print('leagues:', ' | '.join('%d: %d' % (k, league[k]) for k in range(1, 7)),
          '| top %d from %d' % (TOP, ranked[-1][1] - lost[ranked[-1][0]] if ranked else 0))
    print('bugged keys left out: %d | top %d: %d lost points by not playing, %d left it' % (
        len(runs) - len(good), TOP, sum(1 for k in number if lost[k]), sum(1 for r in whole if r[0] not in number)))
    if skipped_realms:
        print('unknown realms skipped:', dict(skipped_realms))


if __name__ == '__main__':
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    here = os.path.dirname(os.path.abspath(__file__))
    main(sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else os.path.join(here, '..', 'Data', 'Keys.lua'))
