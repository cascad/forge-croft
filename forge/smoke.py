#!/usr/bin/env python3
"""Check the Forge workbench against an existing binary in an isolated tmux pane."""

from __future__ import annotations

import argparse
from collections.abc import Callable
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parent.parent
PROFILE = ROOT / "forge/profile"
STEADY_BLOCK = b"\x1b[2 q"
STEADY_BAR = b"\x1b[6 q"
sys.path.insert(0, str(ROOT / "scripts/demo"))
from tui_demo import Demo  # noqa: E402

TASKS = {
    "version": "2.0.0",
    "tasks": [{
        "label": "Forge smoke",
        "type": "shell",
        "command": (
            "if test -f .smoke-error; then "
            "printf '%s:2:3: error: %s\\n' box/notes.txt 'forge-smoke diagnostic' >&2; "
            "false; else printf '%s%s\\n' FORGE_SMOKE_ TASK_OK; fi"
        ),
        "group": {"kind": "build", "isDefault": True},
        "problemMatcher": "$gcc",
    }],
}


def wait_for(check: Callable[[], bool], description: str, timeout: float = 5) -> None:
    deadline = time.monotonic() + timeout
    while not check():
        if time.monotonic() >= deadline:
            raise RuntimeError(f"Timed out: {description}")
        time.sleep(0.04)


def on_screen(demo: Demo, text: str, *, visible: bool = True) -> None:
    state = "appear on" if visible else "disappear from"
    wait_for(lambda: (text in demo.capture_text()) == visible,
             f"{text!r} should {state} the screen")


def cursor_style_after(log: Path, offset: int, style: bytes, mode: str) -> None:
    def style_was_sent() -> bool:
        with log.open("rb") as stream:
            stream.seek(offset)
            return style in stream.read()

    wait_for(style_was_sent, f"editor should send the {mode} cursor shape")


SGR = re.compile(r"\x1b\[([0-9;:]*)m")


def title_or_code_styles(demo: Demo, row_contains: str, text: str) -> set[int] | None:
    for line in demo.capture_text(styles=True).splitlines():
        if row_contains not in SGR.sub("", line) or text not in line:
            continue
        styles: set[int] = set()
        for params in SGR.findall(line.split(text, 1)[0]):
            codes = params.split(";")
            # tmux emits extended colors as separate SGR sequences.
            if codes[0].split(":", 1)[0] in {"38", "48", "58"}:
                continue
            for code in codes:
                value = int(code.split(":", 1)[0] or "0")
                if value == 0:
                    styles.clear()
                elif value in {3, 4} and code != "4:0":
                    styles.add(value)
                elif value == 23:
                    styles.discard(3)
                elif value == 24 or code == "4:0":
                    styles.discard(4)
        return styles
    return None


def has_style(demo: Demo, row: str, text: str, style: int) -> bool | None:
    styles = title_or_code_styles(demo, row, text)
    return None if styles is None else style in styles


def check_welcome(demo: Demo) -> None:
    on_screen(demo, "Go to File")
    demo.key("C-p")
    on_screen(demo, "Search files by name")
    demo.key("Escape")
    on_screen(demo, "Search files by name", visible=False)
    demo.ctrl_shift("p")
    on_screen(demo, "Type a command")
    demo.key("C-n")
    wait_for(lambda: re.search(r"▎ +Move Line Down", demo.capture_text()) is not None,
             "Ctrl+N should select the next command in the palette")
    demo.key("C-p")
    wait_for(lambda: re.search(r"▎ +Move Line Up", demo.capture_text()) is not None,
             "Ctrl+P should select the previous command in the palette")
    demo.key("Escape")
    on_screen(demo, "Type a command", visible=False)
    demo.key("C-e", "C-n")
    on_screen(demo, "Untitled-1")


