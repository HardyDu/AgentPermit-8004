import unittest

from eth_utils import keccak

from demo.local import hex0
from demo.protocol import EXEC_SELECTOR, sample, transfer, vector

# Mirrors constant assertions in test/PermitHashing.t.sol. The Python encoder reads wallet JSON.
DOMAIN = "0xc91e8e28f664d786c9b89e5ad050c44018575f4fe2b0f46a38ad069557d3a08c"
HOP_TYPE = "0xe476b7ee4600fc0865f1c72578eec5d26049416abb7559d80e1a455b8585239b"
PERMIT_TYPE = "0xe1944fa0912abc4ca90822cac6bf66db9c4d9759a746ed70f597f901c4b49d15"
EXPECTED = {
    "hop-0": (
        HOP_TYPE,
        "0x01fa73643e9528cb8ff4633dda94feef2b7d524104a6254c1eb05443cff7e5f9",
        "0x964ddcb85670b89efcdbfbec097855a64a28e88b4664362ee87debb0e2277e1b",
    ),
    "hop-1": (
        HOP_TYPE,
        "0x82ea622695c92a9e82effee0a99c248a9ea15172518b8e719dd8d6262285e79f",
        "0x887e2afe515e0a3251d48d5ca830e45da7374aa9c3ef9551139af146b96d4164",
    ),
    "transfer": (
        PERMIT_TYPE,
        "0x7b8ea448ed3fca4575deee1658e82dff0f1bf6d216b41761311f4e41c70e0834",
        "0x53a37815b01c71b7a744251f0f3eaf227c0abae88e698d4da942a0fcaa1ef350",
    ),
}


class TestWireFormat(unittest.TestCase):
    def test_all_struct_hashes_type_hashes_domains_and_digests(self):
        for name, (type_hash, struct_hash, digest) in EXPECTED.items():
            with self.subTest(name=name):
                self.assertEqual(
                    vector(name),
                    dict(typeHash=type_hash, domainSeparator=DOMAIN, structHash=struct_hash, digest=digest),
                )

    def test_parent_tip_and_calldata_links(self):
        second = sample("hop-1")["message"]
        permit = sample("transfer")["message"]
        self.assertEqual(second["prevHopHash"], vector("hop-0")["structHash"])
        self.assertEqual(permit["delegationTipHash"], vector("hop-1")["structHash"])
        data = transfer(permit["owner"], second["allowedRecipient"], permit["value"])
        self.assertEqual(len(data), 100)
        self.assertEqual(data[:4].hex(), "078d3b79")
        self.assertEqual(hex0(keccak(data)), permit["calldataHash"])
        self.assertEqual(EXEC_SELECTOR.hex(), "994450ef")
