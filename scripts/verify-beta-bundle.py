#!/usr/bin/env python3
"""Fail closed on accidentally packaged tests, credentials or signed identities."""
import argparse
import pathlib
import plistlib
import re
import subprocess
import sys


SECRET_PATTERNS = [
    re.compile(rb"sk-(?:ant-|or-)?[A-Za-z0-9_-]{24,}"),
    re.compile(rb"sb_secret_[A-Za-z0-9_-]{12,}"),
    re.compile(rb"gh[pousr]_[A-Za-z0-9]{25,}"),
    re.compile(rb"-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----"),
]
INTERNAL_MARKERS = [
    b"RouterSelfTest", b"RouterTestRunner", b"RouterTestSet",
    b"Router self-test:", b"--router-self-test",
    b"BIBBLES_STT_SELF_TEST", b"BIBBLES_SCREEN_SELF_TEST", b"BIBBLES_VISION_SELF_TEST",
]
FORBIDDEN_SUFFIXES = {
    ".swift", ".swiftmodule", ".swiftdoc", ".xctest", ".dsym", ".p12", ".pem",
    ".key", ".mobileprovision", ".provisionprofile", ".profraw", ".profdata",
    ".sqlite", ".db", ".log",
}


def inspect_contents(app):
    errors = []
    if app.stat().st_mode & 0o555 != 0o555:
        errors.append("App directory is not readable/traversable by installer users")
    for path in app.rglob("*"):
        relative = path.relative_to(app)
        if path.is_symlink():
            if not path.resolve().is_relative_to(app.resolve()):
                errors.append(f"External symlink: {relative}")
            continue
        if path.is_dir() and path.stat().st_mode & 0o555 != 0o555:
            errors.append(f"Non-portable directory permissions: {relative}")
        if path.is_file() and path.stat().st_mode & 0o444 != 0o444:
            errors.append(f"Non-portable file permissions: {relative}")
        if any(part.lower() in {"tests", ".git", "node_modules", ".env"} or part.lower().startswith(".env.")
               for part in relative.parts) or path.suffix.lower() in FORBIDDEN_SUFFIXES:
            errors.append(f"Development/private file: {relative}")
        if path.is_file():
            data = path.read_bytes()
            if any(pattern.search(data) for pattern in SECRET_PATTERNS):
                errors.append(f"Possible secret in {relative}; value redacted")
    binary = app / "Contents/MacOS/Bibbles"
    if binary.is_file():
        if binary.stat().st_mode & 0o111 != 0o111:
            errors.append("Bibbles executable is not executable by all installer users")
        data = binary.read_bytes()
        if any(marker in data for marker in INTERNAL_MARKERS):
            errors.append("Internal test tooling found in executable")
    else:
        errors.append("Missing Bibbles executable")
    return errors


def validate_metadata(info):
    errors = []
    if info.get("CFBundleIdentifier") != "com.bibbles.desktop.beta":
        errors.append("Incorrect beta bundle identity")
    if info.get("BibblesAppleSignInEnabled") is not False:
        errors.append("Native Apple sign-in must not require entitlements in an unsigned beta")
    if info.get("LSMinimumSystemVersion") != "13.0":
        errors.append("Unexpected minimum macOS version")
    if not str(info.get("BibblesSupabasePublishableKey", "")).startswith("sb_publishable_"):
        errors.append("Missing Supabase publishable configuration")
    if not str(info.get("BibblesSupabaseURL", "")).startswith("https://"):
        errors.append("Missing HTTPS sign-in configuration")
    for key in ("NSMicrophoneUsageDescription", "NSScreenCaptureUsageDescription", "NSAppleEventsUsageDescription"):
        if not info.get(key):
            errors.append(f"Missing permission explanation: {key}")
    if info.get("BibblesBuildChannel") != "private-beta":
        errors.append("Missing beta channel")
    return errors


def run(*args):
    result = subprocess.run(args, check=True, capture_output=True, text=True)
    return result.stdout + result.stderr


def supports_macos_13(load_commands):
    versions = re.findall(r"\bminos\s+(\d+)\.(\d+)", load_commands)
    return bool(versions) and all((int(major), int(minor)) <= (13, 0) for major, minor in versions)


