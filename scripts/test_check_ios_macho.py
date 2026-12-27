import struct
import tempfile
import unittest
from pathlib import Path

from check_ios_macho import check


def macho(platform=2, minimum=16 << 16, cpu=0x0100000C):
    command = struct.pack("<6I", 0x32, 24, platform, minimum, 0, 0)
    return struct.pack("<8I", 0xFEEDFACF, cpu, 0, 2, 1, len(command), 0, 0) + command


class CheckIOSMachOTest(unittest.TestCase):
    def check_bytes(self, data):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "server"
            path.write_bytes(data)
            return check(path)

    def test_accepts_ios_16_arm64(self):
        self.assertEqual(self.check_bytes(macho()), "16.0.0")

    def test_rejects_macos_and_simulator(self):
        for platform in (1, 7):
            with self.subTest(platform=platform), self.assertRaises(ValueError):
                self.check_bytes(macho(platform=platform))

    def test_rejects_newer_ios_and_wrong_architecture(self):
        for data in (macho(minimum=17 << 16), macho(cpu=0x01000007)):
            with self.subTest(data=data), self.assertRaises(ValueError):
                self.check_bytes(data)

    def test_rejects_truncated_file(self):
        with self.assertRaises(ValueError):
            self.check_bytes(macho()[:-1])


if __name__ == "__main__":
    unittest.main()
