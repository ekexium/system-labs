"""A checker failure must never become an answer to a user's query."""
import unittest

from tools.explore import result_from_log


class ResultTests(unittest.TestCase):
    def test_error_is_not_a_witness(self):
        self.assertEqual(result_from_log(1, "[violation] parse error")["status"], "ERROR")

    def test_incomplete_search_is_not_unreachable(self):
        log = "Model checking completed. No error has been found.\n10 states generated, 5 distinct states found, 1 states left on queue"
        self.assertEqual(result_from_log(0, log)["status"], "ERROR")

    def test_counterexample_includes_initial_state(self):
        log = "Error: Invariant q_inv is violated.\nState 1: <Initial predicate>\ns = 0\n1 states generated, 1 distinct states found, 0 states left on queue\n[violation]"
        result = result_from_log(1, log)
        self.assertEqual(result["status"], "WITNESS")
        self.assertEqual(result["states"][0][2].strip(), "s = 0")


if __name__ == "__main__":
    unittest.main()
