"""
Job entrypoint for T1 · data_pipeline (bundles/data/resources/data_pipeline_job.yml).

A spark_python_task does not import this file: it exec()s it, so `__file__` is not defined and
only the file's folder may be on sys.path. The bundle root is found by walking up from the
script path (sys.argv[0]) or the working directory until `src/training/data` shows up, and is
added to sys.path so `src.` imports resolve as they do in the Git folder and in tests.
"""

import os
import sys
from pathlib import Path


def _bundle_root() -> Path:
    starts = [globals().get("__file__"), sys.argv[0] if sys.argv else None, os.getcwd()]
    for start in filter(None, starts):
        path = Path(start).resolve()
        for folder in (path, *path.parents):
            if (folder / "src" / "training" / "data").is_dir():
                return folder
    raise RuntimeError(f"Bundle root not found from {starts}")


sys.path.insert(0, str(_bundle_root()))

from src.training.data import pipeline  # noqa: E402

if __name__ == "__main__":
    pipeline.main()
