"""Exercise the shipped verifier's public input format without contacting any provider."""
from pathlib import Path
import subprocess
import unittest

EXE = Path(__file__).with_name('Market Orbit.app') / 'Contents/MacOS/VerifyLive'
SOURCES = ['Finnhub', 'Twelve Data', 'Alpaca', 'Massive']


def verify(price=100, prior=100, latest=1000, other=1000, sources=SOURCES,
           base=100, previous=100):
    rows = ''.join(f"{src}\t{price if i==3 else base}\t{prior if i==3 else previous}\t{latest if i==3 else other}\n"
                   for i, src in enumerate(sources))
    result = subprocess.run([str(EXE), "1000"], input=rows, text=True, check=True,
                            capture_output=True, timeout=5)
    return result.stdout.strip().split("\t")


class VerifiedMovers(unittest.TestCase):
    def test_price_boundary(self):
        for price in (99.9,100.1,100.099999):
            self.assertEqual(verify(price=price)[0],"Pass")
        for price in (99.899999,100.100001):
            self.assertIn("Prices differ",verify(price=price)[1])

    def test_previous_close_boundary(self):
        for value in (99.99,100.01,100.009999):
            self.assertEqual(verify(prior=value)[0],"Pass")
        for value in (99.989999,100.010001):
            self.assertIn("Previous closes",verify(prior=value)[1])

    def test_time_boundaries(self):
        for latest,other in [(910,910),(1005,1005),(970,1000)]:
            self.assertEqual(verify(latest=latest,other=other)[0],"Pass")
        for latest,other,reason in [(909.999,910,"Stale"),(1005.001,1000,"Future"),(969.999,1000,"Mismatched")]:
            self.assertIn(reason,verify(latest=latest,other=other)[1])

    def test_bad_values(self):
        for price in (0,-1,"NaN","Infinity","-Infinity","", "invalid"):
            self.assertEqual(verify(price=price)[0],"Review")
        self.assertEqual(verify(prior=0)[0],"Review")
        self.assertEqual(verify(latest=0)[0],"Review")
        self.assertEqual(verify(base="1e308",price="1e308",prior="1e-308",previous="1e-308")[0],"Review")
        self.assertEqual(float(verify(base="1e308",price="1e308")[1]),1e308)

    def test_sources(self):
        for group in ([],SOURCES[:3], SOURCES+["Extra"], SOURCES[:3]+[SOURCES[1]]):
            self.assertEqual(verify(sources=group)[0],"Review")
        self.assertEqual(verify(sources=SOURCES[::-1])[0],"Pass")
