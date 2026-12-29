#!/usr/bin/env python3
"""Apply the custom patches listed in custom-patches/README.md."""
import os
import pathlib
import subprocess
import sys


ROOT = pathlib.Path(os.environ.get("FW_SRC", pathlib.Path(__file__).resolve().parents[2])).resolve()
PATCH_DIR = ROOT / "custom-patches"
README = PATCH_DIR / "README.md"
STATUS = ROOT / "tmp" / "custom-patch-status.md"


def patch_rows():
    rows = []
    for line in README.read_text(encoding="utf-8").splitlines():
        if not line.startswith("|") or line.lstrip().startswith("|--"):
            continue
        columns = [cell.strip() for cell in line.strip("|").split("|")]
        if len(columns) != 3 or columns[0] in ("补丁", "---"):
            continue
        name = columns[0].strip("`")
        if not name.endswith(".patch"):
            continue
        path = pathlib.PurePosixPath(name)
        if path.is_absolute() or ".." in path.parts:
            raise ValueError(f"unsafe patch path in README: {name}")
        rows.append((name, columns[1], columns[2]))
    return rows


def write_status(rows):
    lines = [
        "### 本地补丁应用状态",
        "",
        "| 补丁 | README 说明 | 本次构建状态 |",
        "| :--- | :--- | :--- |",
    ]
    lines.extend(f"| `{name}` | {description} | {state} |"
                 for name, description, state in rows)
    lines.append("")
    STATUS.parent.mkdir(parents=True, exist_ok=True)
    STATUS.write_text("\n".join(lines), encoding="utf-8", newline="\n")


def main():
    if not README.is_file():
        raise SystemExit(f"::error::Missing patch manifest: {README}")

    manifest = patch_rows()
    names = [name for name, _, _ in manifest]
    if len(names) != len(set(names)):
        raise SystemExit("::error::custom-patches/README.md lists a patch more than once")

    active = {name for name, state, _ in manifest if state != "已删除"}
    on_disk = {
        path.relative_to(PATCH_DIR).as_posix()
        for path in PATCH_DIR.rglob("*.patch")
        if path.is_file()
    }
    unlisted = sorted(on_disk - active)
    missing = sorted(active - on_disk)
    if unlisted or missing:
        detail = []
        rows = [
            (name, description, "已删除" if state == "已删除" else "缺失")
            for name, state, description in manifest
        ]
        write_status(rows)
        if unlisted:
            detail.append("not listed: " + ", ".join(unlisted))
        if missing:
            detail.append("missing: " + ", ".join(missing))
        raise SystemExit("::error::Patch manifest mismatch (" + "; ".join(detail) + ")")

    rows = []
    for name, expected, description in manifest:
        if expected == "已删除":
            rows.append((name, description, "已删除"))
            continue
        if expected != "启用":
            rows.append((name, description, "配置错误"))
            write_status(rows + [(n, d, "未执行") for n, _, d in manifest[len(rows):]])
            raise SystemExit(f"::error::Unsupported patch state '{expected}' for {name}; use 启用 or 已删除")

        patch_file = PATCH_DIR / name
        check = subprocess.run(
            ["git", "apply", "--check", str(patch_file)],
            cwd=ROOT, capture_output=True, text=True,
        )
        if check.returncode:
            message = (check.stderr or check.stdout).strip().replace("\n", " ").replace("|", r"\|")
            rows.append((name, description, f"失败：{message}"))
            print(f"::warning::Custom patch does not apply: {name}: {message}")
            continue

        applied = subprocess.run(
            ["git", "apply", str(patch_file)],
            cwd=ROOT, capture_output=True, text=True,
        )
        if applied.returncode:
            message = (applied.stderr or applied.stdout).strip().replace("\n", " ").replace("|", r"\|")
            rows.append((name, description, f"失败：{message}"))
            print(f"::warning::Could not apply custom patch: {name}: {message}")
            continue
        rows.append((name, description, "已应用"))

    write_status(rows)
    print(STATUS.read_text(encoding="utf-8"), end="")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print(f"::error::{error}", file=sys.stderr)
        sys.exit(1)
