#!/usr/bin/env python3
"""Offline regression tests: python3 scripts/t575-ect/test_ect_capture.py."""
import hashlib
from pathlib import Path
import struct
import tempfile
import unittest
import ect_capture as e


class CaptureTests(unittest.TestCase):
    def fixture(self):
        data = bytearray(e.LOG_SIZE)
        blob = b'PARA' + bytes(range(256)) * 799 + bytes(252)
        self.assertEqual(len(blob), e.ECT_SIZE)
        data[e.ECT_OFFSET:e.HANDOFF_OFFSET] = blob
        w = [0] * 32
        w[0], w[1], w[2], w[19], w[23] = 0x48434c55, 1, 42, 7, e.PARA_MAGIC
        struct.pack_into('<32I', data, e.HANDOFF_OFFSET, *w)
        struct.pack_into('<8I', data, e.META_OFFSET, e.ECT_MAGIC, 1, 42, e.ECT_SIZE, e.fnv1a(blob), e.ECT_SOURCE, e.PARA_MAGIC, 0)
        return data, blob

    def test_valid(self):
        data, blob = self.fixture()
        self.assertEqual(e.validate_snapshot(data), (blob, 42))
        self.assertEqual(e.fnv1a(b'hello'), 0x4f9f2cab)

    def test_reject_stale(self):
        data, _ = self.fixture()
        struct.pack_into('<I', data, e.HANDOFF_OFFSET+8, 43)
        with self.assertRaises(ValueError):
            e.validate_snapshot(data)

    def test_reject_corruption(self):
        data, _ = self.fixture()
        data[e.ECT_OFFSET + e.ECT_SIZE - 1] ^= 1
        with self.assertRaises(ValueError):
            e.validate_snapshot(data)

    def test_reject_incomplete_boot(self):
        data, _ = self.fixture()
        struct.pack_into('<I', data, e.HANDOFF_OFFSET + 19*4, 4)
        with self.assertRaises(ValueError):
            e.validate_snapshot(data)

    def test_reject_unpublished(self):
        data, _ = self.fixture()
        struct.pack_into('<I', data, e.META_OFFSET, 0)
        with self.assertRaises(ValueError):
            e.validate_snapshot(data)

    def test_layout(self):
        self.assertEqual(e.ECT_OFFSET + e.ECT_SIZE, e.HANDOFF_OFFSET)
        self.assertLessEqual(e.META_OFFSET+64,e.LOG_SIZE)
        self.assertGreaterEqual(e.META_OFFSET,e.HANDOFF_OFFSET+128)
        self.assertEqual(e.HANDOFF_OFFSET+4096,e.LOG_SIZE)


class BootTests(unittest.TestCase):
    def fixture(self, recovery):
        page = 2048
        header = bytearray(page)
        header[:8] = b'ANDROID!'
        parts = [b'K'*2100,b'R'*5200,b'S'*16,b'X'*100 if recovery else b'',b'D'*200]
        for off, value in zip([8,16,24,1632,1648],map(len,parts)):
            struct.pack_into('<I',header,off,value)
        struct.pack_into('<II',header,36,page,2)
        struct.pack_into('<I',header,1644,1660)
        if recovery:
            struct.pack_into('<Q',header,1636,page+sum(e.align(len(p),page) for p in parts[:3]))
        digest = hashlib.sha1()
        for p in parts:
            digest.update(p);digest.update(struct.pack('<I',len(p)))
        header[576:596]=digest.digest()
        original=bytes(header)+b''.join(p.ljust(e.align(len(p),page),b'\0') for p in parts)+b'SEANDROIDENFORCE'
        footer=bytearray(64);footer[:4]=b'AVBf';struct.pack_into('>Q',footer,12,len(original))
        return original.ljust(e.PARTITION_SIZE-64,b'\0')+footer

    def test_size_changes(self):
        for recovery in (False,True):
            old=self.fixture(recovery)
            for size in (64,2200,8001):
                loader=bytearray(size);loader[56:60]=b'ARM\x64'
                new=e.repack(old,loader)
                _,parts,h=e.android_parts(new)
                self.assertEqual(parts['kernel'],loader)
                self.assertEqual(new[576:596],h)
                self.assertTrue(new.endswith(b'SEANDROIDENFORCE'))
                self.assertEqual({k:v for k,v in parts.items() if k!='kernel'}, {k:v for k,v in e.android_parts(old)[1].items() if k!='kernel'})

    def test_payload_alignment(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/'data';p.write_bytes(b'payload')
            loader=bytearray(8192);loader[56:60]=b'ARM\x64';loader[4096:4103]=p.read_bytes()
            e.check_payloads(loader,[p])
            loader[4096]=0
            with self.assertRaises(ValueError):e.check_payloads(loader,[p])


if __name__ == '__main__':
    unittest.main()