def check_explorer_and_vim(demo: Demo) -> None:
    demo.key("C-b")
    on_screen(demo, "root.txt", visible=False)
    demo.key("C-e")
    on_screen(demo, "root.txt")
    demo.send_text("bl")
    on_screen(demo, "sibling.txt")
    demo.send_text("jh")
    on_screen(demo, "sibling.txt", visible=False)
    demo.send_text("ljl")
    on_screen(demo, "alpha beta")
    wait_for(lambda: has_style(demo, "Untitled-1", "notes.txt", 3) is False,
             "preview tab title should be upright")
    demo.send_text("вц")
    on_screen(demo, "alpha beta", visible=False)

    # A sibling only appears in the tree, so it can tell us the branch
    # collapsed even while the active file remains open in the editor.
    demo.key("C-e")
    demo.send_text("р")
    on_screen(demo, "sibling.txt", visible=False)
    demo.send_text("дод")
    on_screen(demo, "sibling.txt")
    demo.send_text("о0ажкш")
    on_screen(demo, "А ш з")
    log = demo.home / "tty.log"
    offset = log.stat().st_size
    demo.send_text("шд")
    on_screen(demo, "А дш з")
    cursor_style_after(log, offset, STEADY_BAR, "Insert")
    offset = log.stat().st_size
    demo.key("Escape")
    cursor_style_after(log, offset, STEADY_BLOCK, "Normal")
    demo.send_text("/дш")
    on_screen(demo, "/дш")
    demo.key("Enter")
    demo.send_text(":w")
    demo.key("Enter")
    path = demo.project / "box/notes.txt"
    wait_for(lambda: path.read_text(encoding="utf-8") == "beta\nА дш з\n",
             "saved file should contain the edited text and literal Cyrillic")


def check_tabs_terminal_and_task(demo: Demo) -> None:
    demo.key("C-t")
    on_screen(demo, "TERMINAL", visible=False)
    demo.key("C-t")
    on_screen(demo, "TERMINAL")
    demo.key("S-F6", "Tab")
    on_screen(demo, "Tab 1")
    demo.key("BTab")
    on_screen(demo, "Tab 2")
    demo.key("F6", "C-t")
    on_screen(demo, "TERMINAL", visible=False)
    demo.key("F8")
    on_screen(demo, "FORGE_SMOKE_TASK_OK")


def check_problems(demo: Demo) -> None:
    empty = "No problems have been detected in the workspace"
    log = demo.home / "tty.log"

    def focus_editor() -> None:
        offset = log.stat().st_size
        demo.key("Escape")
        cursor_style_after(log, offset, STEADY_BLOCK, "Normal")

    demo.ctrl_shift("m")
    on_screen(demo, empty)
    focus_editor()
    flag = demo.project / ".smoke-error"
    flag.touch()
    demo.key("F8")
    wait_for(lambda: has_style(demo, "А дш з", "д", 4) is True,
             "the build error should underline the reported character")
    demo.ctrl_shift("m")
    on_screen(demo, "forge-smoke diagnostic")
    on_screen(demo, "box/notes.txt:2:3: error:", visible=False)

    flag.unlink()
    focus_editor()
    demo.key("F8")
    wait_for(lambda: has_style(demo, "А дш з", "д", 4) is False,
             "a clean build should clear its underline")
    demo.ctrl_shift("m")
    on_screen(demo, empty)


