import argparse
import json
import os
import subprocess
import sys
from collections import Counter
from pathlib import Path
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parent.parent
MAX_LINES = 1000
LEGACY_MAX_LINES = {
    "Sources/VikyVoice/AppState.swift": 2331,
    "Tests/VikyVoiceTests/MeetingCoordinatorTests.swift": 1340,
}
PAGE_LIFECYCLE_UI_PREFIX = "Sources/VikyVoice/UI/"
PAGE_LIFECYCLE_ALLOWED = {
    "Sources/VikyVoice/UI/Kit/PageLifecycle.swift",
    "Sources/VikyVoice/UI/Kit/WidgetChrome.swift",
    "Sources/VikyVoice/UI/MainWindowView.swift",
    "Sources/VikyVoice/UI/MeetingLive/MeetingLiveView.swift",
    "Sources/VikyVoice/UI/Settings/VoiceCloneSheet.swift",
    "Sources/VikyVoice/UI/Theme/ThemeAppearance.swift",
    "Sources/VikyVoice/UI/Welcome/WelcomeView.swift",
}


def swift_paths() -> list[str]:
    names = subprocess.check_output(
        ["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", "*.swift"],
        cwd=ROOT,
    )
    paths = {os.fsdecode(name) for name in names.split(b"\0") if name}
    return sorted(name for name in paths if (ROOT / name).is_file())


def source_facts(paths: list[str]) -> dict:
    info = json.loads(subprocess.check_output(["swift", "-print-target-info"], cwd=ROOT))
    host = Path(info["paths"]["runtimeResourcePath"]) / "host"
    command = [
        "swift", "-I", str(host), "-L", str(host), "-Xlinker", "-rpath", "-Xlinker", str(host),
        "scripts/check-swift-syntax.swift",
    ]
    return json.loads(subprocess.check_output(command, input=json.dumps(paths), text=True, cwd=ROOT))


def import_boundaries() -> tuple[dict[str, tuple[str, set[str]]], set[str]]:
    package = json.loads(subprocess.check_output(["swift", "package", "describe", "--type", "json"], cwd=ROOT))
    modules = {target["name"]: target["c99name"] for target in package["targets"]}
    package_modules = set(modules.values())
    boundaries = {}
    for target in package["targets"]:
        if target["module_type"] != "SwiftTarget":
            continue
        allowed = set(target.get("product_dependencies", []))
        package_modules.update(allowed)
        allowed.update(modules[name] for name in target.get("target_dependencies", []))
        for source in target["sources"]:
            name = (Path(target["path"]) / source).as_posix()
            boundaries[name] = (target["name"], allowed)
    return boundaries, package_modules


def available_sdk_modules(modules: set[str]) -> set[str]:
    candidates = sorted(module for module in modules if module.isascii() and module.isidentifier())
    if not candidates:
        return set()
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True, cwd=ROOT).strip()
    platform = subprocess.check_output(
        ["xcrun", "--sdk", "macosx", "--show-sdk-platform-path"], text=True, cwd=ROOT
    ).strip()
    frameworks = Path(platform) / "Developer" / "Library" / "Frameworks"
    source = "".join(f'#if canImport(`{module}`)\nprint("{module}")\n#endif\n' for module in candidates)
    environment = os.environ.copy()
    for name in ("CPATH", "C_INCLUDE_PATH", "CPLUS_INCLUDE_PATH", "OBJC_INCLUDE_PATH"):
        environment.pop(name, None)
    with TemporaryDirectory(prefix="viky-sdk-probe-") as directory:
        available = subprocess.check_output(
            ["swift", "-sdk", sdk, "-Fsystem", str(frameworks), "-"],
            cwd=directory,
            env=environment,
            input=source,
            text=True,
        )
    return set(available.splitlines())


def import_issues(boundaries: dict[str, tuple[str, set[str]]], package_modules: set[str], facts: dict) -> list[str]:
    imports = []
    for name, (target, allowed) in boundaries.items():
        for entry in facts[name]["imports"]:
            module = entry["module"]
            if module not in allowed:
                imports.append((name, entry["line"], target, module))
    available = available_sdk_modules({module for _, _, _, module in imports} - package_modules)
    return [
        f"{name}:{line}: {target} imports {module} without a direct dependency"
        for name, line, target, module in imports
        if module not in available
    ]


