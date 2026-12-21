"""The policy gate: rules are data, deny beats approval beats allow, default deny."""

import unittest

from app.config import BACKEND_DIR
from app.engine.policy import PolicyEngine

DEFAULT = PolicyEngine.from_file(BACKEND_DIR / "app" / "policy_rules.json")


def ctx(args=None, domains=()):
    return {"account": {"id": "acct", "allowed_domains": list(domains)}, "args": args or {}}


class DefaultPolicyTests(unittest.TestCase):
    def test_reads_are_allowed(self):
        self.assertEqual(DEFAULT.decide(ctx(), "respond", "read").action, "allow")

    def test_destructive_steps_need_approval(self):
        d = DEFAULT.decide(ctx({"path": "a.txt"}), "fs.delete", "destructive")
        self.assertEqual((d.action, d.rule_id), ("require_approval", "destructive-needs-approval"))

    def test_writes_inside_the_workspace_are_allowed(self):
        self.assertEqual(DEFAULT.decide(ctx({"path": "notes/a.txt"}), "fs.write", "write").action, "allow")

    def test_writes_that_escape_are_denied_by_default(self):
        for path in ("../secret.txt", "/etc/passwd", "C:/x.txt", "a/../../b"):
            d = DEFAULT.decide(ctx({"path": path}), "fs.write", "write")
            self.assertEqual(d.action, "deny", path)
            self.assertIsNone(d.rule_id)

    def test_http_get_only_reaches_allowlisted_hosts(self):
        allowed = DEFAULT.decide(ctx({"url": "https://Docs.Example.org/a"}, ["docs.example.org"]), "http.get", "read")
        self.assertEqual(allowed.action, "allow")
        denied = DEFAULT.decide(ctx({"url": "https://evil.example/x"}, ["docs.example.org"]), "http.get", "read")
        self.assertEqual((denied.action, denied.rule_id), ("deny", "http-get-not-allowlisted"))

    def test_plan_may_add_approval_but_never_remove_it(self):
        d = DEFAULT.decide(ctx(), "respond", "read", requires_approval=True)
        self.assertEqual(d.action, "require_approval")


class RuleEvaluationTests(unittest.TestCase):
    def test_deny_beats_allow(self):
        engine = PolicyEngine([
            {"id": "allow-all", "match": {"effect": "destructive"}, "action": "allow"},
            {"id": "never", "match": {"tool": "fs.delete"}, "action": "deny"},
        ])
        self.assertEqual(engine.decide({}, "fs.delete", "destructive").action, "deny")

    def test_approval_beats_allow(self):
        engine = PolicyEngine([
            {"id": "allow-all", "match": {}, "action": "allow"},
            {"id": "ask", "match": {"effect": "write"}, "action": "require_approval"},
        ])
        self.assertEqual(engine.decide({}, "x", "write").action, "require_approval")

    def test_no_rule_means_deny(self):
        self.assertEqual(PolicyEngine([]).decide({}, "anything", "read").action, "deny")

    def test_bad_rules_are_rejected_at_load_time(self):
        with self.assertRaises(ValueError):
            PolicyEngine([{"id": "a", "action": "allow"}, {"id": "a", "action": "allow"}])
        with self.assertRaises(ValueError):
            PolicyEngine([{"id": "b", "action": "maybe"}])
        with self.assertRaises(ValueError):
            PolicyEngine([{"id": "c", "action": "allow", "when": [{"path": "args.x", "op": "eval"}]}])
        with self.assertRaises(ValueError):
            PolicyEngine([{"id": "d", "action": "allow", "match": {"role": "admin"}}])


if __name__ == "__main__":
    unittest.main()
