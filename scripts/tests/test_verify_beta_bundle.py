import importlib.util
import pathlib
import tempfile
import unittest
from unittest import mock


SCRIPT = pathlib.Path(__file__).resolve().parents[1] / "verify-beta-bundle.py"
SPEC = importlib.util.spec_from_file_location("verify_beta_bundle", SCRIPT)
VERIFY = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(VERIFY)
NORMALIZE_SPEC = importlib.util.spec_from_file_location(
    "normalize_beta_rpaths", SCRIPT.with_name("normalize-beta-rpaths.py"))
NORMALIZE = importlib.util.module_from_spec(NORMALIZE_SPEC)
NORMALIZE_SPEC.loader.exec_module(NORMALIZE)


def load_commands(*paths):
    return "\n".join(f"Load command {index}\n cmd LC_RPATH\n cmdsize 64\n path {path} (offset 12)"
                     for index, path in enumerate(paths))


class BundleAuditTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="bibbles-bundle-test-")
        self.addCleanup(self.temporary.cleanup)
        self.app = pathlib.Path(self.temporary.name) / "Bibbles.app"
        self.binary = self.app / "Contents/MacOS/Bibbles"
        self.binary.parent.mkdir(parents=True)
        self.binary.write_bytes(b"placeholder executable")
        self.binary.chmod(0o755)

    def resource(self, name, data=b"placeholder"):
        path = self.app / "Contents/Resources" / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)

    def test_clean_bundle_and_public_key_pass_content_check(self):
        self.resource("config.plist", b"sb_publishable_example")
        self.assertEqual(VERIFY.inspect_contents(self.app), [])

    def test_source_and_test_files_are_rejected(self):
        self.resource("Tests/test.swift")
        self.assertTrue(VERIFY.inspect_contents(self.app))

    def test_hidden_environment_is_rejected(self):
        self.resource(".env.local")
        self.assertTrue(VERIFY.inspect_contents(self.app))

    def test_private_keys_are_rejected_without_echoing_the_value(self):
        # Assemble a synthetic marker; no actual key material is present.
        secret = b"-----BEGIN " + b"PRIVATE KEY-----"
        self.resource("data.txt", secret)
        errors = VERIFY.inspect_contents(self.app)
        self.assertTrue(any("Possible secret" in error for error in errors))
        self.assertNotIn(secret.decode(), "\n".join(errors))

    def test_internal_test_code_is_rejected(self):
        self.binary.write_bytes(b"code\0RouterSelfTest\0code")
        self.assertIn("Internal test tooling found in executable", VERIFY.inspect_contents(self.app))

    def test_external_symlinks_are_rejected(self):
        (self.app / "external").symlink_to(pathlib.Path(self.temporary.name))
        self.assertTrue(any("External symlink" in error for error in VERIFY.inspect_contents(self.app)))

    def test_metadata_requires_beta_identity_and_public_auth(self):
        info = {
            "CFBundleIdentifier": "com.bibbles.desktop.beta",
            "BibblesAppleSignInEnabled": False,
            "LSMinimumSystemVersion": "13.0",
            "BibblesSupabasePublishableKey": "sb_publishable_example",
            "BibblesSupabaseURL": "https://example.supabase.co",
            "NSMicrophoneUsageDescription": "Voice",
            "NSScreenCaptureUsageDescription": "Screen help",
            "NSAppleEventsUsageDescription": "Requested automation",
            "BibblesBuildChannel": "private-beta",
        }
        self.assertEqual(VERIFY.validate_metadata(info), [])
        info["BibblesSupabasePublishableKey"] = "not-a-publishable-key"
        info["BibblesAppleSignInEnabled"] = True
        self.assertEqual(len(VERIFY.validate_metadata(info)), 2)

    def test_macos_floor_is_checked_in_executable_not_just_info_plist(self):
        self.assertTrue(VERIFY.supports_macos_13("cmd LC_BUILD_VERSION\nminos 13.0\nsdk 26.4"))
        self.assertFalse(VERIFY.supports_macos_13("cmd LC_BUILD_VERSION\nminos 14.0\nsdk 26.4"))
        self.assertFalse(VERIFY.supports_macos_13("missing load command"))

    def test_missing_execute_permission_is_rejected(self):
        self.binary.chmod(0o644)
        self.assertTrue(any("not executable" in error for error in VERIFY.inspect_contents(self.app)))

    def test_build_machine_only_read_permissions_are_rejected(self):
        self.resource("asset.txt")
        (self.app / "Contents/Resources/asset.txt").chmod(0o600)
        self.assertTrue(any("file permissions" in error for error in VERIFY.inspect_contents(self.app)))
        self.app.chmod(0o700)
        self.assertTrue(any("directory is not readable" in error for error in VERIFY.inspect_contents(self.app)))

    def test_system_and_existing_app_relative_rpaths_pass(self):
        (self.app / "Contents/Frameworks").mkdir()
        commands = load_commands("/usr/lib/swift", "@loader_path", "@executable_path/../Frameworks")
        self.assertEqual(VERIFY.validate_runtime_paths(commands, self.app, self.binary), [])

    def test_toolchain_and_user_paths_are_rejected(self):
        for path in ["/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift-6.2/macosx",
                     "/Users/developer/lib", "/tmp/lib", "/usr/lib/swift/../../local/lib", "@rpath/lib"]:
            with self.subTest(path=path):
                self.assertTrue(VERIFY.validate_runtime_paths(load_commands(path), self.app, self.binary))

    def test_missing_bundle_directory_is_rejected(self):
        self.assertTrue(VERIFY.validate_runtime_paths(
            load_commands("@executable_path/../Frameworks"), self.app, self.binary))

    def test_app_relative_path_cannot_escape_bundle(self):
        self.assertTrue(VERIFY.validate_runtime_paths(
            load_commands("@loader_path/../../../"), self.app, self.binary))

    def test_bundle_symlink_rpath_cannot_escape_bundle(self):
        (self.app / "Contents/Frameworks").symlink_to(self.temporary.name)
        self.assertTrue(VERIFY.validate_runtime_paths(
            load_commands("@loader_path/../Frameworks"), self.app, self.binary))

    def test_parser_checks_every_load_command_and_rejects_malformed(self):
        self.assertEqual(VERIFY.runtime_paths(load_commands("/usr/lib/swift", "@loader_path")),
                         ["/usr/lib/swift", "@loader_path"])
        with self.assertRaises(ValueError):
            VERIFY.runtime_paths("Load command 1\n cmd LC_RPATH\n cmdsize 32\n missing path")

    def test_nested_macho_images_are_discovered(self):
        self.resource("Nested.bundle/helper", b"\xcf\xfa\xed\xfe" + b"synthetic")
        self.assertEqual(VERIFY.macho_images(self.app), [self.app / "Contents/Resources/Nested.bundle/helper"])

    def test_normalization_matches_only_the_selected_toolchain_runtime(self):
        root = "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain"
        self.assertTrue(NORMALIZE.is_toolchain_path(root + "/usr/lib/swift-6.2/macosx", root))
        self.assertTrue(NORMALIZE.is_toolchain_path(root + "/usr/lib/swift/macosx", root))
        for path in [root + "/../other/usr/lib/swift/macosx", root + "/usr/lib/other",
                     root + "-other/usr/lib/swift/macosx", "/Users/developer/lib", "/usr/lib/swift"]:
            self.assertFalse(NORMALIZE.is_toolchain_path(path, root))

    def test_normalization_removes_only_known_fallback_before_signing(self):
        root = "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain"
        path = root + "/usr/lib/swift-6.2/macosx"
        with mock.patch.object(NORMALIZE.VERIFY, "run", side_effect=[
            "arm64", load_commands("/usr/lib/swift", path), load_commands("/usr/lib/swift")
        ]), mock.patch.object(NORMALIZE.subprocess, "run") as mutate:
            NORMALIZE.normalize(self.binary, "arm64", root)
        mutate.assert_called_once_with(
            ["/usr/bin/install_name_tool", "-delete_rpath", path, str(self.binary)], check=True)

    def test_normalization_rejects_universal_input_without_mutation(self):
        with mock.patch.object(NORMALIZE.VERIFY, "run", return_value="arm64 x86_64"), \
             mock.patch.object(NORMALIZE.subprocess, "run") as mutate:
            with self.assertRaises(ValueError):
                NORMALIZE.normalize(self.binary, "arm64", "/toolchain")
            mutate.assert_not_called()

    def test_normalization_fails_if_toolchain_path_survives(self):
        root = "/toolchain"
        commands = load_commands(root + "/usr/lib/swift/macosx")
        with mock.patch.object(NORMALIZE.VERIFY, "run", side_effect=["arm64", commands, commands]), \
             mock.patch.object(NORMALIZE.subprocess, "run"):
            with self.assertRaises(ValueError):
                NORMALIZE.normalize(self.binary, "arm64", root)


if __name__ == "__main__":
    unittest.main()
