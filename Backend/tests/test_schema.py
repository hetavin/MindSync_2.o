import unittest

from app.db import SCHEMA, _postgres_statements


class PostgresSchemaTests(unittest.TestCase):
    def test_every_statement_is_a_complete_create(self):
        # Comments with a semicolon once split the script into broken statements on PostgreSQL.
        for statement in _postgres_statements(SCHEMA):
            sql = "\n".join(line for line in statement.splitlines() if not line.lstrip().startswith("--")).strip()
            self.assertTrue(sql.upper().startswith("CREATE"), statement[:80])


if __name__ == "__main__":
    unittest.main()
