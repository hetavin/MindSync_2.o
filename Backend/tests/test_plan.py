"""Static validation, plan schema and data-flow references."""

import unittest

from pydantic import ValidationError

from app.engine.errors import PermanentError, PlanError
from app.engine.models import Plan
from app.engine.plan import validate_plan
from app.engine.refs import resolve
from app.engine.tools import Tool, ToolRegistry


async def _noop(ctx, **kwargs):
    return {}


REGISTRY = ToolRegistry([
    Tool("read.one", _noop, effect="read", required=("x",), optional=("y",)),
    Tool("write.one", _noop, effect="write", required=("path",)),
])


def plan(*steps):
    return Plan.model_validate({"plan_version": "1", "steps": list(steps)})


class PlanValidationTests(unittest.TestCase):
    def test_references_become_dependencies(self):
        p = plan(
            {"id": "a", "tool": "read.one", "args": {"x": 1}},
            {"id": "b", "tool": "write.one", "args": {"path": "{{steps.a.output.name}}"}},
        )
        deps = validate_plan(p, REGISTRY)
        self.assertEqual(deps, {"a": set(), "b": {"a"}})

    def test_unknown_tool_is_rejected(self):
        with self.assertRaises(PlanError) as ctx:
            validate_plan(plan({"id": "a", "tool": "shell.exec"}), REGISTRY)
        self.assertIn("unknown tool 'shell.exec'", " ".join(ctx.exception.errors))

    def test_required_and_unexpected_arguments(self):
        with self.assertRaises(PlanError) as ctx:
            validate_plan(plan({"id": "a", "tool": "read.one", "args": {"zzz": 1}}), REGISTRY)
        text = " ".join(ctx.exception.errors)
        self.assertIn("missing required argument 'x'", text)
        self.assertIn("unexpected argument 'zzz'", text)

    def test_duplicate_ids(self):
        with self.assertRaises(PlanError) as ctx:
            validate_plan(plan({"id": "a", "tool": "read.one", "args": {"x": 1}},
                               {"id": "a", "tool": "read.one", "args": {"x": 2}}), REGISTRY)
        self.assertIn("duplicate step id 'a'", ctx.exception.errors)

    def test_unknown_dependency_and_reference(self):
        with self.assertRaises(PlanError) as ctx:
            validate_plan(plan(
                {"id": "a", "tool": "read.one", "args": {"x": "{{steps.ghost.output.v}}"}, "depends_on": ["nobody"]},
            ), REGISTRY)
        text = " ".join(ctx.exception.errors)
        self.assertIn("depends_on unknown step 'nobody'", text)
        self.assertIn("reference to unknown step 'ghost'", text)

    def test_cycle_is_detected(self):
        with self.assertRaises(PlanError) as ctx:
            validate_plan(plan(
                {"id": "a", "tool": "read.one", "args": {"x": 1}, "depends_on": ["b"]},
                {"id": "b", "tool": "read.one", "args": {"x": 1}, "depends_on": ["a"]},
            ), REGISTRY)
        self.assertTrue(any(e.startswith("dependency cycle") for e in ctx.exception.errors))

    def test_self_reference_is_rejected(self):
        with self.assertRaises(PlanError) as ctx:
            validate_plan(plan({"id": "a", "tool": "read.one", "args": {"x": "{{steps.a.output.v}}"}}), REGISTRY)
        self.assertIn("references its own output", " ".join(ctx.exception.errors))

    def test_malformed_reference(self):
        with self.assertRaises(PlanError) as ctx:
            validate_plan(plan({"id": "a", "tool": "read.one", "args": {"x": "{{steps.a}}"}}), REGISTRY)
        self.assertIn("malformed reference", " ".join(ctx.exception.errors))

    def test_schema_rejects_bad_ids_extra_fields_and_empty_plans(self):
        with self.assertRaises(ValidationError):
            plan({"id": "1bad", "tool": "read.one"})
        with self.assertRaises(ValidationError):
            plan({"id": "a", "tool": "read.one", "eval": "os.system('x')"})
        with self.assertRaises(ValidationError):
            Plan.model_validate({"plan_version": "1", "steps": []})
        with self.assertRaises(ValidationError):
            Plan.model_validate({"plan_version": "2", "steps": [{"id": "a", "tool": "read.one"}]})


class ReferenceTests(unittest.TestCase):
    def test_whole_reference_keeps_its_type(self):
        self.assertEqual(resolve({"items": "{{steps.a.output.items}}"}, {"a": {"items": [1, 2]}}), {"items": [1, 2]})

    def test_embedded_reference_becomes_text(self):
        self.assertEqual(resolve("hi {{steps.a.output.name}}!", {"a": {"name": "Ann"}}), "hi Ann!")

    def test_list_index(self):
        self.assertEqual(resolve("{{steps.a.output.items.1}}", {"a": {"items": ["x", "y"]}}), "y")

    def test_missing_path_is_a_permanent_error(self):
        with self.assertRaises(PermanentError):
            resolve("{{steps.a.output.nope}}", {"a": {"items": []}})


if __name__ == "__main__":
    unittest.main()
