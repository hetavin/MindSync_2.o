"""The execution engine: data flow, retries, timeouts, failure policy, approvals, cancel and resume."""

import asyncio
import tempfile
import time
import unittest
from pathlib import Path

from app.engine.errors import Conflict, PermanentError, TransientError
from app.engine.runner import args_hash
from app.engine.tools import Tool, ToolRegistry
from tests.helpers import EngineHarness


def make_tools(calls: dict):
    """Tools that record how often they ran. Behaviour is set per test through `script`."""

    async def produce(ctx):
        calls["produce"] = calls.get("produce", 0) + 1
        return {"items": ["a", "b", "c"], "name": "report"}

    async def consume(ctx, text):
        calls["consume"] = calls.get("consume", 0) + 1
        return {"got": text}

    async def flaky(ctx):
        calls["flaky"] = calls.get("flaky", 0) + 1
        if calls["flaky"] <= 2:
            raise TransientError("temporary glitch")
        return {"ok": True}

    async def always_transient(ctx, path):
        calls["write"] = calls.get("write", 0) + 1
        raise TransientError("connection reset")

    async def bad_input(ctx):
        calls["bad"] = calls.get("bad", 0) + 1
        raise PermanentError("bad input")

    async def slow(ctx):
        await asyncio.sleep(1.0)
        return {"late": True}

    async def remove(ctx, path):
        calls["delete"] = calls.get("delete", 0) + 1
        return {"deleted": path}

    async def boom(ctx):
        raise PermanentError("this step always fails")

    return ToolRegistry([
        Tool("produce", produce, effect="read", timeout_s=5),
        Tool("consume", consume, effect="read", required=("text",), timeout_s=5),
        Tool("flaky", flaky, effect="read", timeout_s=5),
        Tool("write.thing", always_transient, effect="write", required=("path",), timeout_s=5),
        Tool("bad", bad_input, effect="read", timeout_s=5),
        Tool("slow", slow, effect="read", timeout_s=0.05),
        Tool("remove", remove, effect="destructive", required=("path",), timeout_s=5),
        Tool("boom", boom, effect="read", timeout_s=5),
    ])


class EngineTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.calls: dict = {}
        self.h = EngineHarness(Path(self.tmp.name), make_tools(self.calls))

    def tearDown(self):
        self.tmp.cleanup()

    def test_outputs_flow_between_steps(self):
        run_id = self.h.create_run({"plan_version": "1", "steps": [
            {"id": "p", "tool": "produce"},
            {"id": "c", "tool": "consume", "args": {"text": "{{steps.p.output.items.1}}"}},
        ]})
        run = self.h.run(run_id)
        steps = self.h.steps(run_id)
        self.assertEqual(run["status"], "succeeded")
        self.assertEqual(steps["c"]["output"], {"got": "b"})

    def test_reads_are_retried_until_they_succeed(self):
        run_id = self.h.create_run({"plan_version": "1", "steps": [
            {"id": "f", "tool": "flaky", "retry": {"max_attempts": 3, "backoff_s": 0}},
        ]})
        self.h.run(run_id)
        step = self.h.steps(run_id)["f"]
        self.assertEqual(step["status"], "succeeded")
        self.assertEqual(step["attempts"], 3)

    def test_writes_are_not_retried_unless_idempotent(self):
        plan = {"plan_version": "1", "steps": [
            {"id": "w", "tool": "write.thing", "args": {"path": "x"}, "retry": {"max_attempts": 3, "backoff_s": 0}},
        ]}
        run_id = self.h.create_run(plan)
        self.h.run(run_id)
        step = self.h.steps(run_id)["w"]
        self.assertEqual((step["status"], step["attempts"]), ("failed", 1))

        plan["steps"][0]["retry"]["idempotent"] = True
        run_id = self.h.create_run(plan)
        self.h.run(run_id)
        step = self.h.steps(run_id)["w"]
        self.assertEqual((step["status"], step["attempts"]), ("failed", 3))

    def test_permanent_errors_fail_fast(self):
        run_id = self.h.create_run({"plan_version": "1", "steps": [
            {"id": "b", "tool": "bad", "retry": {"max_attempts": 4, "backoff_s": 0}},
        ]})
        self.h.run(run_id)
        step = self.h.steps(run_id)["b"]
        self.assertEqual((step["status"], step["attempts"], step["error"]), ("failed", 1, "bad input"))

    def test_timeouts_are_enforced(self):
        run_id = self.h.create_run({"plan_version": "1", "steps": [{"id": "s", "tool": "slow"}]})
        self.h.run(run_id)
        step = self.h.steps(run_id)["s"]
        self.assertEqual(step["status"], "failed")
        self.assertIn("timed out", step["error"])

    def test_on_failure_continue_keeps_independent_branches(self):
        run_id = self.h.create_run({"plan_version": "1", "steps": [
            {"id": "a", "tool": "boom", "on_failure": "continue"},
            {"id": "b", "tool": "produce"},
            {"id": "c", "tool": "consume", "args": {"text": "{{steps.a.output.x}}"}},
        ]})
        run = self.h.run(run_id)
        steps = self.h.steps(run_id)
        self.assertEqual(run["status"], "failed")
        self.assertEqual(steps["a"]["status"], "failed")
        self.assertEqual(steps["b"]["status"], "succeeded")
        self.assertEqual(steps["c"]["status"], "skipped")

    def test_on_failure_abort_stops_the_run(self):
        run_id = self.h.create_run({"plan_version": "1", "steps": [
            {"id": "a", "tool": "boom"},
            {"id": "b", "tool": "consume", "args": {"text": "{{steps.a.output.x}}"}, "depends_on": []},
            {"id": "c", "tool": "produce", "depends_on": ["b"]},
        ]})
        run = self.h.run(run_id)
        steps = self.h.steps(run_id)
        self.assertEqual(run["status"], "failed")
        self.assertEqual(run["error"], "a required step failed")
        self.assertEqual(steps["a"]["status"], "failed")
        self.assertEqual(steps["b"]["status"], "skipped")
        self.assertEqual(steps["c"]["status"], "skipped")
        self.assertNotIn("produce", self.calls)

    def test_policy_deny_stops_the_step_before_it_runs(self):
        # fs.write is not registered here, so use a write tool and a path the policy refuses
        run_id = self.h.create_run({"plan_version": "1", "steps": [
            {"id": "w", "tool": "write.thing", "args": {"path": "../escape"}, "on_failure": "continue"},
        ]})
        self.h.run(run_id)
        step = self.h.steps(run_id)["w"]
        self.assertEqual(step["status"], "failed")
        self.assertIn("denied by policy", step["error"])
        self.assertNotIn("write", self.calls)

    def test_destructive_step_waits_for_approval_then_runs_once(self):
        run_id = self.h.create_run({"plan_version": "1", "steps": [
            {"id": "d", "tool": "remove", "args": {"path": "old.txt"}},
        ]})
        run = self.h.run(run_id)
        self.assertEqual(run["status"], "waiting_approval")
        self.assertNotIn("delete", self.calls)

        approval = self.h.store.latest_approval(run_id, "d")
        self.assertEqual(approval["status"], "pending")
        self.assertEqual(approval["resolved_args"], {"path": "old.txt"})

        self.h.decide(approval["id"], "approve", approval["args_hash"])
        run = self.h.store.get_run(self.h.account_id, run_id)
        self.assertEqual(run["status"], "succeeded")
        self.assertEqual(self.calls["delete"], 1)

    def test_denied_approval_skips_the_step_and_its_dependents(self):
        run_id = self.h.create_run({"plan_version": "1", "steps": [
            {"id": "d", "tool": "remove", "args": {"path": "old.txt"}},
            {"id": "after", "tool": "consume", "args": {"text": "{{steps.d.output.deleted}}"}},
        ]})
        self.h.run(run_id)
        approval = self.h.store.latest_approval(run_id, "d")
        self.h.decide(approval["id"], "deny")
        run = self.h.store.get_run(self.h.account_id, run_id)
        steps = self.h.steps(run_id)
        self.assertEqual(run["status"], "failed")
        self.assertEqual(steps["d"]["status"], "skipped")
        self.assertEqual(steps["d"]["reason"], "approval denied")
        self.assertEqual(steps["after"]["status"], "skipped")
        self.assertNotIn("delete", self.calls)

    def test_approval_is_bound_to_the_exact_arguments(self):
        run_id = self.h.create_run({"plan_version": "1", "steps": [
            {"id": "d", "tool": "remove", "args": {"path": "old.txt"}},
        ]})
        self.h.run(run_id)
        approval = self.h.store.latest_approval(run_id, "d")
        with self.assertRaises(Conflict):
            self.h.decide(approval["id"], "approve", args_hash_of({"path": "other.txt"}))
        self.assertEqual(self.h.store.latest_approval(run_id, "d")["status"], "pending")

    def test_approval_is_single_use(self):
        run_id = self.h.create_run({"plan_version": "1", "steps": [
            {"id": "d", "tool": "remove", "args": {"path": "old.txt"}},
        ]})
        self.h.run(run_id)
        approval = self.h.store.latest_approval(run_id, "d")
        self.h.decide(approval["id"], "approve", approval["args_hash"])
        with self.assertRaises(Conflict):
            self.h.decide(approval["id"], "approve", approval["args_hash"])
        self.assertIsNotNone(self.h.store.approval(self.h.account_id, approval["id"])["used_at"])

    def test_plan_flag_can_require_approval_of_a_read(self):
        run_id = self.h.create_run({"plan_version": "1", "steps": [
            {"id": "p", "tool": "produce", "requires_approval": True},
        ]})
        self.assertEqual(self.h.run(run_id)["status"], "waiting_approval")
        self.assertNotIn("produce", self.calls)

    def test_cancel_stops_waiting_steps(self):
        run_id = self.h.create_run({"plan_version": "1", "steps": [
            {"id": "d", "tool": "remove", "args": {"path": "old.txt"}},
            {"id": "p", "tool": "produce", "depends_on": ["d"]},
        ]})
        self.h.run(run_id)
        self.h.cancel(run_id)
        run = self.h.store.get_run(self.h.account_id, run_id)
        steps = self.h.steps(run_id)
        self.assertEqual(run["status"], "cancelled")
        self.assertEqual(steps["d"]["status"], "cancelled")
        self.assertEqual(steps["p"]["status"], "cancelled")
        self.assertEqual(self.h.store.approvals_for_run(run_id)[0]["status"], "cancelled")

    def test_resume_keeps_succeeded_steps(self):
        run_id = self.h.create_run({"plan_version": "1", "steps": [
            {"id": "p", "tool": "produce"},
            {"id": "c", "tool": "consume", "args": {"text": "{{steps.p.output.name}}"}},
        ]})
        # Simulate a crash after step p finished: its result is saved, the run is still running.
        self.h.store.update_step(run_id, "p", status="succeeded", output={"items": [], "name": "saved"})
        run = self.h.run(run_id)
        self.assertEqual(run["status"], "succeeded")
        self.assertNotIn("produce", self.calls)
        self.assertEqual(self.h.steps(run_id)["c"]["output"], {"got": "saved"})

    def test_wall_time_budget_aborts_the_run(self):
        run_id = self.h.create_run({"plan_version": "1", "steps": [{"id": "p", "tool": "produce"}]})
        self.h.store.set_run_deadline(run_id, time.time() - 1)
        run = self.h.run(run_id)
        self.assertEqual(run["status"], "failed")
        self.assertIn("wall-time budget", run["error"])
        self.assertNotIn("produce", self.calls)


def args_hash_of(args):
    return args_hash(args)


if __name__ == "__main__":
    unittest.main()
