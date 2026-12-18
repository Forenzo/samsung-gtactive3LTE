import struct
import unittest
from decode_ect import decode


def words(*v):
    return struct.pack("<%dI" % len(v), *v)


def string(s):
    return words(len(s)) + s + bytes(4-len(s)%4)


def table(header, items):
    offset = len(header)+4+sum(len(string(k))+4 for k,_ in items)
    directory = header+words(len(items))
    payload = b""
    for k,v in items:
        directory += string(k)+words(offset+len(payload))
        payload += v
    return directory+payload


def sample(version=3, mode=2):
    d = words(800,200)
    if version >= 2:
        d += words(0,0xffffffff)
    if version >= 3:
        d += words(mode)
    d += words(1,2)
    d += words(0x1000) if version >= 3 and mode==2 else string(b"clk")
    d += words(800,1,200,0,9,10)
    dvfs = table(words(version)+b"0001", [(b"dvfs_mif",d),(b"dvfs_int",d)])
    locks = table(words(1)+b"0002", [(b"dvfs_mif",words(2,800,400,200,100))])
    data = table(b"PARA0001"+words(0), [(b"DVFS",dvfs),(b"MINLOCK",locks)])
    return data[:8]+words(len(data))+data[12:]


class Tests(unittest.TestCase):
    def test_formats(self):
        for v,m in [(1,1),(2,1),(3,1),(3,2)]:
            info = decode(sample(v,m)+bytes(100))
            d = info["DVFS"]["domains"]["dvfs_mif"]
            self.assertEqual(d["clocks"], ["clk" if m==1 else "0x1000"])
            self.assertEqual(d["levels"], [(800,1),(200,0)])
            self.assertEqual(d["clock_values_flat"], [9,10])
            self.assertEqual(d["resume_index"], -1)
            self.assertEqual(info["MINLOCK"]["domains"]["dvfs_mif"], [(800,400),(200,100)])

    def test_truncation(self):
        data = sample()
        for i in range(len(data)):
            with self.assertRaises(ValueError):
                decode(data[:i])

    def test_bounds_and_modes(self):
        data = sample()
        for broken in (sample(3,3), b"XXXX"+data[4:], data[:28]+words(8)+data[32:],
                       data[:12]+words(0xffffffff)+data[16:],
                       data[:-20]+words(0xffffffff)+data[-16:]):
            with self.assertRaises(ValueError):
                decode(broken)


if __name__ == "__main__":
    unittest.main()
