"""b2s_common (shared/b2s_common: beside app/ in the images and the installations) importable by the tests, before the
package app imports it."""
import sys
from pathlib import Path

_SHARED = Path(__file__).resolve().parents[1] / "shared"
if str(_SHARED) not in sys.path:
    sys.path.insert(0, str(_SHARED))
