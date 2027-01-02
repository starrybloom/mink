"""Isolated packaging checks with simulated macOS tools; no builds or downloads.

Run with: python3 -m unittest discover -s test/packaging -p '*_test.py' -v
"""

import hashlib
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile


ROOT = Path(__file__).resolve().parents[2]


class NetcoredbgPackagingTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="mink-827-packaging-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.bin = self.root / "bin"
        self.log = self.root / "commands.log"
        self.env = dict(os.environ, PATH=f"{self.bin}:/usr/bin:/bin:/usr/sbin:/sbin",
                        CHECK_ARCH="arm64", CHECK_ROOT=str(self.root), CHECK_LOG=str(self.log))
        for script in ["bundle-app.sh", "provision-netcoredbg.sh"]:
            path = self.root / "scripts" / script
            path.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / "scripts" / script, path)
        self.script("uname", 'case "$1" in -s) echo Darwin;; -m) echo "$CHECK_ARCH";; esac')
        self.script("file", 'echo "$*: Mach-O 64-bit ${CHECK_FILE_ARCH:-arm64}"')
        self.script("otool", 'printf "%s\\n" "$*" "${CHECK_DYLIB:-/usr/lib/libSystem.B.dylib}"')
        self.script("lipo", 'echo "lipo $*" >> "$CHECK_LOG"; [ "${CHECK_BAD_ARCH:-0}" = 0 ]')
        self.script("codesign", 'echo "codesign $*" >> "$CHECK_LOG"; [ "${CHECK_BAD_SIGN:-0}" = 0 ]')
        self.script("install_name_tool", ":")
        self.script("swift", 'case "$*" in *--show-bin-path*) echo "$CHECK_ROOT/build";; esac')
        self.write("scripts/build-bindings.sh", "#!/bin/sh\nexit 0\n", executable=True)
        python = ('import os, platform, sys; '
                  'platform.system = lambda: "Darwin"; '
                  'platform.machine = lambda: os.environ["CHECK_ARCH"]; '
                  'sys.argv = sys.argv[1:]; exec(compile(sys.stdin.read(), "<provision>", "exec"))')
        self.script("python3", f"exec {shlex.quote(sys.executable)} -c {shlex.quote(python)} \"$@\"")

    def script(self, name, body):
        self.write(f"bin/{name}", f"#!/bin/sh\nset -eu\n{body}\n", executable=True)

    def write(self, name, body="fixture", executable=False):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(body)
        if executable:
            path.chmod(0o755)
        return path

    def run_script(self, name, *args, succeeds=True):
        result = subprocess.run(["/bin/sh", str(self.root / "scripts" / name), *map(str, args)],
                                env=self.env, text=True, capture_output=True)
        self.assertEqual(result.returncode == 0, succeeds, result.stdout + result.stderr)
        return result.stdout + result.stderr

    def bundle_fixtures(self):
        self.write("build/Mink", "#!/bin/sh\nexit 0\n", executable=True)
        self.write("target/release/libmink_backend.dylib")
        self.write("src/desktop/design-system/resources/mink-app-icon.icns")
        for name in ["roslyn-language-server/Microsoft.CodeAnalysis.LanguageServer",
                     "companion-tools/tsgo/tsgo", "companion-tools/tsgo/lib.es5.d.ts",
                     "companion-tools/postgres-language-server/postgres-language-server",
                     "companion-tools/sqls/sqls", "netcoredbg/netcoredbg",
                     "netcoredbg/libdbgshim.dylib", "netcoredbg/ManagedPart.dll",
                     "hot-reload/MinkHotReloadHook.dll", "hot-reload/MinkHotReloadDelta.dll"]:
            self.write(f"src/desktop/features/Resources/{name}")
        self.write("build/mink-native_MinkDesignSystem.bundle/mink-logo.png")
        for prefix in ["", "Contents/Resources/"]:
            self.write(f"build/mink-native_MinkFeatures.bundle/{prefix}netcoredbg/netcoredbg")

    def fetch_fixture(self, digest=None):
        archive = self.root / "adapter.zip"
        with zipfile.ZipFile(archive, "w") as bundle:
            for name in ["netcoredbg", "libdbgshim.dylib", "ManagedPart.dll"]:
                bundle.writestr(f"netcoredbg/{name}", "fixture")
        lock = {"tools": [{"name": "netcoredbg", "version": "3.2.0-1092",
                           "assets": {"macos-arm64": {"url": archive.as_uri(),
                                      "sha256": digest or hashlib.sha256(archive.read_bytes()).hexdigest()}}}]}
        self.write("lock.json", json.dumps(lock))
        return ["--fetch", "--source", self.root / "cache", "--dest", self.root / "dest",
                "--lockfile", self.root / "lock.json"]

    def test_lock_keeps_verified_arm64_only_macos_release(self):
        lock = json.loads((ROOT / "tools/bundled-tools.lock.json").read_text())
        tool = next(tool for tool in lock["tools"] if tool["name"] == "netcoredbg")
        self.assertEqual(tool["version"], "3.2.0-1092")
        self.assertIn("arm64-only", tool["macos_bundling_policy"])
        self.assertNotIn("macos-x64", tool["assets"])
        asset = tool["assets"]["macos-arm64"]
        self.assertNotIn("url", asset)
        self.assertTrue(all(licence["bundled"] for licence in tool["licenses"]))

    def test_checked_in_package_matches_the_lock_and_its_sources(self):
        lock = json.loads((ROOT / "tools/bundled-tools.lock.json").read_text())
        tool = next(tool for tool in lock["tools"] if tool["name"] == "netcoredbg")
        asset = tool["assets"]["macos-arm64"]
        package = ROOT / asset["path"]
        provenance = dict(
            line.split(": ", 1)
            for line in (package.parent / "PROVENANCE").read_text().splitlines()
            if ": " in line and not line.startswith("#"))

        digest = hashlib.sha256(package.read_bytes()).hexdigest()
        self.assertEqual(digest, asset["sha256"])
        self.assertEqual(digest, provenance["zip-sha256"])

        tools = ROOT / "tools/netcoredbg"
        inputs = hashlib.sha256()
        for source in [tools / "build.sh", *sorted((tools / "patches").glob("*.patch"))]:
            inputs.update(source.read_bytes())
        self.assertEqual(inputs.hexdigest(), provenance["inputs-sha256"],
                         "build.sh or a patch changed: rebuild the package (see PROVENANCE)")
        build = (tools / "build.sh").read_text()
        for name, variable in [("netcoredbg-commit", "NETCOREDBG_COMMIT"),
                               ("runtime-commit", "RUNTIME_COMMIT")]:
            self.assertIn(f"{variable}={provenance[name]}\n", build)

        with zipfile.ZipFile(package) as bundle:
            notices = bundle.read("netcoredbg/THIRD-PARTY-NOTICES.txt").decode()
        self.assertIn("third_party/linenoise-ng/LICENSE", notices)
        self.assertIn("third_party/json/LICENSE.MIT", notices)

    def test_checked_in_package_is_verified_and_unpacked_without_fetch(self):
        args = self.fetch_fixture()
        lock = json.loads((self.root / "lock.json").read_text())
        asset = lock["tools"][0]["assets"]["macos-arm64"]
        del asset["url"]
        asset["path"] = "adapter.zip"
        self.write("lock.json", json.dumps(lock))
        self.env["HOME"] = str(self.root / "home")
        offline = ["--dest", self.root / "dest", "--lockfile", self.root / "lock.json"]
        self.run_script("provision-netcoredbg.sh", *offline)
        self.assertTrue((self.root / "dest/netcoredbg").exists())
        # A directory the caller chose is left alone without --fetch.
        self.run_script("provision-netcoredbg.sh", *offline, "--source", self.root / "chosen",
                        succeeds=False)
        self.assertFalse((self.root / "chosen").exists())
        asset["sha256"] = "0" * 64
        self.write("lock.json", json.dumps(lock))
        self.assertIn("SHA256 mismatch",
                      self.run_script("provision-netcoredbg.sh", *args[:1], *offline, succeeds=False))

    def test_arm64_fetch_verifies_digest_and_rejects_mismatch(self):
        args = self.fetch_fixture(digest="0" * 64)
        sentinel = self.write("dest/sentinel")
        output = self.run_script("provision-netcoredbg.sh", *args, succeeds=False)
        self.assertIn("SHA256 mismatch", output)
        self.assertTrue(sentinel.exists())
        self.assertFalse((self.root / "cache").exists())
        self.run_script("provision-netcoredbg.sh", *self.fetch_fixture())
        self.assertTrue((self.root / "dest/netcoredbg").exists())
        self.assertFalse(sentinel.exists())

    def test_cached_copy_that_no_longer_matches_the_lock_is_refused_or_fetched_again(self):
        args = self.fetch_fixture()
        self.run_script("provision-netcoredbg.sh", *args)
        marker = self.root / "cache/.mink-asset-sha256"
        pinned = marker.read_text()
        self.assertFalse((self.root / "dest/.mink-asset-sha256").exists())
        marker.write_text("0" * 64 + "\n")
        output = self.run_script("provision-netcoredbg.sh", *args[1:], succeeds=False)
        self.assertIn("is not the build pinned", output)
        self.run_script("provision-netcoredbg.sh", *args)
        self.assertEqual(marker.read_text(), pinned)

    def test_unmarked_default_cache_is_refused_but_a_chosen_source_is_trusted(self):
        args = self.fetch_fixture()[1:]
        home = self.root / "home"
        self.env["HOME"] = str(home)
        self.write("home/.mink/tools/netcoredbg/netcoredbg")
        default = [args[0], home / ".mink/tools/netcoredbg", *args[2:]]
        output = self.run_script("provision-netcoredbg.sh", *default, succeeds=False)
        self.assertIn("is not the build pinned", output)
        self.write("cache/netcoredbg")
        self.run_script("provision-netcoredbg.sh", *args)

    def test_arm64_provisioning_rejects_wrong_arch_and_non_system_linkage(self):
        args = self.fetch_fixture()
        self.env["CHECK_FILE_ARCH"] = "x86_64"
        self.assertIn("not arm64", self.run_script("provision-netcoredbg.sh", *args, succeeds=False))
        self.env["CHECK_FILE_ARCH"] = "arm64"
        self.env["CHECK_DYLIB"] = "/opt/homebrew/lib/libinvalid.dylib"
        self.assertIn("non-system", self.run_script("provision-netcoredbg.sh", *args, succeeds=False))

    def test_bundle_verifies_and_signs_the_arm64_adapter(self):
        self.bundle_fixtures()
        self.run_script("bundle-app.sh", "--skip-provision")
        debugger = self.root / "dist/Mink.app/Contents/Resources/netcoredbg/netcoredbg"
        self.assertTrue(debugger.exists())
        log = self.log.read_text()
        self.assertIn("-verify_arch arm64", log)
        self.assertIn(f"codesign --force --sign - {debugger}", log)
        self.assertIn("codesign --verify --deep --strict", log)

    def test_arm64_bundle_rejects_wrong_architecture_and_signing_failure(self):
        self.bundle_fixtures()
        self.env["CHECK_BAD_ARCH"] = "1"
        self.run_script("bundle-app.sh", "--skip-provision", succeeds=False)
        self.env["CHECK_BAD_ARCH"] = "0"
        self.env["CHECK_BAD_SIGN"] = "1"
        self.run_script("bundle-app.sh", "--skip-provision", succeeds=False)


if __name__ == "__main__":
    unittest.main()
