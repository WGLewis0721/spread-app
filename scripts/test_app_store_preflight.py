"""No-network regression tests for Spread's release preflight."""
import importlib.util
import json
from pathlib import Path
import plistlib
import sys
import tempfile
import unittest
from zipfile import ZipFile

path = Path(__file__).with_name("app-store-preflight.py")
spec = importlib.util.spec_from_file_location("app_store_preflight", path)
preflight = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = preflight
spec.loader.exec_module(preflight)


class PreflightTests(unittest.TestCase):
    def test_missing_source_fails_closed(self):
        with tempfile.TemporaryDirectory() as tmp:
            checks = preflight.Checks()
            checks.source(Path(tmp))
            self.assertTrue(any(not ok for _, ok, _ in checks.items))

    def test_offline_bundle_requires_every_referenced_asset(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "index.html").write_text('<script src="/assets/app.js"></script>')
            checks = preflight.Checks()
            checks.bundle(root)
            self.assertFalse(checks.items[0][1])
            (root / "assets").mkdir()
            (root / "assets/app.js").write_text("/* bundled */")
            checks = preflight.Checks()
            checks.bundle(root)
            self.assertTrue(all(ok for _, ok, _ in checks.items))

    def test_widget_extension_plist_has_embeddable_identity(self):
        root = Path(__file__).resolve().parent.parent
        widget_plist = plistlib.loads(
            (root / "ios/App/SpreadWidget/Info.plist").read_bytes()
        )
        expected = {
            "CFBundleIdentifier": "$(PRODUCT_BUNDLE_IDENTIFIER)",
            "CFBundleExecutable": "$(EXECUTABLE_NAME)",
            "CFBundleName": "$(PRODUCT_NAME)",
            "CFBundlePackageType": "XPC!",
            "CFBundleShortVersionString": "$(MARKETING_VERSION)",
            "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
        }
        for key, value in expected.items():
            with self.subTest(key=key):
                self.assertEqual(widget_plist.get(key), value)
        self.assertEqual(
            widget_plist["NSExtension"]["NSExtensionPointIdentifier"],
            "com.apple.widgetkit-extension",
        )

        # Both extension configurations must retain a valid app-prefixed ID
        # and match the host app's marketing version.
        project = (root / "ios/App/App.xcodeproj/project.pbxproj").read_text()
        widget_configs = [
            line for line in project.splitlines()
            if "/* Widget Debug */" in line or "/* Widget Release */" in line
        ]
        self.assertEqual(len(widget_configs), 2)
        for config in widget_configs:
            self.assertIn(
                "PRODUCT_BUNDLE_IDENTIFIER = com.graymatter.spread.widget;",
                config,
            )
            self.assertIn("MARKETING_VERSION = 1.0;", config)
            self.assertIn("INFOPLIST_FILE = SpreadWidget/Info.plist;", config)

    def test_ipa_metadata_and_manifest(self):
        with tempfile.TemporaryDirectory() as tmp:
            ipa = Path(tmp) / "Spread.ipa"
            with ZipFile(ipa, "w") as bundle:
                bundle.writestr("Payload/App.app/Info.plist", plistlib.dumps({
                    "CFBundleIdentifier": "com.graymatter.spread",
                    "CFBundleVersion": "10",
                    "CFBundleShortVersionString": "1.0",
                    "ITSAppUsesNonExemptEncryption": False,
                    "UIDeviceFamily": [1, 2],
                }))
                bundle.writestr("Payload/App.app/PrivacyInfo.xcprivacy",
                                plistlib.dumps({"NSPrivacyTracking": False}))
            checks = preflight.Checks()
            checks.ipa(ipa)
            self.assertTrue(checks.items)
            self.assertTrue(all(ok for _, ok, _ in checks.items))

    def test_signed_ipa_widget_must_embed_its_privacy_manifest(self):
        with tempfile.TemporaryDirectory() as tmp:
            for label, with_manifest in (("embedded", True), ("missing", False)):
                with self.subTest(case=label):
                    ipa = Path(tmp) / f"{label}.ipa"
                    with ZipFile(ipa, "w") as bundle:
                        bundle.writestr("Payload/App.app/Info.plist", plistlib.dumps({
                            "CFBundleIdentifier": "com.graymatter.spread", "CFBundleVersion": "10",
                            "CFBundleShortVersionString": "1.0", "UIDeviceFamily": [1, 2],
                            "ITSAppUsesNonExemptEncryption": False}))
                        bundle.writestr("Payload/App.app/PrivacyInfo.xcprivacy",
                                        plistlib.dumps({"NSPrivacyTracking": False}))
                        bundle.writestr("Payload/App.app/PlugIns/SpreadWidget.appex/Info.plist",
                                        plistlib.dumps({"CFBundleIdentifier": "com.graymatter.spread.widget"}))
                        if with_manifest:
                            bundle.writestr("Payload/App.app/PlugIns/SpreadWidget.appex/PrivacyInfo.xcprivacy",
                                            plistlib.dumps({"NSPrivacyTracking": False}))
                    checks = preflight.Checks()
                    checks.ipa(ipa)
                    results = {name: ok for name, ok, _ in checks.items}
                    self.assertEqual(results["IPA widget privacy manifest"], with_manifest)

    def test_signed_ipa_must_preserve_iphone_and_ipad(self):
        with tempfile.TemporaryDirectory() as tmp:
            for label, family, expected in (
                ("universal", [1, 2], True),
                ("iphone_only", [1], False),
                ("ipad_only", [2], False),
                ("missing", None, False),
            ):
                with self.subTest(family=label):
                    info = {
                        "CFBundleIdentifier": "com.graymatter.spread",
                        "CFBundleVersion": "10",
                        "CFBundleShortVersionString": "1.0",
                        "ITSAppUsesNonExemptEncryption": False,
                    }
                    if family is not None:
                        info["UIDeviceFamily"] = family
                    ipa = Path(tmp) / f"{label}.ipa"
                    with ZipFile(ipa, "w") as bundle:
                        bundle.writestr("Payload/App.app/Info.plist", plistlib.dumps(info))
                        bundle.writestr("Payload/App.app/PrivacyInfo.xcprivacy",
                                        plistlib.dumps({"NSPrivacyTracking": False}))
                    checks = preflight.Checks()
                    checks.ipa(ipa)
                    results = {name: ok for name, ok, _ in checks.items}
                    self.assertEqual(results["Built device family"], expected)

    def test_every_build_target_must_preserve_universal_device_family(self):
        def device_family_passes(lines):
            with tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                project = root / "ios/App/App.xcodeproj/project.pbxproj"
                project.parent.mkdir(parents=True)
                project.write_text("".join(lines), encoding="utf-8")
                checks = preflight.Checks()
                checks.device_family(root)
                return checks.items[-1][1]

        target = "PRODUCT_BUNDLE_IDENTIFIER = com.graymatter.spread;\n"
        self.assertTrue(device_family_passes([
            target, 'TARGETED_DEVICE_FAMILY = "1,2";\n',
            target, 'TARGETED_DEVICE_FAMILY = "1, 2";\n',
        ]))
        self.assertFalse(device_family_passes([target, 'TARGETED_DEVICE_FAMILY = 1;\n']))
        self.assertFalse(device_family_passes([target, 'TARGETED_DEVICE_FAMILY = 2;\n']))
        self.assertFalse(device_family_passes([
            target, 'TARGETED_DEVICE_FAMILY = "1,2";\n',
            target,
        ]), "A target without a device family cannot ship")
        self.assertFalse(device_family_passes([]), "An empty project fails closed")

    def test_app_info_plist_preserves_ipad_orientations(self):
        required = [
            "UIInterfaceOrientationPortrait",
            "UIInterfaceOrientationPortraitUpsideDown",
            "UIInterfaceOrientationLandscapeLeft",
            "UIInterfaceOrientationLandscapeRight",
        ]
        for label, values, expected in (
            ("all", required, True),
            ("missing", None, False),
            ("incomplete", required[:-1], False),
        ):
            with self.subTest(case=label):
                checks = preflight.Checks()
                info = {} if values is None else {"UISupportedInterfaceOrientations~ipad": values}
                checks.ipad_orientations(info)
                self.assertEqual(checks.items[-1][1], expected)

    def test_committed_app_and_widget_are_universal(self):
        root = Path(__file__).resolve().parent.parent
        checks = preflight.Checks()
        checks.device_family(root)
        self.assertTrue(checks.items[-1][1], checks.items[-1][2])
        app_info = plistlib.loads((root / "ios/App/App/Info.plist").read_bytes())
        widget_info = plistlib.loads((root / "ios/App/SpreadWidget/Info.plist").read_bytes())
        self.assertIsInstance(widget_info, dict)
        checks = preflight.Checks()
        checks.ipad_orientations(app_info)
        self.assertTrue(checks.items[-1][1], checks.items[-1][2])
        self.assertEqual(app_info["UISupportedInterfaceOrientations"], [
            "UIInterfaceOrientationPortrait",
            "UIInterfaceOrientationLandscapeLeft",
            "UIInterfaceOrientationLandscapeRight",
        ])

    def test_required_reason_apis_must_be_declared(self):
        def manifest(*entries):
            return {"NSPrivacyAccessedAPITypes": [
                {"NSPrivacyAccessedAPIType": category, "NSPrivacyAccessedAPITypeReasons": list(reasons)}
                for category, reasons in entries]}
        checks = preflight.Checks()
        defaults = "NSPrivacyAccessedAPICategoryUserDefaults"
        boot = "NSPrivacyAccessedAPICategorySystemBootTime"
        group = ['let shared = UserDefaults(suiteName: "group.example")']
        self.assertEqual(checks.undeclared_reasons(manifest((defaults, ["1C8F.1"])), group), [])
        # The app-only reason does not cover defaults shared with an extension through an app group.
        self.assertEqual(checks.undeclared_reasons(manifest((defaults, ["CA92.1"])), group),
                         [defaults + " 1C8F.1"])
        self.assertEqual(checks.undeclared_reasons(manifest(), ["UserDefaults.standard"]), [defaults])
        uptime = ["let now = ProcessInfo.processInfo.systemUptime"]
        self.assertEqual(checks.undeclared_reasons(manifest((defaults, ["CA92.1"])), uptime), [boot])
        self.assertEqual(checks.undeclared_reasons(manifest((boot, ["35F9.1"])), uptime), [])
        self.assertEqual(checks.undeclared_reasons(None, ["let total = 1"]), [])

    def test_committed_app_and_widget_declare_the_apis_they_call(self):
        root = Path(__file__).resolve().parent.parent
        checks = preflight.Checks()
        app = plistlib.loads((root / "ios/App/App/PrivacyInfo.xcprivacy").read_bytes())
        checks.required_reasons(root, app)
        self.assertEqual([name for name, _, _ in checks.items],
                         ["App required-reason coverage", "Widget privacy manifest"])
        for name, ok, detail in checks.items:
            with self.subTest(check=name):
                self.assertTrue(ok, detail)

    def test_widget_manifest_must_be_embedded_in_the_widget_target(self):
        root = Path(__file__).resolve().parent.parent
        with tempfile.TemporaryDirectory() as tmp:
            copy = Path(tmp)
            for relative in ("ios/App/SpreadWidget/PrivacyInfo.xcprivacy",
                             "ios/App/App.xcodeproj/project.pbxproj"):
                (copy / relative).parent.mkdir(parents=True, exist_ok=True)
                (copy / relative).write_bytes((root / relative).read_bytes())
            project = copy / "ios/App/App.xcodeproj/project.pbxproj"
            project.write_text(project.read_text(encoding="utf-8").replace(
                " FACA00000000000000000035,);", ");"), encoding="utf-8")
            checks = preflight.Checks()
            checks.required_reasons(copy, None)
            self.assertFalse(checks.items[-1][1], "A manifest left out of the target's resources does not ship")
            (copy / "ios/App/SpreadWidget/PrivacyInfo.xcprivacy").unlink()
            checks = preflight.Checks()
            checks.required_reasons(copy, None)
            self.assertFalse(checks.items[-1][1], "A missing widget manifest fails closed")

    def test_signed_ipa_checks_actual_widget_manifest_not_post_archive_project(self):
        root = Path(__file__).resolve().parent.parent
        with tempfile.TemporaryDirectory() as tmp:
            copy = Path(tmp)
            for relative in ("ios/App/SpreadWidget/PrivacyInfo.xcprivacy",
                             "ios/App/App.xcodeproj/project.pbxproj"):
                (copy / relative).parent.mkdir(parents=True, exist_ok=True)
                (copy / relative).write_bytes((root / relative).read_bytes())
            project = copy / "ios/App/App.xcodeproj/project.pbxproj"
            project.write_text(project.read_text(encoding="utf-8").replace(
                " FACA00000000000000000035,);", ");"), encoding="utf-8")

            source = preflight.Checks()
            source.required_reasons(copy, None)
            self.assertFalse(source.items[-1][1], "Source check must still catch missing target membership")

            signed = preflight.Checks()
            signed.required_reasons(copy, None, verify_widget_source_resources=False)
            self.assertTrue(signed.items[-1][1], "IPA mode must not depend on the post-archive project")

            ipa = copy / "App.ipa"
            for with_manifest in (False, True):
                with self.subTest(with_manifest=with_manifest):
                    with ZipFile(ipa, "w") as archive:
                        archive.writestr("Payload/App.app/Info.plist", plistlib.dumps({
                            "CFBundleIdentifier": "com.graymatter.spread",
                            "CFBundleVersion": "14", "CFBundleShortVersionString": "1.0",
                            "ITSAppUsesNonExemptEncryption": False, "UIDeviceFamily": [1, 2]}))
                        archive.writestr("Payload/App.app/PrivacyInfo.xcprivacy",
                                         plistlib.dumps({"NSPrivacyTracking": False}))
                        archive.writestr("Payload/App.app/PlugIns/SpreadWidget.appex/Info.plist",
                                         plistlib.dumps({"CFBundleIdentifier": "com.graymatter.spread.widget"}))
                        if with_manifest:
                            archive.writestr("Payload/App.app/PlugIns/SpreadWidget.appex/PrivacyInfo.xcprivacy",
                                             (copy / "ios/App/SpreadWidget/PrivacyInfo.xcprivacy").read_bytes())
                    result = preflight.Checks()
                    result.ipa(ipa)
                    self.assertEqual({name: ok for name, ok, _ in result.items}[
                        "IPA widget privacy manifest"], with_manifest)

    def test_release_notes_are_valid_and_version_matched(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            notes = root / "ios/SpreadNativeV2/Sources/SpreadNativeV2/Resources/ReleaseNotes.json"
            project = root / "ios/App/App.xcodeproj/project.pbxproj"
            notes.parent.mkdir(parents=True)
            project.parent.mkdir(parents=True)
            project.write_text("MARKETING_VERSION = 1.0;\\nMARKETING_VERSION = 1.0;\\n")
            catalog = {
                "formatVersion": 1,
                "releases": [{"id": "test-1", "version": "1.0", "date": "2026-11-11",
                              "title": "What's new", "changes": ["A feature improved."]}],
            }
            notes.write_text(json.dumps(catalog))
            checks = preflight.Checks()
            checks.release_notes(root)
            self.assertEqual(checks.items[-1][1], True, checks.items[-1][2])
            catalog["releases"][0]["version"] = "0.9"
            notes.write_text(json.dumps(catalog))
            checks = preflight.Checks()
            checks.release_notes(root)
            self.assertFalse(checks.items[-1][1], "Old version release notes cannot ship")
            catalog["releases"][0]["version"] = "1.0"
            catalog["releases"].append(dict(catalog["releases"][0]))
            notes.write_text(json.dumps(catalog))
            checks = preflight.Checks()
            checks.release_notes(root)
            self.assertFalse(checks.items[-1][1], "Duplicate release IDs cannot ship")

    def test_release_notes_cannot_be_empty_or_missing(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "ios/App/App.xcodeproj").mkdir(parents=True)
            (root / "ios/App/App.xcodeproj/project.pbxproj").write_text("MARKETING_VERSION = 1.0;")
            checks = preflight.Checks()
            checks.release_notes(root)
            self.assertTrue(any(not ok for _, ok, _ in checks.items))

    def test_bad_ipa_is_blocking(self):
        with tempfile.TemporaryDirectory() as tmp:
            ipa = Path(tmp) / "Bad.ipa"
            with ZipFile(ipa, "w") as bundle:
                bundle.writestr("Payload/App.app/Info.plist", plistlib.dumps({
                    "CFBundleIdentifier": "com.invalid.example",
                    "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
                    "CFBundleShortVersionString": "1.0",
                }))
            checks = preflight.Checks()
            checks.ipa(ipa)
            self.assertGreaterEqual(sum(not ok for _, ok, _ in checks.items), 3)



        checks = preflight.Checks()
        self.assertIsNone(checks.plist(b"not-a-plist", "broken"))
        self.assertFalse(checks.items[0][1])


version_path = Path(__file__).with_name("ios_build_number.py")
version_spec = importlib.util.spec_from_file_location("ios_build_number", version_path)
versioner = importlib.util.module_from_spec(version_spec)
sys.modules[version_spec.name] = versioner
version_spec.loader.exec_module(versioner)


class BuildNumberTests(unittest.TestCase):
    def test_apple_build_12_codemanic_9_selects_13(self):
        self.assertEqual(versioner.select_build("12", "9"), 13)

    def test_apple_queries_remain_authoritative_as_versions_increase(self):
        self.assertEqual(versioner.select_build("18", "11"), 19)
        self.assertEqual(versioner.select_build("12", "21"), 21)
        self.assertEqual(versioner.select_build("0", "1"), 13)

    def test_invalid_apple_or_workflow_values_fail_closed(self):
        for value in ("", "null", "error", "-1", "12.0", "12 13"):
            with self.subTest(value=value):
                with self.assertRaises(ValueError):
                    versioner.select_build(value, "9")
        with self.assertRaises(ValueError):
            versioner.select_build("12", "0")

    def test_change_both_xcode_build_settings(self):
        with tempfile.TemporaryDirectory() as tmp:
            project = Path(tmp) / "project.pbxproj"
            project.write_text("CURRENT_PROJECT_VERSION = 1;\nOTHER_SETTING = YES;\nCURRENT_PROJECT_VERSION = 2;\n")
            versioner.patch_project(project, 13)
            self.assertEqual(project.read_text().count("CURRENT_PROJECT_VERSION = 13;"), 2)
            self.assertIn("OTHER_SETTING = YES;", project.read_text())

    def test_embedded_extensions_use_same_build_number_as_app(self):
        # Use the committed Xcode project: App, WidgetKit, and Calendar Share Debug/Release.
        source = Path(__file__).resolve().parent.parent / "ios/App/App.xcodeproj/project.pbxproj"
        original = source.read_text(encoding="utf-8")
        self.assertEqual(original.count("CURRENT_PROJECT_VERSION = "), 6)
        with tempfile.TemporaryDirectory() as tmp:
            project = Path(tmp) / "project.pbxproj"
            project.write_text(original, encoding="utf-8")
            versioner.patch_project(project, 57)
            updated = project.read_text(encoding="utf-8")
            self.assertEqual(updated.count("CURRENT_PROJECT_VERSION = 57;"), 6)
            self.assertEqual(updated.count("PRODUCT_BUNDLE_IDENTIFIER = com.graymatter.spread;"), 2)
            self.assertEqual(updated.count("PRODUCT_BUNDLE_IDENTIFIER = com.graymatter.spread.widget;"), 2)
            self.assertEqual(updated.count("PRODUCT_BUNDLE_IDENTIFIER = com.graymatter.spread.calendar-share;"), 2)
            self.assertEqual(
                updated,
                __import__("re").sub(r"CURRENT_PROJECT_VERSION = [0-9]+;",
                                     "CURRENT_PROJECT_VERSION = 57;", original),
            )

    def test_malformed_widget_versions_fail_without_writing(self):
        with tempfile.TemporaryDirectory() as tmp:
            project = Path(tmp) / "project.pbxproj"
            base = (
                "PRODUCT_BUNDLE_IDENTIFIER = com.graymatter.spread;\\n"
                "CURRENT_PROJECT_VERSION = 1;\\n"
            ) * 2 + (
                "PRODUCT_BUNDLE_IDENTIFIER = com.graymatter.spread.widget;\\n"
                "CURRENT_PROJECT_VERSION = 1;\\n"
            ) * 2
            for malformed in (
                base + "CURRENT_PROJECT_VERSION = 1;\\n",
                base.replace("CURRENT_PROJECT_VERSION = 1;\\n", "", 1),
                base.replace("PRODUCT_BUNDLE_IDENTIFIER = com.graymatter.spread.widget;\\n", "", 1),
            ):
                with self.subTest(malformed=malformed):
                    project.write_text(malformed, encoding="utf-8")
                    with self.assertRaises(ValueError):
                        versioner.patch_project(project, 57)
                    self.assertEqual(project.read_text(encoding="utf-8"), malformed)

    def test_unexpected_project_shape_is_not_partially_written(self):
        with tempfile.TemporaryDirectory() as tmp:
            project = Path(tmp) / "project.pbxproj"
            content = "CURRENT_PROJECT_VERSION = 1;\n"
            project.write_text(content)
            with self.assertRaises(ValueError):
                versioner.patch_project(project, 13)
            self.assertEqual(project.read_text(), content)

    def test_signed_ipa_must_match_and_be_newer_than_apple(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            record = root / "selected.json"
            record.write_text('{"selected": 13, "apple_latest": 12, "codemagic_build": 9}')
            ipa = root / "App.ipa"
            with ZipFile(ipa, "w") as archive:
                archive.writestr(
                    "Payload/App.app/Info.plist",
                    plistlib.dumps({
                        "CFBundleIdentifier": "com.graymatter.spread",
                        "CFBundleVersion": "13",
                        "CFBundleShortVersionString": "1.0",
                    }),
                )
            self.assertEqual(versioner.verify_ipa(ipa, record, "12"), 13)
            with self.assertRaisesRegex(ValueError, "not higher"):
                versioner.verify_ipa(ipa, record, "13")

    def test_signed_ipa_with_wrong_build_is_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            record = root / "selected.json"
            record.write_text('{"selected": 13, "apple_latest": 12}')
            ipa = root / "App.ipa"
            with ZipFile(ipa, "w") as archive:
                archive.writestr(
                    "Payload/App.app/Info.plist",
                    plistlib.dumps({
                        "CFBundleIdentifier": "com.graymatter.spread",
                        "CFBundleVersion": "9",
                    }),
                )
            with self.assertRaisesRegex(ValueError, "does not match"):
                versioner.verify_ipa(ipa, record, "12")


if __name__ == "__main__":
    unittest.main()
