import unittest
from contextlib import redirect_stdout
from io import StringIO
from decode_ect import Reader
from limits import asv, gen, inspect
from test_decode_ect import words, table


class LimitsTests(unittest.TestCase):
    def test_voltage_formats(self):
        for v in (1,2,3):
            head = words(2,2,2,845,421)
            row = (words(0,0xffffffff,1,0) if v >= 2 else b"") + bytes(4 if v >= 3 else 16)
            data = head+words(3)+row+words(4)+row
            rates, rows = asv(Reader(data,"asv"),v)
            self.assertEqual(rates,[845,421])
            self.assertEqual(rows[1],(4,0,-1,[1,0]) if v>=2 else (4,None,None,None))
            with self.assertRaises(ValueError):
                asv(Reader(data[:-1],"asv"),v)

    def test_minmax(self):
        with self.assertRaises(ValueError):
            gen(Reader(words(6,1,1),"gen"))
        entry = words(6,1,1,3,421,1794,845,845)
        b = table(words(1)+b"0.00",[(b"MINMAX_dvfs_mif",entry)])
        data = table(b"PARA004x"+words(0),[(b"GEN",b)])
        out = StringIO()
        with redirect_stdout(out):
            inspect(data[:8]+words(len(data))+data[12:])
        self.assertIn("1 3 421 1794 845 845",out.getvalue())
