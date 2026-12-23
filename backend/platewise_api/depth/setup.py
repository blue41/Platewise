"""Downloads the depth model weights into HF_HOME (backend/.models by default).

    HF_HOME=.models .venv-depth/bin/python -m platewise_api.depth.setup
"""

from __future__ import annotations

import os
from pathlib import Path

from .da3 import REPO, REVISION


def main() -> None:
    os.environ.setdefault("HF_HOME", str(Path(__file__).resolve().parents[2] / ".models"))
    from huggingface_hub import hf_hub_download

    for name in ("config.json", "model.safetensors"):
        path = hf_hub_download(REPO, name, revision=REVISION)
        print(f"{name}: {path}")


if __name__ == "__main__":
    main()
