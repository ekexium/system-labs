"""Keep infinite counterexamples separate from ordinary failures."""
import unittest
from tools.check import temporal_verdict


class TemporalVerdictTests(unittest.TestCase):
    def test_invariant_or_tool_error_is_not_temporal_counterexample(self):
        for log in ("[violation] Error: Invariant q_inv is violated.",
                    "[violation] parse error", "Error: Temporal properties were violated."):
            self.assertFalse(temporal_verdict(1, log, True))

    def test_temporal_counterexample_needs_infinite_continuation(self):
        prefix = "[violation] Error: Temporal properties were violated. counter-example"
        self.assertFalse(temporal_verdict(1, prefix, True))
        for loop in ("Back to state 4", "State 7: Stuttering"):
            self.assertTrue(temporal_verdict(1, prefix + loop, True))
            self.assertFalse(temporal_verdict(0, prefix + loop, True))

    def test_state_enumeration_alone_is_not_temporal_pass(self):
        done = "Model checking completed. No error has been found."
        self.assertFalse(temporal_verdict(0, done))
        self.assertTrue(temporal_verdict(0, "Checking temporal properties for the complete state space "
            "Finished checking temporal properties " + done))
