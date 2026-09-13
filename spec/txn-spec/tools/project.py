"""Project paths and the source files that identify a verification run."""
import hashlib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCE_DIRS = ("models", "cases", "config", "tools", "tests", "driver", "docs")
ROOT_FILES = ("README.md", "AGENTS.md", "package.json", "package-lock.json", ".gitignore")


def model_files(root):
    return sorted([*(root / "models").glob("*.qnt"), *(root / "cases").glob("*.qnt")])


def source_files(root):
    files = [root / name for name in ROOT_FILES if (root / name).is_file()]
    for directory in SOURCE_DIRS:
        files.extend(p for p in (root / directory).rglob("*")
                     if p.is_file() and "__pycache__" not in p.parts and p.name != ".DS_Store")
    return sorted(files)


def fingerprints(root):
    return {str(p.relative_to(root)): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in source_files(root)}