def check_explorer_file_commands(demo: Demo) -> None:
    log = demo.home / "tty.log"
    offset = log.stat().st_size
    demo.key("Escape")
    cursor_style_after(log, offset, STEADY_BLOCK, "Normal")
    demo.key("C-e", "Home")
    demo.send_text("a")
    on_screen(demo, "New File in")
    demo.send_text("ж.txt")
    demo.key("Enter")
    original = demo.project / "ж.txt"
    wait_for(original.is_file, "Explorer a should create the literal Cyrillic filename")

    demo.key("C-e")
    demo.send_text("к")
    on_screen(demo, "Enter to rename")
    demo.key(*(["BSpace"] * len(original.name)))
    demo.send_text("note.txt")
    demo.key("Enter")
    renamed = demo.project / "note.txt"
    wait_for(lambda: renamed.is_file() and not original.exists(), "к should rename the file")

    demo.send_text("y")
    on_screen(demo, "Copied 1 item")
    demo.key("Home")
    demo.send_text("Ф")
    on_screen(demo, "New Folder in")
    demo.send_text("vault")
    demo.key("Enter")
    vault = demo.project / "vault"
    wait_for(vault.is_dir, "Ф should create a folder")
    demo.send_text("з")
    copied = vault / renamed.name
    wait_for(copied.is_file, "з should paste a copy into the folder")

    demo.send_text("ljч")
    on_screen(demo, "Cut 1 item")
    demo.key("Home")
    demo.send_text("A")
    on_screen(demo, "New Folder in")
    demo.send_text("drop")
    demo.key("Enter")
    demo.send_text("p")
    moved = demo.project / "drop" / copied.name
    wait_for(lambda: moved.is_file() and not copied.exists() and renamed.is_file(),
             "p should move the cut file and leave the original in the workspace")

    demo.send_text("ljв")
    on_screen(demo, "to Trash?")
    demo.key("Escape")
    on_screen(demo, "to Trash?", visible=False)
    if not moved.is_file():
        raise RuntimeError("Escape removed the file after в")

    demo.send_text("P")
    demo.send_text("Р")
    on_screen(demo, ".smoke-hidden")
    demo.send_text("H")
    on_screen(demo, ".smoke-hidden", visible=False)
    demo.send_text("К")
    # o should open the file and hand the keyboard to Normal mode.
    demo.send_text("oi")
    demo.send_text("ф-smoke")
    demo.key("Escape")
    on_screen(demo, "ф-smoke")
    demo.send_text(":w")
    demo.key("Enter")
    wait_for(lambda: "ф-smoke" in moved.read_text(), "o should open the moved file in the editor")


def check_rust_source_debug_target(demo: Demo) -> None:
    demo.key("C-p")
    demo.send_text("run-source.rs")
    demo.key("Enter")
    on_screen(demo, "forge_debug_rust_source")
    demo.ctrl_shift("p")
    demo.send_text("View: Show Run and Debug")
    on_screen(demo, "View: Show Run and Debug")
    demo.key("Enter")
    on_screen(demo, "RUN AND DEBUG")
    demo.key("Enter")
    on_screen(demo, "Build for debug failed")
    on_screen(demo, "smoke rust build")
    on_screen(demo, "[Process exited]", visible=False)


def check_debugger_setup(demo: Demo) -> None:
    demo.ctrl_shift("p")
    demo.send_text("Debug: Check Setup")
    on_screen(demo, "Debug: Check Setup")
    demo.key("Enter")
    on_screen(demo, "Python (debugpy):")
    on_screen(demo, "Rust (LLDB):")
    on_screen(demo, "Go (Delve):")
    on_screen(demo, "uv-dist")
    on_screen(demo, "Install Go")
    if (demo.home / "debug-venv-created").exists():
        raise RuntimeError("checking readiness installed the Python adapter")

    demo.key("C-p")
    demo.send_text("smoke_debug.py")
    demo.key("Enter")
    on_screen(demo, "smoke_value")
    demo.ctrl_shift("p")
    demo.send_text("Debug: Select and Start Debugging")
    on_screen(demo, "Debug: Select and Start Debugging")
    demo.key("Enter")
    on_screen(demo, "Debug Configuration")
    on_screen(demo, "Other Python")
    demo.key("C-n")
    demo.send_text(f"\x1b[{ord('т')};5u")
    demo.key("C-p", "Enter")
    on_screen(demo, "smoke pip failure")
    demo.key("F5")
    wait_for((demo.home / "debugpy-launched").is_file,
             "F5 should retry importing debugpy and start the adapter")
    on_screen(demo, "Debugging Smoke Python")
    if (demo.home / "debug-venv-created").read_text() != "created\n":
        raise RuntimeError("retry recreated the venv instead of repairing debugpy")
    demo.key("S-F5")


