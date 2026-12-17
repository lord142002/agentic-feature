#!/usr/bin/env python3
"""Remove only SwiftPM's known toolchain fallback from a staged thin binary.

This is run before strip/lipo and signing, never against an installed app or the
SwiftPM build output. Unknown external runtime paths remain fatal audit errors.
"""
import argparse
import importlib.util
import pathlib
import re
import subprocess

SPEC = importlib.util.spec_from_file_location(
    "verify_beta_bundle", pathlib.Path(__file__).with_name("verify-beta-bundle.py"))
VERIFY = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(VERIFY)


def is_toolchain_path(path, toolchain_root):
    root = str(pathlib.Path(toolchain_root).resolve()).rstrip("/")
    if not path.startswith(root + "/"):
        return False
    relative = path[len(root) + 1:]
    return re.fullmatch(r"usr/lib/swift(?:-[0-9.]+)?/macosx", relative) is not None


def normalize(binary, architecture, toolchain_root):
    if binary.is_symlink() or not binary.is_file():
        raise ValueError("Expected a staged regular executable")
    if set(VERIFY.run("/usr/bin/lipo", "-archs", str(binary)).split()) != {architecture}:
        raise ValueError("Normalize each thin architecture before combining")
    commands = VERIFY.run("/usr/bin/otool", "-arch", architecture, "-l", str(binary))
    removable = sorted(set(path for path in VERIFY.runtime_paths(commands)
                           if is_toolchain_path(path, toolchain_root)))
    for path in removable:
        subprocess.run(["/usr/bin/install_name_tool", "-delete_rpath", path, str(binary)], check=True)
    remaining = VERIFY.runtime_paths(VERIFY.run("/usr/bin/otool", "-arch", architecture, "-l", str(binary)))
    if any(is_toolchain_path(path, toolchain_root) for path in remaining):
        raise ValueError("Toolchain runtime path survived normalization")
    print(f"Normalized {architecture}: removed {len(removable)} SwiftPM toolchain runtime path(s)")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=pathlib.Path)
    parser.add_argument("--architecture", choices=["arm64", "x86_64"], required=True)
    parser.add_argument("--toolchain-root", type=pathlib.Path, required=True)
    args = parser.parse_args()
    normalize(args.binary, args.architecture, args.toolchain_root)


if __name__ == "__main__":
    main()
