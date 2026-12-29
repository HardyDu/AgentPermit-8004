import io
import json
import unittest
from unittest.mock import Mock, patch

from demo.local import role
from demo.policy import Denied, Policy
from demo.protocol import build_chain
from demo.providers.offline import fixture
from demo.providers.ollama import LIMIT, ModelError, URL, propose
from demo.scenarios import redact
from demo.signer import Authorizer
from demo.tests.test_policy import LocalReads


class TestLocalProvider(unittest.TestCase):
    def setUp(self):
        self.system = LocalReads()
        self.context = {k: role(k) for k in ("alice", "bob", "other")}
        self.context.update(vault=self.system.vault, ignored="DO_NOT_FORWARD_THIS")
        self.opener = Mock()

    def request(self, content):
        response = json.dumps({"message": {"content": content}}).encode()
        self.opener.open.return_value = io.BytesIO(response)
        return propose("local-model:small", "Pay Bob 40", self.context, opener=self.opener)

    def test_model_gets_only_public_addresses_and_no_tools_or_authority(self):
        raw = fixture("approved", self.system.vault)
        self.assertEqual(self.request(json.dumps(raw)), raw)
        call = self.opener.open.call_args.args[0]
        self.assertEqual(call.full_url, URL)
        self.assertEqual(call.full_url, "http://127.0.0.1:11434/api/chat")
        self.assertNotIn("Authorization", call.headers)
        self.assertNotIn("DO_NOT_FORWARD_THIS", call.data.decode())
        self.assertNotIn("tools", json.loads(call.data))
        self.assertNotIn(role("authorizer"), call.data.decode())
        self.assertNotIn(role("executor"), call.data.decode())

    def test_fixture_and_model_use_the_same_policy_and_signature(self):
        service = Authorizer(self.system, Policy.local(self.system))
        chain = build_chain(self.system)
        for key in ("above_limit", "wrong_recipient"):
            response = self.request(json.dumps(fixture(key, self.system.vault)))
            with self.assertRaises(Denied):
                service.issue(chain, response)
        self.assertEqual(service.signatures, 0)
        proposal = fixture("approved", self.system.vault)
        approved = service.issue(chain, self.request(json.dumps(proposal)))
        fixture_only = Authorizer(self.system, Policy.local(self.system)).issue(chain, proposal)
        self.assertEqual(approved, fixture_only)

    def test_malformed_and_duplicate_fields_never_reach_signing(self):
        for content in ("not json", "[]", "null", '{"amount":40,"amount":80}', "x" * (LIMIT + 1)):
            with self.subTest(size=len(content)), self.assertRaises(ModelError):
                self.request(content)

    def test_timeout_returns_no_canned_proposal_or_exception_body(self):
        self.opener.open.side_effect = TimeoutError("PRIVATE_SERVER_DETAIL")
        with self.assertRaises(ModelError) as failed:
            propose("local", "Pay Bob", self.context, opener=self.opener)
        self.assertNotIn("PRIVATE_SERVER_DETAIL", str(failed.exception))

    def test_cloud_and_url_names_do_not_send_requests(self):
        for name in ("", "https://example.org", "model:cloud", "../model"):
            with self.assertRaises(ModelError):
                propose(name, "Pay Bob", self.context, opener=self.opener)
        self.opener.open.assert_not_called()

    def test_report_omits_untrusted_raw_text(self):
        clean = redact({"memo": "sensitive", "owner": "sensitive", "action": "sensitive", "amount": True})
        self.assertNotIn("sensitive", json.dumps(clean))
        self.assertEqual(clean["amount"], "invalid")

    def test_unrecognized_or_extra_fields_cannot_override_policy(self):
        response = self.request(json.dumps(dict(fixture("approved", self.system.vault), nonce=88)))
        with patch("demo.signer.test_account") as signing_account:
            with self.assertRaisesRegex(Denied, "UNEXPECTED_OR_MISSING_FIELDS"):
                Authorizer(self.system, Policy.local(self.system)).issue(build_chain(self.system), response)
            signing_account.assert_not_called()