RUN_LINE = "FORGE_WRAP_START " + "x" * 43 + " FORGE_WRAP_END"


def check_run_terminal_wrap(demo: Demo) -> None:
    # A completed line from a wide split must stay readable when narrowed.
    demo._tmux("resize-window", "-t", "demo", "-x", "300")
    demo.ctrl_shift("p")
    demo.send_text("Terminal: Focus Terminal")
    on_screen(demo, "Terminal: Focus Terminal")
    demo.key("Enter")
    on_screen(demo, "TERMINAL")
    demo.key("S-F6", "C-p")
    demo.send_text("smoke_")
    on_screen(demo, "2 matches")
    demo.key("C-n")
    wait_for(lambda: re.search(r"▎ +\S+ +smoke_debug\.py", demo.capture_text()) is not None,
             "Ctrl+N should select the next file in Quick Open")
    demo.key("C-p")
    wait_for(lambda: re.search(r"▎ +\S+ +smoke_wrap\.sh", demo.capture_text()) is not None,
             "Ctrl+P should select the previous file in Quick Open")
    demo.key("Enter")
    on_screen(demo, "FORGE_WRAP_")
    demo.ctrl_shift("p")
    demo.send_text("View: Show Run and Debug")
    on_screen(demo, "View: Show Run and Debug")
    demo.key("Enter")
    on_screen(demo, "RUN AND DEBUG")
    demo.key("Enter")
    on_screen(demo, "[Process exited]")
    on_screen(demo, RUN_LINE)

    demo._tmux("resize-window", "-t", "demo", "-x", "175")

    def wrapped_output() -> bool:
        rows = demo.capture_text().splitlines()
        # Match the process's terminal rows, rather than its source editor.
        return any(
            "FORGE_WRAP_START " in row and "FORGE_WRAP_END" in following
            for row, following in zip(rows, rows[1:])
            if "printf" not in row
        )

    try:
        wait_for(wrapped_output, "the completed output should wrap in the narrower run split")
    except RuntimeError as error:
        rows = demo.capture_text().splitlines()
        start = next((i for i, row in enumerate(rows) if "FORGE_WRAP_START " in row),
                     max(0, len(rows) - 10))
        raise RuntimeError(f"{error}\n" + "\n".join(rows[start:start + 6])) from error


