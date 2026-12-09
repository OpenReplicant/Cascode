"""Calibration (harness-spec §4): isotonic fit, thresholds, the bound record and the calibrated gate.

`fit` is pure Python and imports nothing else of cascode, so `cascode.calibration.fit` loads without pydantic or httpx
(graphboard imports it). The rest of the package loads on first use."""
from .fit import SCORES, Curve, choose_threshold, ece, isotonic, kfold_ece, step_scores, widest, wilson_upper

_RECORD = ("CalibratedGate", "build", "decisions_from_file", "labelled_decisions", "load", "write")

__all__ = ["SCORES", "Curve", "choose_threshold", "widest", "ece", "isotonic", "kfold_ece", "step_scores", "wilson_upper",
           *_RECORD]


def __getattr__(name):
    if name in _RECORD:
        from . import record
        return getattr(record, name)
    raise AttributeError(f"module {__name__!r} has no attribute {name!r}")