def source_issues(paths: list[str], facts: dict) -> list[str]:
    issues = []
    for name in paths:
        issues.extend(f"{name}:{line}: remove the inline Swift lint suppression" for line in facts[name]["suppressions"])
        if name.startswith(PAGE_LIFECYCLE_UI_PREFIX):
            for call in facts[name]["forbiddenUICalls"]:
                issues.append(
                    f"{name}:{call['line']}: do not call {call['symbol']} directly in UI; "
                    "read from its off-main shared owner instead."
                )
        if name.startswith(PAGE_LIFECYCLE_UI_PREFIX) and name not in PAGE_LIFECYCLE_ALLOWED:
            for call in facts[name]["lifecycleCalls"]:
                replacement = ".onPageAppear" if call["name"] == "onAppear" else ".pageTask"
                issues.append(
                    f"{name}:{call['line']}: use {replacement} instead of .{call['name']} in page UI "
                    "so hidden prepared pages do not run appear-time work early."
                )
        with (ROOT / name).open(encoding="utf-8") as source:
            line_count = sum(1 for _ in source)
        limit = LEGACY_MAX_LINES.get(name, MAX_LINES)
        if line_count > limit:
            issues.append(f"{name}: {line_count} physical lines exceed its limit of {limit}. Split by responsibility.")
        elif name in LEGACY_MAX_LINES and line_count < limit:
            action = "remove its frozen limit" if line_count <= MAX_LINES else f"lower its frozen limit to {line_count}"
            issues.append(f"{name}: {line_count} physical lines is below its frozen limit of {limit}; {action}.")
    for name in sorted(set(LEGACY_MAX_LINES) - set(paths)):
        issues.append(f"{name}: remove its frozen line limit; the file no longer exists.")
    return issues


def lint_issues(paths: list[str]) -> list[str]:
    with TemporaryDirectory(prefix="viky-swiftlint-") as directory:
        snapshot = str(Path(directory) / "current.json")
        command = [
            "swiftlint", "lint", "--strict", "--quiet", "--no-cache", "--reporter", "json",
            "--write-baseline", snapshot, *paths,
        ]
        result = subprocess.run(command, check=False, cwd=ROOT, capture_output=True, text=True)
        if result.stderr:
            print(result.stderr, end="", file=sys.stderr)
        if result.returncode not in (0, 2) or not Path(snapshot).is_file():
            raise SystemExit(result.stdout or f"SwiftLint snapshot failed with status {result.returncode}")
        if result.returncode == 2 and not json.loads(result.stdout):
            raise SystemExit("SwiftLint failed without reporting violations")
        findings = json.loads(subprocess.check_output(
            ["swiftlint", "baseline", "compare", ".swiftlint-baseline.json", "--other-baseline", snapshot,
             "--reporter", "json"],
            cwd=ROOT,
        ))
        current = Counter(freeze_key(entry) for entry in json.loads(Path(snapshot).read_text(encoding="utf-8")))
    frozen = Counter(
        freeze_key(entry) for entry in json.loads((ROOT / ".swiftlint-baseline.json").read_text(encoding="utf-8"))
    )
    issues = []
    for item in findings:
        issues.append(f"{repo_path(item['file'])}:{item['line']}:{item['character']}: {item['reason']} ({item['rule_id']})")
    for (path, rule, text), count in sorted((frozen - current).items()):
        issues.append(
            f"{path}: .swiftlint-baseline.json freezes {count} more {rule} violation(s) than remain on "
            f"`{text.strip()}`. Remove the stale baseline rows."
        )
    return issues


def repo_path(name: str) -> str:
    path = Path(name)
    if path.is_absolute():
        path = path.resolve().relative_to(ROOT)
    return path.as_posix()


def freeze_key(entry: dict) -> tuple[str, str, str]:
    violation = entry["violation"]
    return repo_path(violation["location"]["file"]), violation["ruleIdentifier"], entry["text"]


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("check", choices=("imports", "lint"), nargs="?")
    check = parser.parse_args().check
    paths = swift_paths() if check != "imports" else []
    boundaries, package_modules = import_boundaries() if check != "lint" else ({}, set())
    facts = source_facts(sorted(set(paths) | boundaries.keys()))
    issues = import_issues(boundaries, package_modules, facts)
    if check != "imports":
        issues.extend(source_issues(paths, facts))
        issues.extend(lint_issues(paths))
    for issue in issues:
        print(issue)
    return int(bool(issues))


if __name__ == "__main__":
    raise SystemExit(main())
