import os
import re
import shutil
import subprocess
import sys
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parent.parent


class ImportGateTests(unittest.TestCase):
    def setUp(self):
        scratch = TemporaryDirectory(prefix="viky-import-test-")
        self.addCleanup(scratch.cleanup)
        self.package = Path(scratch.name)
        (self.package / "scripts").mkdir()
        for name in ("check-swift-source.py", "check-swift-syntax.swift"):
            shutil.copyfile(ROOT / "scripts" / name, self.package / "scripts" / name)

        self.write("Vendor/Package.swift", """// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "Vendor", products: [
    .library(name: "VendorCore", targets: ["VendorCore"]),
    .library(name: "VideoToolbox", targets: ["VideoToolbox"]),
], targets: [.target(name: "VendorCore"), .target(name: "VideoToolbox")])
""")
        self.write("Vendor/Sources/VendorCore/Value.swift", "public let vendorValue = 1\n")
        self.write("Vendor/Sources/VideoToolbox/Value.swift", "public let vendorVideoValue = 1\n")
        self.write("Vendor/Bindings/Swift/Package.swift", """// swift-tools-version: 6.2
import PackageDescription
let package = Package(
    name: "VendorRust",
    products: [.library(name: "VendorRust", targets: ["VendorRust"])],
    dependencies: [.package(path: "../..")],
    targets: [.target(name: "VendorRust", dependencies: [.product(name: "VendorCore", package: "Vendor")])]
)
""")
        self.write("Vendor/Bindings/Swift/Sources/VendorRust/Value.swift", "public let vendorRustValue = 1\n")
        self.write("Sources/Core/Value.swift", "public let value = 1\n")
        self.write("Sources/Bridge/Imports.swift", "import Core\nimport VendorCore\n")
        self.write("Sources/Consumer/Imports.swift", "import Bridge\n")
        self.write("Tests/ConsumerTests/Imports.swift", "@testable import Consumer\n")
        self.manifest()

    def write(self, name, content):
        path = self.package / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")

    def manifest(self, *, direct=False, shadow_sdk=False, rust_package=False, rust_edge=False):
        transitive = ', "Core", .product(name: "VendorCore", package: "Vendor")' if direct else ""
        shadow = '.target(name: "AudioToolbox"),' if shadow_sdk else ""
        shadow_edge = ', "AudioToolbox", .product(name: "VideoToolbox", package: "Vendor")' if shadow_sdk else ""
        rust_dependency = ', .package(name: "VendorRust", path: "Vendor/Bindings/Swift")' if rust_package else ""
        rust_product = ', .product(name: "VendorRust", package: "VendorRust")' if rust_edge else ""
        self.write("Package.swift", f"""// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "ImportFixture", dependencies: [.package(path: "Vendor"){rust_dependency}], targets: [
    .target(name: "Core"),
    {shadow}
    .target(name: "Bridge", dependencies: ["Core", .product(name: "VendorCore", package: "Vendor"){shadow_edge}]),
    .target(name: "Consumer", dependencies: ["Bridge"{transitive}{rust_product}]),
    .testTarget(name: "ConsumerTests", dependencies: ["Consumer"{transitive}{rust_product}]),
])
""")

    def run_gate(self, status, *findings, environment=None):
        result = subprocess.run(
            [sys.executable, "scripts/check-swift-source.py", "imports"],
            cwd=self.package,
            env=environment,
            capture_output=True,
            text=True,
            timeout=30,
            check=False,
        )
        self.assertEqual(result.returncode, status, result.stdout + result.stderr)
        for finding in findings:
            self.assertIn(finding, result.stdout)

    def test_accepts_sdk_imports_in_app_and_test_targets(self):
        self.write("Sources/Consumer/Imports.swift", "import AudioToolbox\nimport VideoToolbox\n")
        self.write("Tests/ConsumerTests/Imports.swift", "@testable import Consumer\nimport Testing\nimport Metal\n")
        self.run_gate(0)

    def test_requires_direct_edges_for_local_and_external_package_modules(self):
        self.write("Sources/Consumer/Imports.swift", "@_exported import Core\nimport VendorCore\n")
        self.write("Tests/ConsumerTests/Imports.swift", "@testable import Consumer\nimport Core\nimport VendorCore\n")
        self.run_gate(
            1,
            "Consumer imports Core without a direct dependency",
            "Consumer imports VendorCore without a direct dependency",
            "ConsumerTests imports Core without a direct dependency",
            "ConsumerTests imports VendorCore without a direct dependency",
        )
        self.manifest(direct=True)
        self.run_gate(0)

    def test_requires_a_direct_edge_to_a_renamed_path_package_beside_its_root_package(self):
        self.write("Sources/Consumer/Imports.swift", "import VendorRust\n")
        self.write("Tests/ConsumerTests/Imports.swift", "@testable import Consumer\nimport VendorRust\n")
        self.manifest(rust_package=True)
        self.run_gate(
            1,
            "Consumer imports VendorRust without a direct dependency",
            "ConsumerTests imports VendorRust without a direct dependency",
        )
        self.manifest(rust_package=True, rust_edge=True)
        self.run_gate(0)

    def test_package_modules_named_like_sdk_modules_still_require_direct_edges(self):
        self.write("Sources/AudioToolbox/Value.swift", "public let localValue = 1\n")
        self.write("Sources/Consumer/Imports.swift", "import AudioToolbox\nimport VideoToolbox\n")
        self.manifest(shadow_sdk=True)
        self.run_gate(
            1,
            "Consumer imports AudioToolbox without a direct dependency",
            "Consumer imports VideoToolbox without a direct dependency",
        )

    def test_excludes_third_party_headers_from_the_sdk_probe(self):
        self.write("Headers/ThirdParty.h", "int thirdPartyValue(void);\n")
        self.write("Headers/module.modulemap", 'module ThirdParty { header "ThirdParty.h" export * }\n')
        self.write("Sources/Consumer/Imports.swift", "import ThirdParty\nimport `class`\n")
        self.run_gate(
            1,
            "Consumer imports ThirdParty without a direct dependency",
            "Consumer imports class without a direct dependency",
            environment={**os.environ, "CPATH": str(self.package / "Headers")},
        )

    def test_rejects_plain_onAppear_and_task_inside_page_ui(self):
        import importlib.util

        spec = importlib.util.spec_from_file_location("check_swift_source", self.package / "scripts/check-swift-source.py")
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        self.write(
            "Sources/VikyVoice/UI/Settings/SamplePage.swift",
            "import SwiftUI\nstruct SamplePage: View {\n    var body: some View {\n        EmptyView().onAppear {}.task {}\n    }\n}\n",
        )
        self.write(
            "Sources/VikyVoice/UI/Settings/CleanPage.swift",
            "import SwiftUI\nstruct CleanPage: View {\n    var body: some View {\n        EmptyView().onPageAppear {}.pageTask {}\n    }\n}\n",
        )
        paths = [
            "Sources/VikyVoice/UI/Settings/SamplePage.swift",
            "Sources/VikyVoice/UI/Settings/CleanPage.swift",
        ]
        module.LEGACY_MAX_LINES = {}
        facts = module.source_facts(paths)
        issues = module.source_issues(paths, facts)
        self.assertEqual(len(issues), 2, issues)
        joined = "\n".join(issues)
        self.assertIn("SamplePage.swift:4: use .onPageAppear instead of .onAppear", joined)
        self.assertIn("SamplePage.swift:4: use .pageTask instead of .task", joined)
        self.assertNotIn("CleanPage.swift", joined)

    def test_rejects_system_disk_and_keychain_calls_inside_ui(self):
        import importlib.util

        spec = importlib.util.spec_from_file_location("check_swift_source", self.package / "scripts/check-swift-source.py")
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        self.write(
            "Sources/VikyVoice/UI/Settings/BadPage.swift",
            "import SwiftUI\n"
            "struct BadPage: View {\n"
            "    var body: some View {\n"
            "        let _ = Keychain.get(account: \"openai\")\n"
            "        let _ = SMAppService.mainApp.status\n"
            "        let _ = AVCaptureDevice.authorizationStatus(for: .audio)\n"
            "        let _ = AXIsProcessTrusted()\n"
            "        let _ = CGPreflightPostEventAccess()\n"
            "        let _ = SystemSounds.available()\n"
            "        let _ = AppDataLocations.all()\n"
            "        let _ = FileManager.default.fileExists(atPath: \"/tmp\")\n"
            "        let _ = AVSpeechSynthesisVoice.speechVoices()\n"
            "        let _ = AVAudioPlayer()\n"
            "        return EmptyView()\n"
            "    }\n"
            "}\n",
        )
        self.write(
            "Sources/VikyVoice/UI/Settings/GoodPage.swift",
            "import SwiftUI\n"
            "struct GoodPage: View {\n"
            "    var body: some View {\n"
            "        let _ = KeyPresenceStore.shared.presence(for: \"openai\")\n"
            "        let _ = LoginItemStore.shared.registrationState\n"
            "        let _ = SystemSounds.cachedAvailable()\n"
            "        let _ = AppDataLocationsStore.shared.locations\n"
            "        return EmptyView()\n"
            "    }\n"
            "}\n",
        )
        paths = [
            "Sources/VikyVoice/UI/Settings/BadPage.swift",
            "Sources/VikyVoice/UI/Settings/GoodPage.swift",
        ]
        module.LEGACY_MAX_LINES = {}
        facts = module.source_facts(paths)
        issues = module.source_issues(paths, facts)
        joined = "\n".join(issues)
        for symbol in (
            "Keychain.get",
            "SMAppService.mainApp",
            "AVCaptureDevice.authorizationStatus",
            "AXIsProcessTrusted",
            "CGPreflightPostEventAccess",
            "SystemSounds.available",
            "AppDataLocations.all",
            "FileManager.default",
            "AVSpeechSynthesisVoice.speechVoices",
            "AVAudioPlayer",
        ):
            self.assertIn(f"do not call {symbol} directly in UI", joined)
        self.assertNotIn("GoodPage.swift", joined)

    def test_rejects_blocking_helper_calls_inside_ui(self):
        import importlib.util

        spec = importlib.util.spec_from_file_location("check_swift_source", self.package / "scripts/check-swift-source.py")
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        self.write(
            "Sources/VikyVoice/UI/Settings/HelperCaller.swift",
            "import SwiftUI\n"
            "struct HelperCaller: View {\n"
            "    var body: some View {\n"
            "        let _ = TTSCatalog.kokoroVoices()\n"
            "        let _ = TTSCatalog.localVoices(for: .kokoro)\n"
            "        let _ = TTSCatalog.systemVoices()\n"
            "        let _ = ClonedVoiceStore.clonedVoiceURL(forID: \"cloned:1\")\n"
            "        return EmptyView()\n"
            "    }\n"
            "}\n",
        )
        paths = ["Sources/VikyVoice/UI/Settings/HelperCaller.swift"]
        module.LEGACY_MAX_LINES = {}
        facts = module.source_facts(paths)
        issues = module.source_issues(paths, facts)
        joined = "\n".join(issues)
        for symbol in (
            "TTSCatalog.kokoroVoices",
            "TTSCatalog.localVoices",
            "TTSCatalog.systemVoices",
            "ClonedVoiceStore.clonedVoiceURL",
        ):
            self.assertIn(f"do not call {symbol} directly in UI", joined)


