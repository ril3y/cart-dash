import shutil
import sys
from pathlib import Path

import pytest

TOOL = Path(__file__).resolve().parents[1]
REAL_ROOT = TOOL.parents[1]
sys.path.insert(0, str(TOOL))


@pytest.fixture()
def project(tmp_path, monkeypatch):
    """A throwaway cart-dash root with the real refs + masks.json copied in."""
    refs = tmp_path / "art" / "refs"
    refs.mkdir(parents=True)
    for p in (REAL_ROOT / "art" / "refs").iterdir():
        if p.suffix in (".png", ".json"):
            shutil.copy(p, refs / p.name)
    monkeypatch.setenv("CART_GFX_ROOT", str(tmp_path))
    return tmp_path
