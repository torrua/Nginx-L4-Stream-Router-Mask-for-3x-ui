"""Unit tests for AmneziaWG 2.0/3.1 parameter validator."""

import base64
import unittest
from pathlib import Path

SRC = Path(__file__).resolve().parent.parent / "src" / "awg" / "manage_clients.py"


def _load_validator():
    import re
    text = SRC.read_text(encoding="utf-8")
    snippet = (
        "_AWG_SIGNATURE_TAGS ="
        + text.split("_AWG_SIGNATURE_TAGS =")[1].split("PRIMARY_DNS =")[0]
    )
    ns = {"re": re, "base64": base64}
    exec(snippet, ns)
    return ns["validate_awg_params"]


validate_awg_params = _load_validator()


class TestAwgValidator(unittest.TestCase):
    def test_valid_awg31_params(self):
        hpk = base64.b64encode(b"\x01" * 32).decode("ascii")
        errs = validate_awg_params({
            "HeaderProtectionKey": hpk,
            "S1": "16", "S2": "16", "S3": "16", "S4": "16",
            "Jmin": "40", "Jmax": "70",
            "H1": "100-199", "H2": "200-299", "H3": "300-399", "H4": "400-499",
            "ContentPaddingAddition": "1-32",
            "RekeyAfterTime": "60-110",
            "I1": "<r 2><b 0xdeadbeef>",
            "AllowedIPs": "0.0.0.0/0",
        })
        self.assertEqual(errs, [])

    def test_hpk_requires_s1_to_s4_at_least_12(self):
        hpk = base64.b64encode(b"\x02" * 32).decode("ascii")
        errs = validate_awg_params({
            "HeaderProtectionKey": hpk,
            "S1": "8", "S2": "16", "S3": "16", "S4": "11",
        })
        self.assertTrue(any("S1" in e for e in errs))
        self.assertTrue(any("S4" in e for e in errs))

    def test_h_headers_overlap_rejected(self):
        errs = validate_awg_params({"H1": "10-20", "H2": "20-30"})
        self.assertTrue(any("H1 and H2 overlap" in e for e in errs))

    def test_h_header_overlaps_default_rejected(self):
        # H2 unset defaults to 2
        errs = validate_awg_params({"H1": "1-3"})
        self.assertTrue(any("H1 and H2 overlap" in e for e in errs))

    def test_jmin_greater_than_jmax_rejected(self):
        errs = validate_awg_params({"Jmin": "80", "Jmax": "40"})
        self.assertTrue(any("Jmin" in e for e in errs))

    def test_invalid_signature_tag_rejected(self):
        errs = validate_awg_params({"I1": "<bogus 123>"})
        self.assertTrue(any("I1" in e for e in errs))

    def test_ipv6_default_route_rejected(self):
        errs = validate_awg_params({"AllowedIPs": "0.0.0.0/0, ::/0"})
        self.assertTrue(any("::/0" in e for e in errs))


if __name__ == "__main__":
    unittest.main()
