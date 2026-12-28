"""python -m unittest discover tools/tests"""
import json, os, re, sys, tempfile, unittest
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
import build_keys as b

DAY = 86400
CUT = b.BUGGED_UNTIL


def run(t, level, chests=1, d=0, players=('a-evermoon',), counts=True):
    return b.Run(t, level, chests, d, list(players), None, 100, counts)


class Version(unittest.TestCase):
    def test_only_a_version(self):
        for given, out in (('v2.0.9', '2.0.9'), ('', ''), ('"};os.exit()', ''), ('data', '')):
            os.environ['VETTED_LATEST'] = given
            self.assertEqual(b.newest_version(), out)
        del os.environ['VETTED_LATEST']


class Bugged(unittest.TestCase):
    def test_only_those_dungeons_level_and_dates(self):
        self.assertTrue(b.bugged(210, 10, CUT - 1))
        self.assertTrue(b.bugged(199, 24, CUT - 1))
        self.assertFalse(b.bugged(210, 9, CUT - 1))
        self.assertFalse(b.bugged(210, 10, CUT))
        self.assertFalse(b.bugged(198, 20, CUT - 1))


class Gain(unittest.TestCase):
    def test_table(self):
        alone = {5: 0, 6: 0, 9: 0, 10: 1, 12: 1, 13: 2, 14: 2, 15: 3, 22: 3}
        helping = {5: 0, 6: 2, 9: 2, 10: 3, 12: 3, 13: 3, 14: 3, 15: 3, 22: 3}
        for level, days in alone.items(): self.assertEqual(b.key_days(level, False), days, level)
        for level, days in helping.items(): self.assertEqual(b.key_days(level, True), days, level)


class Activity(unittest.TestCase):
    def act(self, keys, now): return b.activity([(t * DAY, l, h) for t, l, h in keys], now * DAY)

    def test_starts_full(self):
        self.assertEqual(self.act([(0, 10, False)], 0), (10, 0))

    def test_never_over_ten(self):
        self.assertEqual(self.act([(0, 15, False)] * 9, 0), (10, 0))

    def test_a_day_costs_one(self):
        self.assertEqual(self.act([(0, 10, False)], 4), (6, 0))

    def test_empty_loses_five_a_day_up_to_150(self):
        self.assertEqual(self.act([(0, 10, False)], 12), (0, 10))
        self.assertEqual(self.act([(0, 10, False)], 400), (0, 150))

    def test_each_key_gives_ten_back(self):
        self.assertEqual(self.act([(0, 10, False), (400, 10, False)], 400), (1, 140))
        self.assertEqual(self.act([(0, 10, False), (11, 10, False)], 11), (1, 0))

    def test_low_keys_only_count_helping(self):
        self.assertEqual(self.act([(0, 10, False), (5, 8, False)], 5), (5, 0))
        self.assertEqual(self.act([(0, 10, False), (5, 8, True)], 5), (7, 0))

    def test_no_key_that_counts(self):
        self.assertEqual(self.act([(0, 5, False)], 1), (0, 150))


class Helping(unittest.TestCase):
    def test_not_yourself_and_below_pumper(self):
        s = {'a': 500, 'low': 1199, 'high': 1200}
        self.assertFalse(b.helping(['a', 'high'], 'a', s))
        self.assertTrue(b.helping(['a', 'low'], 'a', s))
        self.assertTrue(b.helping(['a', 'unknown'], 'a', s))


class File(unittest.TestCase):
    """A small leaderboard through main(): the next best key counts instead of a bugged one."""
    def build(self, dungeons):
        with tempfile.TemporaryDirectory() as src:
            for cid, runs in dungeons.items():
                data = [dict(completiontime=1000000, completedtime=t, medal=m, level=l, affixes=[],
                             players=[dict(playerinfo=dict(charname=n, realm='[EN] Evermoon')) for n in who]) for t, l, m, who in runs]
                with open(os.path.join(src, '%d.json' % cid), 'w') as f:
                    json.dump(dict(response=dict(mapdata=dict(challengeid=cid, challengemapname='D%d' % cid, bronzemedaltime=2000), challengesdata=data)), f)
            out = os.path.join(src, 'Keys.lua')
            b.main(src, out)
            return open(out, encoding='utf-8').read()

    def rec(self, text, name): return re.search(r'^ \["%s-evermoon"\]="([^"]*)"' % name, text, re.M).group(1).split(':')

    def test_next_best_key(self):
        text = self.build({210: [(CUT - 5, 20, 3, ['X']), (CUT + 5, 12, 1, ['X'])] + [(CUT + 6 + i, 5, 1, ['X']) for i in range(4)]})
        r = self.rec(text, 'x')
        self.assertEqual(r[1], '6')  # every key played
        self.assertEqual(r[5], str(round(50 + 7.5 * 12 + 12.5 / 2)))
        self.assertEqual(r[7], '12.1')

    def test_only_bugged_keys_is_new(self):
        text = self.build({210: [(CUT - 9 + i, 20, 3, ['X']) for i in range(6)], 198: [(CUT, 2, 1, ['Y'])]})
        self.assertEqual(self.rec(text, 'x')[0], '0')

    def test_the_score_shown_has_the_lost_points_taken(self):
        idle = [(CUT + i, 15, 1, ['X']) for i in range(5)]
        text = self.build({198: idle + [(CUT + 20 * DAY, 2, 1, ['Y'])]})
        full = round(50 + 7.5 * 15 + 12.5 / 2)
        self.assertEqual(self.rec(text, 'x')[5], str(full - 50))  # 10 days in the bank, 20 idle
        self.assertIn('["x-evermoon"]="0:50"', text.split('activity={')[1])


if __name__ == '__main__':
    unittest.main()
