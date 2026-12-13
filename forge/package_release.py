#!/usr/bin/env python3
"""Package a compiled Forge binary with the runtime files from its checkout."""

import argparse
import hashlib
import tarfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
RUNTIME_FILES = (
    "LICENSE", "install.sh", "rust-toolchain.toml",
    "forge/croft.sh", "forge/installed-launcher.sh", "forge/installer-doctor.sh",
    "forge/windows-launch.ps1", "forge/wezterm.lua", "forge/wezterm-check.lua",
    "forge/fonts", "forge/profile", "forge/demo/Cargo.toml", "forge/demo/Cargo.lock",
    "forge/demo/src/main.rs", "forge/demo/.vscode",
)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=[
        "x86_64-unknown-linux-musl", "aarch64-unknown-linux-musl",
        "x86_64-apple-darwin", "aarch64-apple-darwin",
    ])
    parser.add_argument("binary", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    archive = args.output / f"forge-croft-{args.target}.tar.gz"
    with tarfile.open(archive, "w:gz", compresslevel=3, dereference=True) as bundle:
        bundle.add(args.binary, arcname="croft")
        for name in ("zoxide", "LICENSE-zoxide"):
            bundle.add(args.binary.with_name(name), arcname=name)
        for name in RUNTIME_FILES:
            bundle.add(ROOT / name, arcname=name)
    digest = hashlib.sha256()
    with archive.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    archive.with_suffix(".gz.sha256").write_text(f"{digest.hexdigest()}  {archive.name}\n")


if __name__ == "__main__":
    main()
