"""Offline port checks. No listener, VPN, terminal input or account required."""
import unittest

from gateway import forwarded_port, parse_port


class PortTest(unittest.TestCase):
    def test_boundaries(self):
        for port in (1024, 43210, 65535):
            self.assertEqual(parse_port(str(port)), port)

    def test_reserved_and_out_of_range(self):
        for port in (0, 1023, 47360, 47380, 47387, 65536):
            with self.subTest(port=port), self.assertRaises(ValueError):
                parse_port(str(port))

    def test_ascii_only(self):
        for raw in ("", " 1234", "+1234", "1234 ", "1234\n", "１２３４", "0001234"):
            with self.subTest(raw=raw), self.assertRaises(ValueError):
                parse_port(raw)

    def test_strict_type(self):
        for value in (None, False, "1234", 1234.5):
            with self.subTest(value=value), self.assertRaises(ValueError):
                forwarded_port(value)


if __name__ == "__main__":
    unittest.main()
