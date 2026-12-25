import re
import subprocess
import sys
from pathlib import Path, PurePosixPath
from posixpath import normpath

ROOT = Path(__file__).resolve().parent.parent
LINK = re.compile(r"\]\(<?([^)>\s]+)>?(?:\s+\"[^\"]*\")?\)|\b(?:src|srcset|href)=\"([^\"]+)\"")
EXTERNAL = re.compile(r"[a-z][a-z0-9+.-]*:|#", re.IGNORECASE)
HOME = re.compile(r"/(?:Users|home)/(?!x/)[A-Za-z0-9._-]+")


def repository_files() -> list[str]:
    names = subprocess.check_output(
        ["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"], cwd=ROOT, text=True
    )
    paths = {name for name in names.split("\0") if name}
    return sorted(name for name in paths if (ROOT / name).is_file() and not (ROOT / name).is_symlink())


def link_issues(name: str, line_number: int, line: str, known: set[str]) -> list[str]:
    issues = []
    for markdown, html in LINK.findall(line):
        link = markdown or html
        if EXTERNAL.match(link):
            continue
        target = normpath(PurePosixPath(name).parent / link.split("#")[0])
        if target not in known:
            issues.append(f"{name}:{line_number}: {link} is not in the repository. Update or remove the link.")
    return issues


def main() -> int:
    files = repository_files()
    known = {parent.as_posix() for name in files for parent in PurePosixPath(name).parents} | set(files)
    issues = []
    for name in files:
        try:
            lines = (ROOT / name).read_text(encoding="utf-8").splitlines()
        except UnicodeDecodeError:
            continue
        for number, line in enumerate(lines, 1):
            for path in HOME.findall(line):
                issues.append(f"{name}:{number}: {path} names a home folder. Use ~, a repository path or /Users/x/.")
            if name.endswith(".md"):
                issues.extend(link_issues(name, number, line, known))
    print("\n".join(issues), end="\n" if issues else "")
    return int(bool(issues))


if __name__ == "__main__":
    sys.exit(main())
