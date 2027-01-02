import os
import plistlib
import shutil
import subprocess
import tempfile
import unittest
from unittest import mock
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
INSTALL = ROOT / "scripts" / "install.sh"
PACKAGE = ROOT / "scripts" / "package.sh"
RELEASE = ROOT / "scripts" / "release.sh"

class PackagingTests(unittest.TestCase):
    def setUp(self):
        # Temporary app installation must never stop the user's real manager.
        directory = tempfile.TemporaryDirectory(prefix="Tana2D isolated processes ")
        self.addCleanup(directory.cleanup)
        tools = Path(directory.name)
        for name, status in (("ps", 0), ("pgrep", 1), ("pkill", 99)):
            script = tools / name
            script.write_text(f"#!/bin/sh\nexit {status}\n")
            script.chmod(0o755)
        env = mock.patch.dict(os.environ, {"PATH": f"{tools}:{os.environ['PATH']}"})
        env.start()
        self.addCleanup(env.stop)
    def fixture(self, directory):
        app = directory / "source app" / "Tana2D.app"; binary = app / "Contents" / "MacOS" / "tana2d"
        binary.parent.mkdir(parents=True); binary.write_text("#!/bin/sh\nexit 0\n"); binary.chmod(0o755)
        (app / "Contents" / "Info.plist").write_text('<?xml version="1.0"?><plist><dict><key>CFBundleIdentifier</key><string>dev.tana2d.manager</string><key>CFBundleShortVersionString</key><string>0.7.0</string></dict></plist>')
        helper = app / "Contents/Helpers/tana2d-window-helper"
        helper.parent.mkdir(parents=True); shutil.copy2(binary, helper)
        return app
    def write_identifier(self, app, identifier):
        info = app / "Contents" / "Info.plist"; info.parent.mkdir(parents=True, exist_ok=True)
        info.write_text(f'<?xml version="1.0"?><plist><dict><key>CFBundleIdentifier</key><string>{identifier}</string></dict></plist>')
    def test_installer_replaces_existing_app_at_destination_with_spaces(self):
        with tempfile.TemporaryDirectory() as raw:
            directory = Path(raw); source = self.fixture(directory); stub = directory / "package stub.sh"; args = directory / "args"
            stub.write_text('#!/bin/sh\nprintf "%s\\n" "$@" > "$TANA2D_TEST_ARGS"\n'); stub.chmod(0o755)
            destination = directory / "Applications Folder" / "Tana2D.app"; (destination / "old").mkdir(parents=True); self.write_identifier(destination, "dev.tana2d.manager")
            env = os.environ | {"TANA2D_APP_SOURCE": str(source), "TANA2D_PACKAGE_SCRIPT": str(stub), "TANA2D_TEST_ARGS": str(args)}
            result = subprocess.run([str(INSTALL), "--destination", str(destination), "--no-build", "--no-open"], text=True, capture_output=True, env=env)
            self.assertEqual(result.returncode, 0, result.stderr); self.assertTrue((destination / "Contents" / "MacOS" / "tana2d").is_file()); self.assertFalse((destination / "old").exists()); self.assertEqual(args.read_text().strip(), "--no-build")
    @unittest.skipUnless(Path("/usr/bin/codesign").is_file(), "macOS signing tools required")
    def test_packaged_helper_signature_survives_extraction(self):
        with tempfile.TemporaryDirectory(prefix="Tana2D package ") as raw:
            root = Path(raw)
            (root / "scripts").mkdir()
            (root / "build").mkdir()
            (root / "vendor/yabai").mkdir(parents=True)
            (root / "vendor/yabai/LICENSE.txt").write_text("Test license notice")
            (root / "src/setup_ui").mkdir(parents=True)
            (root / "src/horizontal.h").write_text('#define TANA2D_VERSION "2.3.17"\n')
            for resource in ("onboarding.html", "settings.js", "settings.css"):
                (root / "src/setup_ui" / resource).write_text(resource)
            (root / "docs").mkdir(); (root / "docs/SETUP.html").write_text("offline guide")
            script = root / "scripts/package.sh"
            shutil.copy2(PACKAGE, script)
            shutil.copy2(ROOT / "scripts/release-checks.sh", root / "scripts")
            shutil.copy2(ROOT / "scripts/tana2d-agent.py",root / "scripts")
            stub = root / "fixture.c"
            stub.write_text("int main(void) { return 0; }")
            subprocess.run(["xcrun", "clang", "-mmacosx-version-min=14.0", "-Wl,-source_version,2.3.17",
                            str(stub), "-o", str(root / "build/tana2d")], check=True)
            env = os.environ | {"TANA2D_SIGN_ID": "-", "TANA2D_NOTARIZE": "0", "TANA2D_CODESIGN": "/usr/bin/codesign"}
            result = subprocess.run([str(script), "--no-build"], capture_output=True, text=True, env=env)
            self.assertEqual(result.returncode, 0, result.stderr)
            for resource in ("onboarding.html", "settings.js", "settings.css"):
                self.assertEqual((root / "build/Tana2D.app/Contents/Resources" / resource).read_text(), resource)
            info = plistlib.loads((root / "build/Tana2D.app/Contents/Info.plist").read_bytes())
            self.assertEqual(info["CFBundleShortVersionString"], "2.3.17")
            self.assertEqual(info["CFBundleVersion"], "2.3.17")
            # On a case-insensitive volume a setup.html page would overwrite the offline guide.
            self.assertEqual((root / "build/Tana2D.app/Contents/Resources/SETUP.html").read_text(), "offline guide")
            helper = root / "build/Tana2D.app/Contents/Helpers/tana2d-window-helper"
            extracted = root / "extracted helper"
            shutil.copy2(helper, extracted)
            check = subprocess.run(["/usr/bin/codesign", "--verify", "--strict", str(extracted)], capture_output=True, text=True)
            self.assertEqual(check.returncode, 0, check.stderr)
            self.assertEqual(helper.read_bytes(), extracted.read_bytes())
            # A stale --no-build app would ship with a misleading version.
            (root / "src/horizontal.h").write_text('#define TANA2D_VERSION "2.3.18"\n')
            stale = subprocess.run([str(script), "--no-build"], capture_output=True, text=True, env=env)
            self.assertNotEqual(stale.returncode, 0)
            self.assertIn("source version 2.3.18", stale.stderr)
            self.assertEqual(plistlib.loads((root / "build/Tana2D.app/Contents/Info.plist").read_bytes()), info)
    def test_no_open_never_runs_the_installed_executable(self):
        with tempfile.TemporaryDirectory() as raw:
            home = Path(raw)
            source = self.fixture(home)
            binary = source / "Contents/MacOS/tana2d"
            binary.write_text('#!/bin/sh\ntouch "$HOME/was-run"\n')
            destination = home / "Applications/Tana2D.app"
            destination.parent.mkdir()
            env = os.environ | {"HOME":str(home), "TANA2D_APP_SOURCE":str(source), "TANA2D_PACKAGE_SCRIPT":"/usr/bin/true"}
            result = subprocess.run([str(INSTALL),"--destination",str(destination),"--no-open"],env=env,text=True,capture_output=True)
            self.assertEqual(result.returncode,0,result.stderr)
            self.assertTrue((destination / "Contents/MacOS/tana2d").exists())
            self.assertFalse((home / "was-run").exists())

    def test_installer_rejects_non_app_destination(self):
        result = subprocess.run([str(INSTALL), "--destination", "/tmp/Tana2D", "--no-open"], text=True, capture_output=True)
        self.assertEqual(result.returncode, 64); self.assertIn("must end in .app", result.stderr)
    def test_installer_preserves_an_unrelated_existing_app(self):
        with tempfile.TemporaryDirectory() as raw:
            directory = Path(raw); source = self.fixture(directory); stub = directory / "package.sh"; stub.write_text("#!/bin/sh\n"); stub.chmod(0o755)
            destination = directory / "Applications" / "Tana2D.app"; (destination / "keep").mkdir(parents=True); self.write_identifier(destination, "org.example.unrelated")
            env = os.environ | {"TANA2D_APP_SOURCE": str(source), "TANA2D_PACKAGE_SCRIPT": str(stub)}
            result = subprocess.run([str(INSTALL), "--destination", str(destination), "--no-open"], text=True, capture_output=True, env=env)
            self.assertNotEqual(result.returncode, 0); self.assertIn("unrelated app", result.stderr); self.assertTrue((destination / "keep").is_dir())
    def test_installer_cannot_replace_upstream_tana(self):
        with tempfile.TemporaryDirectory() as raw:
            directory = Path(raw); source = self.fixture(directory)
            stub = directory / "package.sh"; stub.write_text("#!/bin/sh\n"); stub.chmod(0o755)
            destination = directory / "Applications" / "Tana2D.app"
            (destination / "keep").mkdir(parents=True)
            self.write_identifier(destination, "dev.horizontalwm.manager")
            env = os.environ | {"TANA2D_APP_SOURCE": str(source), "TANA2D_PACKAGE_SCRIPT": str(stub)}
            result = subprocess.run([str(INSTALL), "--destination", str(destination), "--no-open"], text=True, capture_output=True, env=env)
            self.assertNotEqual(result.returncode, 0)
            self.assertTrue((destination / "keep").is_dir())
            self.assertIn("unrelated app", result.stderr)

    def test_installer_restores_previous_app_when_final_move_fails(self):
        with tempfile.TemporaryDirectory() as raw:
            directory = Path(raw); source = self.fixture(directory); stub = directory / "package.sh"; stub.write_text("#!/bin/sh\n"); stub.chmod(0o755)
            destination = directory / "Applications" / "Tana2D.app"; (destination / "old").mkdir(parents=True); self.write_identifier(destination, "dev.tana2d.manager")
            tools = directory / "tools"; tools.mkdir(); fake_mv = tools / "mv"
            fake_mv.write_text('#!/bin/sh\ncase "$1" in *"/.Tana2D.install."*/Tana2D.app) [ "$2" = "$TANA2D_TEST_FAIL_DEST" ] && exit 1 ;; esac\nexec /bin/mv "$@"\n'); fake_mv.chmod(0o755)
            env = os.environ | {"TANA2D_APP_SOURCE": str(source), "TANA2D_PACKAGE_SCRIPT": str(stub), "TANA2D_TEST_FAIL_DEST": str(destination), "PATH": f"{tools}:{os.environ['PATH']}"}
            result = subprocess.run([str(INSTALL), "--destination", str(destination), "--no-open"], text=True, capture_output=True, env=env)
            self.assertNotEqual(result.returncode, 0); self.assertTrue((destination / "old").is_dir())
    def test_installer_keeps_a_usable_bundle_when_launch_fails(self):
        for upgrade in (False, True):
            with self.subTest(upgrade=upgrade), tempfile.TemporaryDirectory() as raw:
                directory = Path(raw)
                source = self.fixture(directory)
                destination = directory / "Tana2D.app"
                if upgrade:
                    self.write_identifier(destination, "dev.tana2d.manager")
                    (destination / "old").touch()
                env = os.environ | {"TANA2D_APP_SOURCE": str(source), "TANA2D_PACKAGE_SCRIPT": "/usr/bin/true",
                                    "TANA2D_OPEN_COMMAND": "/usr/bin/false"}
                result = subprocess.run([str(INSTALL), "--destination", str(destination)], text=True, capture_output=True, env=env)
                self.assertNotEqual(result.returncode, 0)
                self.assertTrue((destination / ("old" if upgrade else "Contents/MacOS/tana2d")).exists())
                self.assertIn("previous app restored" if upgrade else "could not open", result.stderr)
                self.assertFalse(list(directory.glob(".Tana2D.install.*")))

    def test_installer_stops_only_destination_after_staging(self):
        with tempfile.TemporaryDirectory() as raw:
            directory = Path(raw); source = self.fixture(directory)
            package = directory / "package.sh"; package.write_text("#!/bin/sh\n"); package.chmod(0o755)
            destination = directory / "Applications" / "Tana2D.app"
            (destination / "old").mkdir(parents=True); self.write_identifier(destination, "dev.tana2d.manager")
            tools = directory / "tools"; tools.mkdir(); state = directory / "running"; state.touch(); calls = directory / "signals"
            ps = tools / "ps"; ps.write_text('#!/bin/sh\nprintf " 222 %s /other/Tana2D.app/Contents/MacOS/tana2d\\n" "$(id -u)"\n[ ! -f "$TANA2D_TEST_STATE" ] || printf " 111 %s %s\\n" "$(id -u)" "$TANA2D_TEST_PROCESS"\n'); ps.chmod(0o755)
            kill = tools / "kill"; kill.write_text('#!/bin/sh\n[ -f "$TANA2D_TEST_PARENT"/.Tana2D.install.*/Tana2D.app/Contents/MacOS/tana2d ] || exit 1\nprintf "%s\\n" "$*" >> "$TANA2D_TEST_CALLS"\nrm "$TANA2D_TEST_STATE"\n'); kill.chmod(0o755)
            env = os.environ | {"TANA2D_APP_SOURCE": str(source), "TANA2D_PACKAGE_SCRIPT": str(package), "TANA2D_TEST_PROCESS": str(destination / "Contents/MacOS/tana2d"), "TANA2D_TEST_PARENT": str(destination.parent), "TANA2D_TEST_STATE": str(state), "TANA2D_TEST_CALLS": str(calls), "TANA2D_KILL_COMMAND": str(kill), "PATH": f"{tools}:{os.environ['PATH']}"}
            result = subprocess.run([str(INSTALL), "--destination", str(destination), "--no-open"], text=True, capture_output=True, env=env)
            self.assertEqual(result.returncode, 0, result.stderr); self.assertEqual(calls.read_text(), "-TERM 111\n"); self.assertFalse((destination / "old").exists())

    def test_upgrade_checks_for_early_exit_before_discarding_backup(self):
        for behavior in ("running","exit","missing","inspect-error"):
            with self.subTest(behavior=behavior),tempfile.TemporaryDirectory(prefix="Tana update ") as raw:
                folder=Path(raw)
                source=self.fixture(folder)
                dest=folder/"Installed copy.app"
                self.write_identifier(dest,"dev.tana2d.manager")
                (dest/"old").touch()
                def tool(name,body):
                    path=folder/name
                    path.write_text("#!/bin/sh\nset -eu\n"+body+"\n")
                    path.chmod(0o755)
                    return str(path)
                tool("sleep",":")
                tool("ps",r'''
                    case "$(cat "$STATE")" in
                        previous) pid=123 ;;
                        running) pid=456 ;;
                        exit) pid=456; echo missing > "$STATE" ;;
                        inspect-error) exit 1 ;;
                        *) exit 0 ;;
                    esac
                    printf ' %s %s %s/Contents/MacOS/tana2d\n' "$pid" "$(id -u)" "$DEST"
                ''')
                stop=tool("stop",r'''[ "$*" = "-TERM 123" ]; echo stopped > "$STATE"''')
                launch=tool("launch",r'''
                    if [ -f "$1/old" ]; then echo previous > "$STATE"; else echo "$BEHAVIOR" > "$STATE"; fi
                ''')
                state=folder/"state"
                state.write_text("previous")
                env=os.environ | {"PATH":f"{folder}:{os.environ['PATH']}","TANA2D_APP_SOURCE":str(source),
                    "TANA2D_PACKAGE_SCRIPT":"/usr/bin/true","TANA2D_OPEN_COMMAND":launch,
                    "TANA2D_KILL_COMMAND":stop,"STATE":str(state),"DEST":str(dest),"BEHAVIOR":behavior}
                result=subprocess.run([str(INSTALL),"--destination",str(dest)],env=env,capture_output=True,text=True,timeout=10)
                if behavior=="running":
                    self.assertEqual(result.returncode,0,result.stderr)
                    self.assertFalse((dest/"old").exists())
                    self.assertTrue((dest/"Contents/MacOS/tana2d").is_file())
                elif behavior=="inspect-error":
                    self.assertNotEqual(result.returncode,0)
                    self.assertTrue((dest/"Contents/MacOS/tana2d").is_file())
                    self.assertEqual(len(list(folder.glob(".Tana2D.install.*/previous.app/old"))),1)
                else:
                    self.assertNotEqual(result.returncode,0)
                    self.assertTrue((dest/"old").exists())
                    self.assertEqual(state.read_text().strip(),"previous")
                    self.assertIn("previous app restored",result.stderr)
                if behavior!="inspect-error":
                    self.assertFalse(list(folder.glob(".Tana2D.install.*")))

    def test_installer_preserves_old_app_if_signal_fails(self):
        with tempfile.TemporaryDirectory() as raw:
            directory = Path(raw); source = self.fixture(directory)
            package = directory / "package.sh"; package.write_text("#!/bin/sh\n"); package.chmod(0o755)
            destination = directory / "Applications" / "Tana2D.app"
            (destination / "old").mkdir(parents=True); self.write_identifier(destination, "dev.tana2d.manager")
            tools = directory / "tools"; tools.mkdir()
            ps = tools / "ps"; ps.write_text('#!/bin/sh\nprintf " 111 %s %s\\n" "$(id -u)" "$TANA2D_TEST_PROCESS"\n'); ps.chmod(0o755)
            kill = tools / "kill"; kill.write_text('#!/bin/sh\nexit 1\n'); kill.chmod(0o755)
            env = os.environ | {"TANA2D_APP_SOURCE": str(source), "TANA2D_PACKAGE_SCRIPT": str(package), "TANA2D_TEST_PROCESS": str(destination / "Contents/MacOS/tana2d"), "TANA2D_KILL_COMMAND": str(kill), "PATH": f"{tools}:{os.environ['PATH']}"}
            result = subprocess.run([str(INSTALL), "--destination", str(destination), "--no-open"], text=True, capture_output=True, env=env)
            self.assertNotEqual(result.returncode, 0); self.assertIn("could not stop", result.stderr); self.assertTrue((destination / "old").is_dir())

    def test_release_rejects_malformed_version_before_output(self):
        with tempfile.TemporaryDirectory() as raw:
            directory = Path(raw)
            source = self.fixture(directory)
            plist = source / "Contents/Info.plist"
            plist.write_text(plist.read_text().replace("0.7.0", "0..7."))
            output = directory / "out"
            env = os.environ | {"TANA2D_APP_SOURCE": str(source), "TANA2D_PACKAGE_SCRIPT": "/usr/bin/true",
                                "TANA2D_LIPO": "/usr/bin/true"}
            result = subprocess.run([str(RELEASE), "--output", str(output)], text=True, capture_output=True, env=env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("bundle version", result.stderr)
            self.assertFalse(output.exists())

    def test_release_rejects_missing_architecture_before_output(self):
        with tempfile.TemporaryDirectory() as raw:
            directory = Path(raw); source = self.fixture(directory)
            package = directory / "package.sh"; package.write_text('#!/bin/sh\nprintf "%s\\n" "$@" > "$TANA2D_TEST_ARGS"\n'); package.chmod(0o755)
            lipo = directory / "lipo"; lipo.write_text('#!/bin/sh\n[ "$2" != x86_64 ]\n'); lipo.chmod(0o755)
            args = directory / "args"; output = directory / "output"
            env = os.environ | {"TANA2D_APP_SOURCE": str(source), "TANA2D_PACKAGE_SCRIPT": str(package), "TANA2D_LIPO": str(lipo), "TANA2D_TEST_ARGS": str(args)}
            result = subprocess.run([str(RELEASE), "--no-build", "--output", str(output)], text=True, capture_output=True, env=env)
            self.assertNotEqual(result.returncode, 0); self.assertIn("arm64 and x86_64", result.stderr)
            self.assertEqual(args.read_text().splitlines(), ["--universal", "--no-build"]); self.assertFalse(output.exists())

    def test_bundle_metadata_and_distribution_scripts_are_present(self):
        content = PACKAGE.read_text(); self.assertIn("TANA2D_VERSION", content); self.assertIn("dev.tana2d.manager", content); self.assertIn("--options runtime --timestamp", content); self.assertIn("LSMinimumSystemVersion</key><string>14.0", content); self.assertIn("THIRD-PARTY-NOTICES.txt", content); self.assertIn("docs/SETUP.html", content)
        self.assertIn("--destination PATH", INSTALL.read_text())
        release = RELEASE.read_text()
        self.assertIn("--format zip|dmg", release)
        self.assertIn("TANA2D_NOTARY_PROFILE", release)
        self.assertIn("stapler validate", release)
    def test_release_notarizes_a_temporary_zip_then_archives_stapled_app(self):
        with tempfile.TemporaryDirectory() as raw:
            directory = Path(raw); source = self.fixture(directory); output = directory / "output"; tools = directory / "tools"; tools.mkdir()
            package = directory / "package.sh"; package.write_text("#!/bin/sh\n"); package.chmod(0o755)
            ditto = tools / "ditto"; ditto.write_text('#!/bin/sh\nif [ "$#" -eq 2 ]; then exec /bin/cp -R "$1" "$2"; fi\nsource=\ndestination=\nfor argument in "$@"; do source="$destination"; destination="$argument"; done\nif [ -f "$source/Contents/Resources/notarized" ]; then printf stapled > "$destination"; else printf archive > "$destination"; fi\n'); ditto.chmod(0o755)
            xcrun = tools / "xcrun"; xcrun.write_text("#!/bin/sh\nif [ \"$1\" = notarytool ]; then test -f \"$3\" && printf %s \"$3\" > \"$TANA2D_TEST_SUBMISSION\" || exit 1; printf '{ \"status\": \"Accepted\" }\\n'; elif [ \"$1\" = stapler ] && [ \"$2\" = staple ]; then mkdir -p \"$3/Contents/Resources\"; : > \"$3/Contents/Resources/notarized\"; fi\n"); xcrun.chmod(0o755)
            lipo = tools / "lipo"; lipo.write_text('#!/bin/sh\nexit 0\n'); lipo.chmod(0o755)
            codesign = tools / "codesign"
            codesign.write_text("#!/bin/sh\necho 'Authority=Developer ID Application: Test'\necho 'CodeDirectory flags=0x10000(runtime)'\necho 'Timestamp=Test'\n")
            codesign.chmod(0o755)
            submission = directory / "submission"
            env = os.environ | {"TANA2D_APP_SOURCE": str(source), "TANA2D_PACKAGE_SCRIPT": str(package), "TANA2D_DITTO": str(ditto), "TANA2D_XCRUN": str(xcrun), "TANA2D_LIPO": str(lipo), "TANA2D_NOTARIZE": "1", "TANA2D_NOTARY_PROFILE": "test-profile", "TANA2D_TEST_SUBMISSION": str(submission), "TANA2D_CODESIGN": str(codesign)}
            for broken in ("Authority", "CodeDirectory", "Timestamp"):
                invalid = tools / "invalid-codesign"
                invalid.write_text(codesign.read_text().replace(broken, "missing"))
                invalid.chmod(0o755)
                result = subprocess.run([str(RELEASE), "--no-build", "--output", str(output)], text=True,
                                        capture_output=True, env=env | {"TANA2D_CODESIGN": str(invalid)})
                self.assertNotEqual(result.returncode, 0, broken)
                self.assertIn("Developer ID Application", result.stderr)
                self.assertFalse(submission.exists())
            result = subprocess.run([str(RELEASE), "--no-build", "--output", str(output)], text=True, capture_output=True, env=env)
            self.assertEqual(result.returncode, 0, result.stderr); self.assertTrue(submission.read_text().endswith(".zip")); self.assertEqual((output / "Tana2D-0.7.0.zip").read_text(), "stapled")

    def test_release_signs_and_notarizes_final_disk_image_before_replacement(self):
        with tempfile.TemporaryDirectory(prefix="Tana2D disk image ") as raw:
            directory = Path(raw)
            source = self.fixture(directory)
            output = directory / "release files"
            output.mkdir()
            image = output / "Tana2D-0.7.0.dmg"
            image.write_text("prior release")

            def tool(name, script):
                path = directory / name
                path.write_text("#!/bin/sh\nset -eu\n" + script)
                path.chmod(0o755)
                return str(path)

            env = os.environ | {
                "TANA2D_APP_SOURCE": str(source),
                "TANA2D_NOTARIZE": "1", "TANA2D_NOTARY_PROFILE": "test-profile",
                "TANA2D_SIGN_ID": "Developer ID Application: Test",
                "TANA2D_PACKAGE_SCRIPT": tool("package", "exit 0"),
                "TANA2D_LIPO": tool("lipo", "exit 0"),
                "TANA2D_DMG_SCRIPT": tool("image", 'test -d "$1/Contents" && printf built > "$2"'),
                "TANA2D_CODESIGN": tool("codesign", """
                    if [ "$1" = --sign ]; then
                        test "$2" = "$TANA2D_SIGN_ID" && test "$3" = --timestamp || exit 1
                        test "$4" = --identifier && test "$5" = dev.tana2d.manager.dmg || exit 1
                        test "$(cat "$6")" = built
                        printf signed > "$6"
                    else
                        echo 'Authority=Developer ID Application: Test'
                        echo 'CodeDirectory flags=0x10000(runtime)'
                        echo 'Timestamp=Test'
                    fi
                """),
                "TANA2D_XCRUN": tool("xcrun", """
                    case "$3" in *.dmg) ;; *) echo "Expected final disk image" >&2; exit 1 ;; esac
                    case "$1 $2" in
                    'notarytool submit')
                        test "$(cat "$3")" = signed
                        printf '{"status":"%s"}' "$TEST_STATUS" ;;
                    'stapler staple') test "$(cat "$3")" = signed; printf stapled > "$3" ;;
                    'stapler validate') test "$(cat "$3")" = stapled; test "$TEST_VALIDATE" = yes ;;
                    *) exit 1 ;;
                    esac
                """),
            }
            for status, validate in (("Invalid", "yes"), ("Accepted", "no"), ("Accepted", "yes")):
                result = subprocess.run([str(RELEASE), "--no-build", "--format", "dmg", "--output", str(output)],
                                        text=True, capture_output=True,
                                        env=env | {"TEST_STATUS": status, "TEST_VALIDATE": validate})
                success = status == "Accepted" and validate == "yes"
                self.assertEqual(result.returncode == 0, success, result.stderr)
                self.assertEqual(image.read_text(), "stapled" if success else "prior release")
                self.assertEqual(list(output.iterdir()), [image])

if __name__ == "__main__": unittest.main()
