#!/usr/bin/env python3
"""Extract changed upstream release-note sections between two source revisions."""
import pathlib
import re
import subprocess
import sys


def git(source, *args):
    return subprocess.run(
        ["git", "-C", str(source), *args],
        capture_output=True, text=True, check=True,
    ).stdout


def main():
    if len(sys.argv) != 5:
        raise SystemExit("usage: changelog.py SOURCE BASE_COMMIT END_COMMIT REPOSITORY")
    source = pathlib.Path(sys.argv[1])
    base = sys.argv[2]
    commit = sys.argv[3]
    repository = sys.argv[4]
    if not base:
        print("本次没有可比较的上次正式发布基线。")
        return

    changed = git(source, "diff", "--name-only", f"{base}..{commit}", "--", "changelog/").splitlines()
    files = [
        path for path in sorted(changed)
        if path.endswith(".md")
        and pathlib.PurePosixPath(path).name.lower() != "readme.md"
        and not re.search(r"(g100p|g100s|f7005)", pathlib.PurePosixPath(path).name, re.I)
    ]
    if not files:
        print("本次与上次发布之间没有新的适用机型 changelog。")
        return

    print("以下内容来自本次构建源码中相对上次发布新增或修改的 changelog：\n")
    for path in files:
        try:
            content = git(source, "show", f"{commit}:{path}")
        except subprocess.CalledProcessError:
            continue
        lines = content.splitlines()
        start = next((i for i, line in enumerate(lines) if re.match(r"^##\s+相对\b", line)), None)
        if start is None:
            section = "\n".join(lines[1:41]).strip()
        else:
            end = next((i for i in range(start + 1, len(lines))
                        if re.match(r"^##\s+", lines[i])), len(lines))
            section = "\n".join(lines[start:end]).strip()
        if not section:
            continue
        url = f"https://github.com/{repository}/blob/{commit}/{path}"
        print(f"#### [{pathlib.PurePosixPath(path).name}]({url})\n")
        print(section)
        print()


if __name__ == "__main__":
    main()
