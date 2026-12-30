#!/usr/bin/env python3
"""
Download Qwen3-4B (4-bit MLX) for local development.
Run once: python3 scripts/download_qwen.py

The model is cached to ~/Library/Application Support/Recapult/Models/
so every app rebuild finds it without re-downloading.
"""

import os
import sys
from pathlib import Path

MODEL_ID = "mlx-community/Qwen3-4B-4bit"
MODEL_DIR_NAME = "Qwen3-4B-4bit"

def dest_path() -> Path:
    app_support = Path.home() / "Library" / "Application Support" / "Recapult" / "Models"
    return app_support / MODEL_DIR_NAME

def main():
    dest = dest_path()

    if dest.exists() and any(dest.iterdir()):
        print(f"✓ Model already at {dest}")
        print("  App will use this on next launch — no re-download needed.")
        return

    try:
        from huggingface_hub import snapshot_download
    except ImportError:
        print("Installing huggingface_hub…")
        os.system(f"{sys.executable} -m pip install -q huggingface_hub hf_transfer")
        from huggingface_hub import snapshot_download

    # hf_transfer gives 3-5× faster downloads on fast connections
    os.environ.setdefault("HF_HUB_ENABLE_HF_TRANSFER", "1")
    try:
        import hf_transfer  # noqa: F401
    except ImportError:
        pass  # falls back to standard download

    dest.parent.mkdir(parents=True, exist_ok=True)

    print(f"⬇  Downloading {MODEL_ID} (~2.3 GB)…")
    print(f"   Destination: {dest}")
    print()

    local_path = snapshot_download(
        repo_id=MODEL_ID,
        local_dir=str(dest),
        ignore_patterns=["*.md", ".gitattributes"],
    )

    print(f"\n✓ Saved to {local_path}")
    print("  Rebuild and launch Recapult — Qwen3-4B will be available without downloading again.")

if __name__ == "__main__":
    main()