class BridgePrerequisiteTests(unittest.TestCase):
    bridge_command = "bash ../viky-engine/scripts/build-rust-bridge.sh"
    package_resolving = re.compile(r"\bswift (?:build|test|package|run)\b|check-swift-source\.py(?! lint)")

    def dry_run(self, *targets):
        result = subprocess.run(
            ["make", "-n", *targets], cwd=ROOT, capture_output=True, text=True, timeout=30, check=False
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return [line.strip() for line in result.stdout.splitlines()]

    def test_default_make_target_runs_the_build_recipe(self):
        self.assertEqual(self.dry_run(), self.dry_run("build"))

    def test_every_package_resolving_entry_point_prepares_the_bridge_first(self):
        for target in ("build", "run", "test", "check", "check-swift", "check-swift-imports"):
            with self.subTest(target=target):
                lines = self.dry_run(target)
                self.assertIn(self.bridge_command, lines)
                resolving = [index for index, line in enumerate(lines) if self.package_resolving.search(line)]
                self.assertTrue(resolving, f"make {target} never reaches SwiftPM")
                self.assertLess(lines.index(self.bridge_command), resolving[0])

    def test_release_build_script_prepares_the_bridge_before_swiftpm(self):
        script = (ROOT / "build.sh").read_text(encoding="utf-8")
        self.assertLess(script.index('bash "$BRIDGE_SCRIPT"'), script.index('swift build -c "$CONFIG"'))
        self.assertIn('BRIDGE_SCRIPT="../viky-engine/scripts/build-rust-bridge.sh"', script)

    def test_manifest_reaches_both_engine_packages_through_one_source_path(self):
        manifest = (ROOT / "Package.swift").read_text(encoding="utf-8")
        engine = re.findall(r'\.package\(path: "([^"]+)"\)', manifest)
        bridge = re.findall(r'\.package\(name: "VikyRust", path: "([^"]+)"\)', manifest)
        self.assertEqual(engine, ["../viky-engine"])
        self.assertEqual(bridge, ["../viky-engine/Bindings/Swift"])
        self.assertEqual(manifest.count('.product(name: "VikyRust", package: "VikyRust")'), 2)


if __name__ == "__main__":
    unittest.main()