def fake_debugger_tools(home: Path) -> Path:
    tools = {
        ".croft/servers/uv-dist/uv": """#!/bin/sh
case "$1:$5" in
    venv:) test "$4" = "$HOME/.croft/debug-venv" || exit 1
        mkdir -p "$4/bin"
        cp "$HOME/adapter-python" "$4/bin/python"
        echo created >> "$HOME/debug-venv-created" ;;
    pip:debugpy)
        if [ ! -f "$HOME/debugpy-pip-failed" ]; then
            touch "$HOME/debugpy-pip-failed"
            echo 'smoke pip failure' >&2
            exit 1
        fi
        touch "$HOME/debugpy-installed" ;;
    *) exit 1 ;;
esac
""",
        "adapter-python": """#!/bin/sh
case "$1:$2" in
    -I:--version) exit 0 ;;
    -I:-c) test -f "$HOME/debugpy-installed" ;;
    -m:debugpy.adapter) touch "$HOME/debugpy-launched"; exec cat > /dev/null ;;
    *) exit 1 ;;
esac
""",
        "bin/lldb-dap": "#!/bin/sh\nexit 1\n",
        "bin/rustc": "#!/bin/sh\necho 'smoke rust build' >&2\nexit 1\n",
        ".croft/servers/go/dlv": "#!/bin/sh\nexit 1\n",
    }
    for name, text in tools.items():
        file = home / name
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(text)
        file.chmod(0o755)
    bin_dir = home / "bin"
    # The fixture must exercise Croft's managed uv path even on CI hosts
    # that already have uv, Delve, or a different LLDB on PATH.
    for name in ("bash", "cat", "cp", "env", "git", "mkdir", "python3", "sh", "tmux", "touch"):
        if program := shutil.which(name):
            (bin_dir / name).symlink_to(program)
    return bin_dir


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", nargs="?", type=Path, default=ROOT / ".forge/bin/croft")
    binary = parser.parse_args().binary.resolve()
    if not binary.is_file() or not os.access(binary, os.X_OK):
        parser.error(f"executable not found: {binary}. Build Forge Croft first")
    if not shutil.which("tmux"):
        parser.error("tmux is required (sudo apt install tmux in Ubuntu)")

    os.environ["CROFT_DEMO_TERMINAL"] = "xterm"
    os.environ["SHELL"] = "/bin/bash"
    if sys.platform == "linux":
        os.environ["LC_ALL"] = "C.UTF-8"
    for name in ("TERM_PROGRAM", "TERM_PROGRAM_VERSION", "CROFT_FOCUS", "CROFT_SESSION_PERSISTENT"):
        os.environ.pop(name, None)

    started = time.monotonic()
    config = json.loads((PROFILE / "config.json").read_text(encoding="utf-8"))
    files = {
        "box/notes.txt": "alpha beta\nА ж з\n",
        "box/sibling.txt": "sibling\n",
        "root.txt": "root\n",
        "run-source.rs": "fn main() { let forge_debug_rust_source = 42; }\n",
        "smoke_debug.py": "smoke_value = 1\nprint(smoke_value)\n",
        "smoke_wrap.sh": f"printf '%s%s\\n' '{RUN_LINE[:11]}' '{RUN_LINE[11:]}'\n",
        ".smoke-hidden": "",
        ".vscode/launch.json": json.dumps({"configurations": [
            {"name": name, "type": "debugpy", "request": "launch",
             "program": "${workspaceFolder}/smoke_debug.py"}
            for name in ("Smoke Python", "Other Python")
        ]}),
        ".vscode/settings.json": json.dumps({"files.exclude": {".smoke-hidden": True}}),
        ".vscode/tasks.json": json.dumps(TASKS),
    }
    checks = (
        ("Welcome, Quick Open and Command Palette navigation", check_welcome),
        ("Explorer focus, branch navigation and Vim input", check_explorer_and_vim),
        ("Tabs, terminal focus and F8 build task", check_tabs_terminal_and_task),
        ("Problems shortcut and inline build diagnostics", check_problems),
        ("Explorer file commands on QWERTY and ЙЦУКЕН", check_explorer_file_commands),
        ("Executable Rust source reaches the debugger build", check_rust_source_debug_target),
        ("Debug picker navigation and Python installation retry", check_debugger_setup),
        ("Run terminal output wraps in a narrower split", check_run_terminal_wrap),
    )
    with Demo(binary, cols=132, rows=45, user_config=config, files=files) as demo:
        (demo.project / "run-source.rs").chmod(0o755)
        shutil.copyfile(PROFILE / "keybindings.json", demo.home / ".config/croft/keybindings.json")
        (demo.home / ".hushlogin").touch()
        fake_bin = fake_debugger_tools(demo.home)
        inherited_path = os.environ["PATH"]
        os.environ["PATH"] = str(fake_bin)
        try:
            demo.start(settle=0)
        finally:
            os.environ["PATH"] = inherited_path
        log = demo.home / "tty.log"
        log.touch()
        demo.capture_output_to(log)
        for name, check in checks:
            try:
                check(demo)
            except (RuntimeError, subprocess.CalledProcessError) as error:
                print(f"FAIL {name}. {error}", file=sys.stderr)
                try:
                    lines = [line.rstrip() for line in demo.capture_text().splitlines() if line.strip()]
                    print("\n".join(lines[:8] + lines[-2:]), file=sys.stderr)
                except subprocess.CalledProcessError:
                    pass
                return 1
            print(f"OK   {name}", flush=True)
    print(f"{len(checks)} smoke scenarios passed in {time.monotonic() - started:.1f}s")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