def runtime_paths(load_commands):
    paths = []
    for block in re.split(r"(?m)^Load command \d+\s*$", load_commands):
        if re.search(r"\bcmd LC_RPATH\b", block):
            match = re.search(r"(?m)^\s*path (.+) \(offset \d+\)\s*$", block)
            if not match:
                raise ValueError("Malformed LC_RPATH command")
            paths.append(match.group(1))
    return paths


def validate_runtime_paths(load_commands, app, image):
    errors = []
    for path in runtime_paths(load_commands):
        if path == "/usr/lib/swift":
            continue  # System Swift runtime; it may reside in the dyld cache.
        bases = {"@loader_path": image.parent,
                 "@executable_path": app / "Contents/MacOS"}
        for prefix, base in bases.items():
            if path == prefix or path.startswith(prefix + "/"):
                target = (base / path[len(prefix):].lstrip("/")).resolve()
                if not target.is_relative_to(app.resolve()) or not target.is_dir():
                    errors.append("Runtime search path escapes the app or points to a missing directory")
                break
        else:
            errors.append("Non-portable runtime search path (developer/toolchain/external paths are forbidden)")
    return errors


def macho_images(app):
    magic = {b"\xfe\xed\xfa\xce", b"\xce\xfa\xed\xfe", b"\xfe\xed\xfa\xcf", b"\xcf\xfa\xed\xfe",
             b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca", b"\xca\xfe\xba\xbf", b"\xbf\xba\xfe\xca"}
    images = []
    for path in app.rglob("*"):
        if path.is_file() and not path.is_symlink():
            with path.open("rb") as source:
                if source.read(4) in magic:
                    images.append(path)
    return images


def verify(app, architectures):
    errors = inspect_contents(app)
    info_path = app / "Contents/Info.plist"
    with info_path.open("rb") as source:
        info = plistlib.load(source)
    errors += validate_metadata(info)
    actual = set(run("/usr/bin/lipo", "-archs", str(app / "Contents/MacOS/Bibbles")).split())
    if actual != set(architectures):
        errors.append("Executable architectures do not match requested beta")
    run("/usr/bin/codesign", "--verify", "--all-architectures", "--deep", "--strict", str(app))
    signature = run("/usr/bin/codesign", "--display", "--verbose=4", str(app))
    if "Signature=adhoc" not in signature or "Authority=" in signature:
        errors.append("Beta must be ad-hoc only, with no developer certificate")
    images = macho_images(app)
    if app / "Contents/MacOS/Bibbles" not in images:
        errors.append("Main executable is not a Mach-O image")
    for image in images:
        slices = set(run("/usr/bin/lipo", "-archs", str(image)).split())
        if slices != set(architectures):
            errors.append("Packaged Mach-O architecture mismatch")
        for architecture in sorted(slices):
            commands = run("/usr/bin/otool", "-arch", architecture, "-l", str(image))
            errors += validate_runtime_paths(commands, app, image)
            if not re.search(r"(?m)^\s*platform 1\s*$", commands):
                errors.append(f"Executable is not built for macOS ({architecture})")
            if not supports_macos_13(commands):
                errors.append(f"Executable minimum macOS is not compatible with 13.0 ({architecture})")
            dependencies = run("/usr/bin/otool", "-arch", architecture, "-L", str(image))
            for line in dependencies.splitlines():
                if " (compatibility version" in line:
                    library = line.strip().split(" (compatibility version", 1)[0]
                    if "/XCTest.framework/" in library or "/Testing.framework/" in library:
                        errors.append(f"Test framework linked in beta ({architecture})")
                    elif ".." in pathlib.PurePosixPath(library).parts or not library.startswith(
                        ("/System/Library/", "/usr/lib/", "@rpath/", "@loader_path/", "@executable_path/")):
                        errors.append(f"Non-portable dynamic dependency ({architecture})")
    if errors:
        raise ValueError("\n".join(errors))
    print(f"Verified beta {info['CFBundleShortVersionString']} ({info['CFBundleVersion']}): "
          f"{', '.join(sorted(actual))}; ad-hoc; no packaged tests or detected secrets")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=pathlib.Path)
    parser.add_argument("--architectures", nargs="+", required=True, choices=["arm64", "x86_64"])
    args = parser.parse_args()
    try:
        verify(args.app, args.architectures)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"Beta verification failed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
