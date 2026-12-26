#!/usr/bin/env python3
"""Check the Forge workbench against an existing binary in an isolated tmux pane."""

from __future__ import annotations

import argparse
import base64
from collections.abc import Callable
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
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


def text_backgrounds(demo: Demo, text: str) -> tuple[str, ...]:
    for line in demo.capture_text(styles=True).splitlines():
        start = SGR.sub("", line).find(text)
        if start < 0:
            continue
        chars, *runs = SGR.split(line)
        background = ""
        cells = [background] * len(chars)
        for params, chars in zip(runs[::2], runs[1::2]):
            if params.startswith(("48;", "48:")):
                background = params
            elif not params.startswith(("38;", "38:", "58;", "58:")):
                for code in params.split(";"):
                    if code in {"", "0", "49"}:
                        background = ""
                    elif re.fullmatch(r"4[0-7]|10[0-7]", code):
                        background = code
            cells.extend([background] * len(chars))
        return tuple(cells[start:start + len(text)])
    return ()


def check_welcome(demo: Demo) -> None:
    on_screen(demo, "Go to File")
    demo.key("C-p")
    on_screen(demo, "Search files by name")
    demo.key("Escape")
    on_screen(demo, "Search files by name", visible=False)
    demo.ctrl_shift("p")
    on_screen(demo, "Type a command")
    demo.send_text("Move Line")
    on_screen(demo, "Move Line Up")
    on_screen(demo, "Move Line Down")

    def selection() -> str | None:
        match = re.search(r"▎[^\S\n]+(Move Line (?:Up|Down))", demo.capture_text())
        return match.group(1) if match else None

    wait_for(lambda: selection() is not None, "command palette selects a matching command")
    first = selection()
    demo.key("C-n")
    wait_for(lambda: selection() is not None and selection() != first,
             "Ctrl+N should select the next matching command in the palette")
    demo.key("C-p")
    wait_for(lambda: selection() == first,
             "Ctrl+P should return to the first matching command in the palette")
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
    demo.key("C-e")
    demo.send_text(f"\x1b[{ord('у')};5u")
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


def check_visual_selection(demo: Demo) -> None:
    def cursor() -> tuple[int, int]:
        x, y = demo._tmux("display-message", "-p", "-t", "demo", "#{cursor_x} #{cursor_y}").split()
        return int(x), int(y)

    demo.send_text("gg0")
    on_screen(demo, "Ln 1, Col 1")
    x, y = cursor()
    normal = text_backgrounds(demo, "beta")
    log = demo.home / "tty.log"
    offset = log.stat().st_size
    demo.send_text("v")

    def first_char_selected() -> bool:
        colors = text_backgrounds(demo, "beta")
        return bool(colors) and colors[0] not in {normal[0], colors[1]}

    wait_for(first_char_selected, "v should highlight the character under the cursor")
    selection_color, _, _, unselected_color = text_backgrounds(demo, "beta")
    demo.send_text("ll")
    wait_for(lambda: text_backgrounds(demo, "beta") == (selection_color,) * 3 + (unselected_color,),
             "Visual motion should highlight through the cursor")
    demo.send_text("$")
    wait_for(lambda: text_backgrounds(demo, "beta") == (selection_color,) * 4
             and cursor() == (x + 3, y), "Visual $ should put the cursor on the last character")
    if STEADY_BAR in log.read_bytes()[offset:]:
        raise RuntimeError("Visual should keep the block cursor")
    demo.key("Escape")
    demo.send_text("v0")
    wait_for(lambda: text_backgrounds(demo, "beta") == (selection_color,) * 4
             and cursor() == (x, y), "backwards Visual selection should include both ends")
    demo.send_text("d")
    on_screen(demo, "beta", visible=False)
    on_screen(demo, "А дш з")
    demo.send_text("u")
    on_screen(demo, "beta")


def check_tabs_terminal_and_task(demo: Demo) -> None:
    demo.key("C-t")
    on_screen(demo, "TERMINAL", visible=False)
    demo.key("C-t")
    on_screen(demo, "TERMINAL")
    for keys, expected in (
        ("\x1b[6;3~", ("PORTS", "CAPTURES", "PROBLEMS", "OUTPUT", "TERMINAL")),
        ("\x1b[5;3~", ("OUTPUT", "PROBLEMS", "CAPTURES", "PORTS", "TERMINAL")),
    ):
        for tab in expected:
            demo.send_text(keys)
            wait_for(lambda: has_style(demo, "PROBLEMS", tab, 4) is True,
                     f"Alt+PageUp/Down should activate {tab} in the bottom panel")
    demo.send_text("\x1b[5;3~")
    wait_for(lambda: has_style(demo, "PROBLEMS", "OUTPUT", 4) is True,
             "Alt+PageUp should leave the shell for Output")
    demo.key("BTab")
    wait_for(lambda: has_style(demo, "PROBLEMS", "PROBLEMS", 4) is True,
             "Shift+Tab can cycle from Output to Problems")
    demo.key("Tab")
    wait_for(lambda: has_style(demo, "PROBLEMS", "OUTPUT", 4) is True,
             "Tab can cycle from Problems to Output")
    demo.send_text("\x1b[6;3~")
    wait_for(lambda: has_style(demo, "PROBLEMS", "TERMINAL", 4) is True,
             "Alt+PageDown should return to the shell")

    # The shell keeps Tab, Shift+Tab and the physical Ctrl+U / Ctrl+D bindings.
    demo.send_text(
        "python3 -c 'import sys,termios,tty; previous=termios.tcgetattr(0); tty.setraw(0); "
        'print("FORGE_TAB_" + "READY", end="\\r\\n", flush=True); '
        "data=sys.stdin.buffer.read(6); termios.tcsetattr(0,termios.TCSANOW,previous); "
        'print("FORGE_TAB_BYTES", data.hex())\''
    )
    demo.key("Enter")
    on_screen(demo, "FORGE_TAB_READY")
    demo.key("Tab", "BTab")
    demo.send_text("\x1b[117;5u\x1b[100;5u")
    on_screen(demo, "FORGE_TAB_BYTES 091b5b5a1504")
    demo.key("S-F6", "Tab")
    on_screen(demo, "Tab 1")
    demo.key("BTab")
    on_screen(demo, "Tab 2")
    demo.key("F6", "C-t")
    on_screen(demo, "TERMINAL", visible=False)
    demo.key("F8")
    on_screen(demo, "FORGE_SMOKE_TASK_OK")


OBJECT_LINES = (
    "wrap((ё) + value)",
    'str("a\\"b", \'old\', `raw`)',
    "angle <old> [stash] keep",
    "<box><item>name</item></box>",
    "marker {",
    "  setup",
    "}",
    "empty()",
    "",
    "One. Two!",
    "",
    "First paragraph.",
    "Last line.",
    "",
    "Next paragraph.",
)


def check_vim_text_objects(demo: Demo) -> None:
    demo.key("C-p")
    on_screen(demo, "Search files by name")
    demo.send_text("vim-objects.txt")
    demo.key("Enter")
    pair_line = OBJECT_LINES[0]
    on_screen(demo, pair_line)
    demo.send_text("gg0fёvi(")
    middle = pair_line.index("ё")

    def inner_selected() -> bool:
        colors = text_backgrounds(demo, pair_line)
        return bool(colors) and colors[middle] != colors[middle - 1] == colors[middle + 1]

    wait_for(inner_selected, "vi( should highlight only the inner character")
    selection_color = text_backgrounds(demo, pair_line)[middle]
    demo.send_text("i(")
    highlighted_line = pair_line.replace(" ", "·")
    wait_for(lambda: text_backgrounds(demo, highlighted_line)[5:-1] == (selection_color,) * (len(pair_line) - 6),
             "repeating i( should select the enclosing pair's contents")
    log = demo.home / "tty.log"
    offset = log.stat().st_size
    expected = b"\x1b]52;c;" + base64.b64encode(pair_line[5:-1].encode()) + b"\x07"
    demo.send_text("y")
    wait_for(lambda: expected in log.read_bytes()[offset:], "Visual yank should copy the selected object")
    demo.send_text("gg0fёvi(ld")
    on_screen(demo, "wrap(( + value)")
    demo.send_text("u")
    on_screen(demo, pair_line)
    demo.send_text("gg0fёмф(в")
    on_screen(demo, "wrap( + value)")
    demo.send_text("u")
    on_screen(demo, pair_line)

    demo.send_text("2G0fa" + 'ci"Z')
    demo.key("Escape")
    on_screen(demo, 'str("Z", \'old\', `raw`)')
    demo.send_text("u")
    on_screen(demo, OBJECT_LINES[1])
    demo.send_text("3G0fodi>")
    on_screen(demo, "angle <> [stash] keep")
    demo.send_text("0fsdi]")
    on_screen(demo, "angle <> [] keep")
    demo.send_text("4G0fndat")
    on_screen(demo, "<box></box>")

    demo.send_text("6G0ci}patched")
    demo.key("Escape")
    on_screen(demo, "patched")
    on_screen(demo, "setup", visible=False)
    demo.send_text("u")
    on_screen(demo, "setup")
    demo.send_text("8G0f(ci(inside")
    demo.key("Escape")
    on_screen(demo, "empty(inside)")
    demo.send_text("u")
    on_screen(demo, "empty()")
    demo.send_text("8G02sE")
    demo.key("Escape")
    on_screen(demo, "Epty()")
    demo.send_text("u")
    on_screen(demo, "empty()")

    demo.send_text("10G0cisFresh")
    demo.key("Escape")
    on_screen(demo, "Fresh Two!")
    demo.send_text("13G0dip")
    on_screen(demo, "First paragraph.", visible=False)
    on_screen(demo, "Next paragraph.")


def check_vim_clipboard(demo: Demo) -> None:
    # Simulate Linux clipboard tools that would stall or return stale guest
    # clipboard contents if the editor tried to use them under WezTerm.
    for name in ("wl-copy", "wl-paste"):
        helper = demo.home / "bin" / name
        helper.write_text('#!/bin/sh\ntouch "$HOME/guest-clipboard-used"\n/bin/sleep 1\necho stale\n')
        helper.chmod(0o755)

    demo.key("C-p")
    on_screen(demo, "Search files by name")
    demo.send_text("cut-paste.txt")
    demo.key("Enter")
    cut = "FORGE_DD_строка"
    on_screen(demo, cut)
    log = demo.home / "tty.log"
    offset = log.stat().st_size
    demo.send_text("gg0dd")
    on_screen(demo, cut, visible=False)
    packet = b"\x1b]52;c;" + base64.b64encode((cut + "\n").encode()) + b"\x07"
    wait_for(lambda: packet in log.read_bytes()[offset:], "dd should copy the whole line to the host")
    demo.send_text("p")
    wait_for(lambda: re.search(r"FORGE_DD_KEEP[^\n]*\n[^\n]*" + cut, demo.capture_text()) is not None,
             "p should restore the cut text as a line below the cursor")
    if (demo.home / "guest-clipboard-used").exists():
        raise RuntimeError("dd and p should avoid Linux clipboard tools in terminal mode")


def check_auto_save(demo: Demo) -> None:
    demo.key("C-p")
    on_screen(demo, "Search files by name")
    demo.send_text("autosave.txt")
    demo.key("Enter")
    on_screen(demo, "FORGE_AUTOSAVE")
    demo.send_text("A saved")
    on_screen(demo, "FORGE_AUTOSAVE saved")
    path = demo.project / "autosave.txt"
    wait_for(lambda: path.read_text(encoding="utf-8") == "FORGE_AUTOSAVE saved\n",
             "auto-save should write the edit while the file still has focus")
    demo.key("Escape")


def check_navigation_history(demo: Demo) -> None:
    for file, marker in (("nav-origin.txt", "FORGE_NAV_ORIGIN"), ("nav-target.txt", "FORGE_NAV_TARGET")):
        demo.key("C-p")
        on_screen(demo, "Search files by name")
        demo.send_text(file)
        demo.key("Enter")
        on_screen(demo, marker)
        if file == "nav-origin.txt":
            demo.send_text("0ll")
            on_screen(demo, "Ln 1, Col 3")
    demo.send_text("0l")
    on_screen(demo, "Ln 1, Col 2")
    # CSI-u from the Forge profile, and hosts reporting the active layout.
    for modifier in (3, 9):  # Alt, Cmd
        for back, forward in ("[]", "хъ"):
            demo.send_text(f"\x1b[{ord(back)};{modifier}u")
            on_screen(demo, "FORGE_NAV_ORIGIN")
            on_screen(demo, "Ln 1, Col 3")
            demo.send_text(f"\x1b[{ord(forward)};{modifier}u")
            on_screen(demo, "FORGE_NAV_TARGET")
            on_screen(demo, "Ln 1, Col 2")


def check_save_on_quit(demo: Demo) -> None:
    demo.key("C-p")
    on_screen(demo, "Search files by name")
    demo.send_text("quit-save.txt")
    demo.key("Enter")
    on_screen(demo, "FORGE_QUIT")
    # Send both before the debounce can save the edit in the background.
    demo.send_text("A saved on quit\x1b[113;5u")
    on_screen(demo, "UNSAVED CHANGES")
    on_screen(demo, "[S]ave all and quit")
    demo.key("s")

    def quit_and_saved() -> bool:
        session = subprocess.run(
            ["tmux", "-L", demo.socket, "has-session", "-t", "demo"], capture_output=True,
        )
        path = demo.project / "quit-save.txt"
        return session.returncode != 0 and path.read_text(encoding="utf-8") == "FORGE_QUIT saved on quit\n"

    wait_for(quit_and_saved, "the quit dialog should write the edited file and exit")


def check_symbol_navigation(demo: Demo) -> None:
    demo.key("C-p")
    on_screen(demo, "Search files by name")
    demo.send_text("symbol-nav.rs")
    demo.key("Enter")
    on_screen(demo, "FORGE_SYMBOL_NAV")
    wait_for(lambda: (demo.home / "symbol-lsp-open").exists(),
             "the language server should open the navigation fixture")

    alt_j = "\x1b[106;3u"
    demo.send_text("3G0l")
    on_screen(demo, "Ln 3, Col 2")
    demo.send_text(alt_j)
    on_screen(demo, "Ln 1, Col 4")
    demo.send_text("\x1b[91;9u")
    on_screen(demo, "Ln 3, Col 2")
    demo.send_text("\x1b[93;9u")
    on_screen(demo, "Ln 1, Col 4")

    demo.send_text("ll")
    demo.send_text(alt_j)
    on_screen(demo, "2 references")
    on_screen(demo, "symbol-nav.rs:2")
    on_screen(demo, "symbol-nav.rs:3")
    on_screen(demo, "symbol-nav.rs:1", visible=False)
    demo.key("Down")
    demo.key("Enter")
    on_screen(demo, "Ln 3, Col 1")
    demo.send_text("\x1b[91;3u")
    on_screen(demo, "Ln 1, Col 6")

    demo.send_text("4G0")
    on_screen(demo, "Ln 4, Col 1")
    demo.send_text(alt_j)
    on_screen(demo, "1 references")
    on_screen(demo, "symbol-nav.rs:2")
    demo.key("Enter")
    on_screen(demo, "Ln 2, Col 1")
    demo.send_text("5G0")
    demo.send_text(alt_j)
    on_screen(demo, "No references found")
    on_screen(demo, "Ln 5, Col 1")


def check_vim_half_page(demo: Demo) -> None:
    demo.key("C-p")
    on_screen(demo, "Search files by name")
    demo.send_text("half-page.txt")
    demo.key("Enter")
    on_screen(demo, "SCROLL_LINE_001")
    demo.send_text("6G0ll")
    on_screen(demo, "Ln 6, Col 3")
    visible = len(re.findall(r"SCROLL_LINE_\d{3}", demo.capture_text()))
    if visible < 10:
        raise RuntimeError("the fixture should fill the editor viewport")
    demo.send_text("\x1b[100;5u")
    on_screen(demo, f"Ln {6 + visible // 2}, Col 3")
    on_screen(demo, "SCROLL_LINE_001", visible=False)
    demo.send_text("\x1b[117;5u")
    on_screen(demo, "Ln 6, Col 3")
    on_screen(demo, "SCROLL_LINE_001")
    demo.send_text("0i")
    demo.key("C-d")
    demo.key("C-d")
    on_screen(demo, "Selected 2 occurrences")
    demo.key("Escape")
    demo.key("Escape")
    on_screen(demo, "NORMAL")


def check_vim_hover(demo: Demo) -> None:
    demo.key("C-p")
    on_screen(demo, "Search files by name")
    demo.send_text("hover-nav.rs")
    demo.key("Enter")
    on_screen(demo, "hover_sample")
    demo.ctrl_shift("m")
    on_screen(demo, "FORGE_HOVER_START")
    demo.key("Escape")
    on_screen(demo, "Ln 1, Col 1")

    demo.send_text("gl")
    on_screen(demo, "Error: FORGE_HOVER_START")
    demo.send_text("пд")
    on_screen(demo, "Hover focused")
    demo.send_text("о")
    on_screen(demo, "Error: FORGE_HOVER_START", visible=False)
    demo.send_text("л")
    on_screen(demo, "Error: FORGE_HOVER_START")
    demo.key("PageDown")
    demo.key("PageDown")
    on_screen(demo, "FORGE_HOVER_END")

    log = demo.home / "tty.log"
    offset = log.stat().st_size
    demo.send_text("н")
    message = "\n".join(["Error: FORGE_HOVER_START", *[f"detail {i}" for i in range(39)],
                         "FORGE_HOVER_END"])
    payload = base64.b64encode(message.encode())
    wait_for(lambda: payload in log.read_bytes()[offset:], "y copies the entire hover with OSC 52")
    demo.send_text("й")
    on_screen(demo, "Hover focused", visible=False)
    on_screen(demo, "Ln 1, Col 1")

    demo.send_text("пд")
    on_screen(demo, "Error: FORGE_HOVER_START")
    demo.send_text("l")
    on_screen(demo, "Error: FORGE_HOVER_START", visible=False)
    on_screen(demo, "Ln 1, Col 2")

    demo.send_text("2G0fwgl")
    on_screen(demo, "Forge symbol documentation")
    demo.send_text("gl")
    on_screen(demo, "Hover focused")
    demo.key("Escape")
    on_screen(demo, "Forge symbol documentation", visible=False)


def check_problems(demo: Demo) -> None:
    def no_problems() -> None:
        wait_for(lambda: re.search(r"No (?:problems in|workspace report yet)", demo.capture_text()) is not None,
                 "Problems should show its empty state")
    log = demo.home / "tty.log"

    def focus_editor() -> None:
        offset = log.stat().st_size
        demo.key("Escape")
        cursor_style_after(log, offset, STEADY_BLOCK, "Normal")

    demo.ctrl_shift("m")
    no_problems()
    focus_editor()
    flag = demo.project / ".smoke-error"
    flag.touch()
    demo.key("F8")
    wait_for(lambda: has_style(demo, "А дш з", "д", 4) is True,
             "the build error should underline the reported character")
    def error_background_present() -> bool:
        backgrounds = text_backgrounds(demo, "А дш з")
        return bool(backgrounds) and backgrounds[1] != backgrounds[2] != backgrounds[3]

    wait_for(error_background_present, "the error span should also have a distinct background")
    demo.ctrl_shift("m")
    on_screen(demo, "forge-smoke diagnostic")
    on_screen(demo, "box/notes.txt:2:3: error:", visible=False)
    demo.ctrl_shift("p")
    demo.send_text("Go to Next Problem")
    on_screen(demo, "Go to Next Problem")
    demo.key("Enter")
    on_screen(demo, "Ln 2, Col 3")

    flag.unlink()
    demo.key("F8")
    wait_for(lambda: has_style(demo, "А дш з", "д", 4) is False,
             "a clean build should clear its underline")
    wait_for(lambda: not error_background_present(), "a clean build should clear the error background")
    demo.ctrl_shift("m")
    no_problems()


def check_terminal_copy(demo: Demo) -> None:
    marker = "FORGE_COPY_пример"
    demo.ctrl_shift("p")
    demo.send_text("Terminal: Focus Terminal")
    on_screen(demo, "Terminal: Focus Terminal")
    demo.key("Enter")
    demo.send_text("printf '%s%s\\n' 'FORGE_COPY_' 'пример'")
    demo.key("Enter")
    on_screen(demo, marker)
    log = demo.home / "tty.log"

    def wait_for_clipboard(offset: int) -> None:
        def sent_copy() -> bool:
            packets = re.findall(rb"\x1b\]52;c;([A-Za-z0-9+/=]+)\x07", log.read_bytes()[offset:])
            return any(base64.b64decode(packet).decode().strip() == marker for packet in packets)

        wait_for(sent_copy, "the selected terminal text should be sent to the host clipboard")

    offset = log.stat().st_size
    demo.ctrl_shift("y")
    on_screen(demo, "Copy mode:")
    demo.key("Up")
    demo.send_text("Мн")  # Shift+V / y on ЙЦУКЕН.
    wait_for_clipboard(offset)

    offset = log.stat().st_size
    row, line = next((i, line) for i, line in enumerate(demo.capture_text().splitlines())
                     if marker in line)
    start = line.index(marker) + 1
    end = start + len(marker) - 1
    demo.send_text(f"\x1b[<0;{start};{row + 1}M\x1b[<32;{end};{row + 1}M"
                   f"\x1b[<0;{end};{row + 1}m")
    demo.ctrl_shift("c")
    wait_for_clipboard(offset)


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
    demo.key("C-a")  # The upstream rename prompt preselects only the stem.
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
    demo.key("F9")
    demo.key("M-F5")
    on_screen(demo, "Debug Configuration")
    on_screen(demo, "Debug active file")
    on_screen(demo, "Other Python")
    demo.key("C-n")
    demo.send_text(f"\x1b[{ord('т')};5u")
    demo.key("C-p", "Enter")
    on_screen(demo, "smoke pip failure")
    demo.key("F5")
    wait_for((demo.home / "debugpy-launched").is_file,
             "F5 should retry importing debugpy and start the adapter")
    on_screen(demo, "Debugging Smoke Python")
    on_screen(demo, "info Started Smoke Python")
    on_screen(demo, "info Forge live debug output")
    if (demo.home / "debug-venv-created").read_text() != "created\n":
        raise RuntimeError("retry recreated the venv instead of repairing debugpy")
    (demo.home / "debugpy-finish").touch()
    on_screen(demo, "info Forge debug console")
    on_screen(demo, "DEBUG CONSOLE")
    rows = demo.capture_text().splitlines()
    console = next(i for i, row in enumerate(rows) if "DEBUG CONSOLE" in row)
    if "─" not in rows[console - 1] or not any("BREAKPOINTS" in row for row in rows[:console]):
        raise RuntimeError("the completed session needs a divider below its breakpoints")

    (demo.home / "debugpy-finish").unlink()
    demo.key("C-p")
    demo.send_text("active-debug.py")
    demo.key("Enter")
    on_screen(demo, "forge_active_file_target")
    demo.key("C-t")
    on_screen(demo, "Debug Console", visible=False)
    demo.key("M-F5")
    on_screen(demo, "Debug Configuration")
    on_screen(demo, "Smoke Python")
    demo.key("Enter")
    on_screen(demo, "info Started active-debug.py")
    demo.send_text("l")
    on_screen(demo, "Ln 1, Col 2")
    (demo.home / "debugpy-finish").touch()
    on_screen(demo, "Forge debug console")


def check_debug_tree_navigation(demo: Demo) -> None:
    wait_for(lambda: re.search(r"Program exited without hitting a breakpoint|Debug session ended",
                               demo.capture_text()) is not None, "the previous debug session should end")
    (demo.home / "debug-tree-smoke").touch()
    demo.key("F5")
    demo.ctrl_shift("d")
    on_screen(demo, "tree_payload")
    on_screen(demo, "tree_neighbor")
    neighbor_bg = text_backgrounds(demo, "tree_neighbor")
    demo.key("Tab")
    demo.send_text("jjо")
    wait_for(lambda: text_backgrounds(demo, "tree_neighbor") != neighbor_bg,
             "j and о should move the row cursor down to the next variable")
    demo.send_text("лд")
    on_screen(demo, "tree_leaf")
    demo.send_text("ljдр")  # l on the open branch and д on its leaf keep the row focus.
    on_screen(demo, "tree_leaf", visible=False)
    demo.send_text("l")
    on_screen(demo, "tree_leaf")
    demo.send_text("h")
    on_screen(demo, "tree_leaf", visible=False)

    demo.key("Tab")
    demo.send_text("hjkl ролд")
    on_screen(demo, "hjkl ролд")
    demo.key("Escape")
    on_screen(demo, "EXPLORER")
    demo.ctrl_shift("p")
    demo.send_text("Debug: Stop Debugging")
    on_screen(demo, "Debug: Stop Debugging")
    demo.key("Enter")
    on_screen(demo, "Debug session stopped")
    (demo.home / "debug-tree-smoke").unlink()


RUN_LINE = "FORGE_WRAP_START " + "x" * 43 + " FORGE_WRAP_END"


def check_run_terminal_wrap(demo: Demo) -> None:
    # A completed line from a wide split must stay readable when narrowed.
    demo._tmux("resize-window", "-t", "demo", "-x", "300")
    demo.key("C-p")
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
    demo.key("C-e")
    on_screen(demo, "EXPLORER")
    demo.ctrl_shift("d")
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


def fake_tools(home: Path) -> Path:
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
        package="$HOME/.croft/debug-venv/lib/python3.14/site-packages/debugpy"
        mkdir -p "$package"
        touch "$package/__init__.py" "$HOME/debugpy-installed" ;;
    *) exit 1 ;;
esac
""",
        "adapter-python": """#!/bin/sh
case "$1:$2" in
    -I:--version) exit 0 ;;
    -I:-c) test -f "$HOME/debugpy-installed" ;;
    -m:debugpy.adapter)
        touch "$HOME/debugpy-launched"
        if [ -f "$HOME/debug-tree-smoke" ]; then
            exec python3 "$HOME/debug-tree.py"
        fi
        event='{"seq":1,"type":"event","event":"output","body":{"category":"stdout","output":"Forge live debug output\\n"}}'
        printf 'Content-Length: %s\r\n\r\n%s' "${#event}" "$event"
        while [ ! -f "$HOME/debugpy-finish" ]; do /bin/sleep .02; done
        for event in '{"seq":2,"type":"event","event":"output","body":{"category":"stdout","output":"Forge debug console\\n"}}' '{"seq":3,"type":"event","event":"terminated"}'; do
            printf 'Content-Length: %s\\r\\n\\r\\n%s' "${#event}" "$event"
        done ;;
    *) exit 1 ;;
esac
""",
        "debug-tree.py": r"""
import itertools
import json
from pathlib import Path
import sys

seq = itertools.count(1)
stdin = sys.stdin.buffer
stdout = sys.stdout.buffer

def send(**message):
    body = json.dumps({"seq": next(seq), **message}).encode()
    stdout.write(b"Content-Length: %d\r\n\r\n" % len(body) + body)
    stdout.flush()

def variable(name, value, reference=0):
    return {"name": name, "value": value, "variablesReference": reference}

while header := stdin.readline():
    length = int(header.split(b":", 1)[1])
    while stdin.readline().strip():
        pass
    request = json.loads(stdin.read(length))
    command = request["command"]
    body = {}
    if command == "threads":
        body = {"threads": [{"id": 1, "name": "MainThread"}]}
    elif command == "stackTrace":
        body = {"stackFrames": [{"id": 1, "name": "tree_frame", "line": 1, "column": 1,
                                "source": {"path": str(Path.cwd() / "active-debug.py")}}]}
    elif command == "scopes":
        body = {"scopes": [{"name": "Locals", "variablesReference": 1, "expensive": False}]}
    elif command == "variables":
        reference = request["arguments"]["variablesReference"]
        body = {"variables": [variable("tree_payload", "dict", 2), variable("tree_neighbor", "2")]
                if reference == 1 else [variable("tree_leaf", "3")]}
    send(type="response", request_seq=request["seq"], success=True, command=command, body=body)
    if command == "initialize":
        send(type="event", event="initialized")
    elif command == "configurationDone":
        send(type="event", event="stopped", body={"reason": "breakpoint", "threadId": 1})
    elif command == "disconnect":
        send(type="event", event="terminated")
        break
""",
        "bin/lldb-dap": "#!/bin/sh\nexit 1\n",
        "bin/rustc": "#!/bin/sh\necho 'smoke rust build' >&2\nexit 1\n",
        "bin/rust-analyzer": r"""#!/usr/bin/env python3
import json
from pathlib import Path
import sys

stdin = sys.stdin.buffer
stdout = sys.stdout.buffer

def send(message):
    body = json.dumps({"jsonrpc": "2.0", **message}).encode()
    stdout.write(f"Content-Length: {len(body)}\r\n\r\n".encode() + body)
    stdout.flush()

while header := stdin.readline():
    length = int(header.split(b":", 1)[1])
    while stdin.readline().strip():
        pass
    request = json.loads(stdin.read(length))
    method = request["method"]
    params = request.get("params", {})
    uri = params.get("textDocument", {}).get("uri", "")
    if method == "textDocument/didOpen" and uri.endswith("/symbol-nav.rs"):
        (Path.home() / "symbol-lsp-open").touch()
    if method == "textDocument/didOpen" and uri.endswith("/completion.rs"):
        (Path.home() / "completion-lsp-open").touch()
    if method == "textDocument/didOpen" and uri.endswith("/hover-nav.rs"):
        message = "\n".join(["FORGE_HOVER_START", *[f"detail {i}" for i in range(39)],
                             "FORGE_HOVER_END"])
        send({"method": "textDocument/publishDiagnostics", "params": {"uri": uri,
              "diagnostics": [{"range": {"start": {"line": 0, "character": 3},
                                         "end": {"line": 0, "character": 15}},
                               "severity": 1, "message": message}]}})
    if "id" not in request:
        continue

    def location(line, col):
        pos = {"line": line, "character": col}
        return {"uri": uri, "range": {"start": pos, "end": pos}}

    result = None
    if method == "initialize":
        result = {"capabilities": {"definitionProvider": True, "referencesProvider": True,
                                   "hoverProvider": True, "textDocumentSync": 1, "codeLensProvider": {},
                                   "completionProvider": {"triggerCharacters": ["."]}}}
    if method == "textDocument/completion":
        result = [{"label": label, "kind": 6} for label in
                  ("forgeAlpha", "forgeBravo", "forgeCharlie")] if uri.endswith("/completion.rs") else []
    if method == "textDocument/codeLens":
        result = []
        if uri.endswith("/src/main.rs"):
            result = [{"range": location(0, 3)["range"], "command": {"title": title, "command": command}}
                      for title, command in (("▶\ufe0e Run", "rust-analyzer.runSingle"),
                                             ("⚙\ufe0e Debug", "rust-analyzer.debugSingle"))]
    if uri.endswith("/hover-nav.rs") and method == "textDocument/hover":
        result = {"contents": {"kind": "markdown", "value": "Forge symbol documentation"}}
    if uri.endswith("/symbol-nav.rs"):
        if method == "textDocument/definition" and params["position"]["line"] < 3:
            result = location(0, 3)
        if method == "textDocument/references":
            line = params["position"]["line"]
            if line < 3:
                result = [location(0, 3), location(1, 0), location(2, 0)]
            else:
                result = [location(1, 0)] if line == 3 else []
    send({"id": request["id"], "result": result})
""",
        ".croft/servers/go/dlv": "#!/bin/sh\nexit 1\n",
    }
    for name, text in tools.items():
        file = home / name
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(text)
        file.chmod(0o755)
    bin_dir = home / "bin"
    # Use these adapters and the fixture language server even if the host has its own.
    for name in ("bash", "cat", "cp", "env", "git", "mkdir", "python3", "sh", "tmux", "touch"):
        if program := shutil.which(name):
            (bin_dir / name).symlink_to(program)
    return bin_dir


def check_macos_wezterm_install(parent: Path, binary: Path) -> None:
    # Simulate Darwin on WSL/Linux. The package manager creates only a stub
    # executable in this test's home, and the launcher records its arguments.
    tools = parent / "mac-tools"
    tools.mkdir()
    home = parent / "Mac Home"
    home.mkdir()
    for name in ("bash", "cat", "cp", "diff", "dirname", "grep", "chmod", "install", "mkdir",
                 "mktemp", "mv", "rm", "rmdir", "ln", "readlink"):
        command = shutil.which(name)
        if command is None:
            raise RuntimeError(f"installation test needs {name}")
        (tools / name).symlink_to(command)
    (tools / "uname").write_text('#!/bin/sh\ncase "$1" in -s) echo Darwin;; *) echo arm64;; esac\n')
    (tools / "brew").write_text(
        '#!/bin/sh\n'
        'test "$*" = "install --cask wezterm" || exit 2\n'
        'printf "%s\\n" "$*" >> "$HOME/brew.log"\n'
        'dir="$HOME/Applications/WezTerm.app/Contents/MacOS"\n'
        'mkdir -p "$dir" && install -m 755 "$FORGE_FAKE_WEZTERM" "$dir/wezterm"\n'
    )
    fake = parent / "wezterm-stub"
    fake.write_text('#!/bin/sh\nprintf "%s\\n" "$@" > "$HOME/wezterm.log"\n'
                    'case "$2" in */wezterm-check.lua) test -f "$HOME/bad-shadow" || echo FORGE_MACOS_SHADOW_DISABLED >&2;; esac\n')
    for name in ("uname", "brew"):
        (tools / name).chmod(0o755)
    prefix = parent / "Mac Data"
    command_dir = parent / "Mac Bin"
    env = {**os.environ, "HOME": str(home), "CARGO_HOME": str(home / ".cargo"),
           "PATH": str(tools), "FORGE_FAKE_WEZTERM": str(fake)}
    setup = [shutil.which("bash"), str(ROOT / "install.sh"), "--binary", str(binary),
             "--prefix", str(prefix), "--command-dir", str(command_dir)]
    brew_log = home / "brew.log"
    subprocess.run([*setup, "--check"], env=env, check=True, capture_output=True)
    if brew_log.exists() or prefix.exists():
        raise RuntimeError("macOS check performed an installation")
    subprocess.run([*setup, "--yes", "--no-wezterm"], env=env, check=True, capture_output=True)
    if brew_log.exists():
        raise RuntimeError("--no-wezterm invoked Homebrew")
    for _ in range(2):
        subprocess.run([*setup, "--yes"], env=env, check=True, capture_output=True)
    if brew_log.read_text().splitlines() != ["install --cask wezterm"]:
        raise RuntimeError("macOS setup should install WezTerm once and reuse it on reinstall")
    shell_command = command_dir / "zoxide"
    if subprocess.check_output([shell_command, "--version"], env=env, text=True).strip() != "zoxide (installation test)":
        raise RuntimeError("setup did not expose the bundled zoxide to the shell")
    profile = prefix / "releases" / (prefix / "current").read_text().strip() / "forge/wezterm.lua"
    subprocess.run([command_dir / "forge-croft", "--wezterm", "--demo"],
                   env=env, check=True, capture_output=True)
    args = (home / "wezterm.log").read_text().splitlines()
    if args[:2] != ["--config-file", str(profile)] or "MACOS_FORCE_DISABLE_SHADOW" not in profile.read_text():
        raise RuntimeError("macOS launch must use the installed profile with the shadow flag")
    subprocess.run([command_dir / "forge-croft", "--shell", str(home)],
                   env=env, check=True, capture_output=True)
    if (home / "wezterm.log").read_text().splitlines() != [
        "--config-file", str(profile), "start", "--always-new-process", "--cwd", str(home)
    ]:
        raise RuntimeError("installed --shell should open the configured terminal in the requested directory")

    (home / "bad-shadow").touch()
    result = subprocess.run([*setup, "--yes"], env=env, capture_output=True, text=True)
    if result.returncode == 0 or "shadow check failed" not in result.stderr:
        raise RuntimeError("macOS setup accepted WezTerm without the required shadow setting")
    (home / "bad-shadow").unlink()
    probe = parent / "clipboard-probe"
    probe.write_text('#!/bin/sh\nprintf "%s\\n" "${CROFT_CLIPBOARD:-native}" > "$HOME/clipboard-mode"\n')
    probe.chmod(0o755)
    (tools / "uname").write_text('#!/bin/sh\ncase "$1" in -m) echo arm64;; *) echo "${FORGE_FAKE_OS:-Darwin}";; esac\n')
    launch_env = {**env, "TERM_PROGRAM": "WezTerm", "FORGE_CROFT_BINARY": str(probe),
                  "FORGE_CROFT_DATA_DIR": str(prefix)}
    launch_env.pop("CROFT_CLIPBOARD", None)
    for platform, expected in (("Darwin", "native"), ("Linux", "osc52")):
        master, slave = os.openpty()
        try:
            subprocess.run([shutil.which("bash"), str(profile.with_name("croft.sh")), str(home)],
                           env={**launch_env, "FORGE_FAKE_OS": platform},
                           stdout=slave, stderr=subprocess.PIPE, check=True, timeout=5)
        finally:
            os.close(slave)
            os.close(master)
        if (home / "clipboard-mode").read_text().strip() != expected:
            raise RuntimeError(f"WezTerm on {platform} must default to {expected} clipboard")
    shell_command.unlink()
    shell_command.write_text("external command")
    subprocess.run([*setup, "--yes"], env=env, check=True, capture_output=True)
    subprocess.run([command_dir / "forge-croft", "uninstall", "--yes"], env=env, check=True, capture_output=True)
    if shell_command.read_text() != "external command":
        raise RuntimeError("reinstall or uninstall replaced an external zoxide")


def check_dev_launch(parent: Path) -> None:
    # Stub only compilation. Exercise the normal checkout build and launch paths.
    cargo_home = parent / "dev-cargo"
    cargo = cargo_home / "bin/cargo"
    cargo.parent.mkdir(parents=True)
    cargo.write_text('#!/bin/sh\nset -eu\ntest "$1" = build\ntest ! -e "$FAIL_BUILD"\n'
                     'mkdir -p "$CARGO_TARGET_DIR/remote-fast"\n'
                     'cp "$PROBE" "$CARGO_TARGET_DIR/remote-fast/croft"\n')
    cargo.chmod(0o755)
    probe = parent / "probe"
    probe.write_text('#!/bin/sh\nif test "$1" != --version; then\n'
                     '    test "$CROFT_NO_UPDATE_CHECK" = 1 || exit 4\n'
                     '    pwd -P > "$LAUNCHED"\nfi\n')
    log = parent / "launched"
    project = parent / "dev project"
    project.mkdir()
    failed = parent / "fail-build"
    env = {**os.environ, "CARGO_HOME": str(cargo_home), "CARGO_TARGET_DIR": str(parent / "target"),
           "FORGE_CROFT_DATA_DIR": str(parent / "dev-data"), "FORGE_CROFT_BINARY": str(parent / "bin/croft"),
           "PROBE": str(probe), "LAUNCHED": str(log), "FAIL_BUILD": str(failed)}
    cmd = ["bash", ROOT / "forge/croft.sh", "--dev", project.name]
    subprocess.run(cmd, env=env, cwd=parent, check=True, capture_output=True)
    if log.read_text().strip() != str(project.resolve()):
        raise RuntimeError("checkout build did not launch the requested project")
    log.unlink()

    # Simulate the Windows host, then run its guest command with the real
    # checkout launcher. Use a distro name and project path that need quoting.
    host = cargo.parent / "wezterm.exe"
    host.write_text('#!/bin/sh\nset -eu\nprintf "%s\\n" "$@" > "$HOST_ARGS"\n'
                    'if [ "$9" = --cd ]; then exit 0; fi\n'
                    'shift 9\nexec "$@"\n')
    host.chmod(0o755)
    for tool, body in (("uname", "echo Linux"), ("wslpath", 'test "$1" = -w && printf "win:%s\\n" "$2"')):
        stub = cargo.parent / tool
        stub.write_text(f"#!/bin/sh\n{body}\n")
        stub.chmod(0o755)
    host_args = parent / "wezterm-args"
    wsl_env = {**env, "WSL_DISTRO_NAME": "Forge Test", "HOST_ARGS": str(host_args)}
    for flags in (["--dev", "--wezterm"], ["--wezterm"]):
        subprocess.run(["bash", ROOT / "forge/croft.sh", *flags, project.name],
                       env=wsl_env, cwd=parent, check=True, capture_output=True, timeout=10)
        args = host_args.read_text().splitlines()
        if args[:10] != ["--config-file", f"win:{ROOT}/forge/wezterm.lua", "start", "--always-new-process",
                         "--", "wsl.exe", "--distribution", "Forge Test", "--exec", "env"]:
            raise RuntimeError("WSL must open the Forge profile on Windows and reuse the current distro")
        if "TERM_PROGRAM=WezTerm" not in args or log.read_text().strip() != str(project.resolve()):
            raise RuntimeError("the WSL guest must enable Forge shortcuts and open the requested project")
        log.unlink()
    portable = Path(env["FORGE_CROFT_DATA_DIR"]) / "wezterm"
    portable.mkdir(parents=True)
    (portable / "forge-archive.sha256").touch()
    shutil.copy2(host, portable / host.name)
    host.unlink()  # The shell must use the portable build without a WezTerm on PATH.
    for args, cwd in (([], project), ([project.name], parent)):
        subprocess.run(["bash", ROOT / "forge/croft.sh", "--shell", *args],
                       env={**wsl_env, "FORGE_CROFT_BINARY": str(parent / "unbuilt")},
                       cwd=cwd, check=True, capture_output=True, timeout=10)
        if host_args.read_text().splitlines() != [
            "--config-file", f"win:{ROOT}/forge/wezterm.lua", "start", "--always-new-process",
            "--", "wsl.exe", "--distribution", "Forge Test", "--cd", str(project.resolve())
        ] or log.exists():
            raise RuntimeError("--shell should launch a regular WSL shell without starting Croft")
    failed.touch()
    if not subprocess.run(cmd, env=env, cwd=parent, capture_output=True).returncode or log.exists():
        raise RuntimeError("checkout launched an old binary after a build failure")


def install_test_binaries(directory: Path, binary: Path) -> Path:
    directory.mkdir()
    croft = directory / "croft"
    shutil.copy2(binary, croft)
    zoxide = directory / "zoxide"
    zoxide.write_text('#!/bin/sh\ncase "$1" in --version) echo "zoxide (installation test)";; *) exit 1;; esac\n')
    zoxide.chmod(0o755)
    (directory / "LICENSE-zoxide").write_text("test fixture\n")
    return croft


def check_installation(binary: Path, *, with_terminal: bool) -> None:
    toolchain = ROOT / "rust-toolchain.toml"
    if not re.search(r'^profile\s*=\s*"minimal"\s*$', toolchain.read_text(), re.MULTILINE):
        raise RuntimeError("the project must override rustup profiles that request unavailable components")
    with tempfile.TemporaryDirectory(prefix="forge-install-", dir="/tmp") as temporary:
        parent = Path(temporary)
        binary = install_test_binaries(parent / "compiled tools", binary)
        check_dev_launch(parent)
        if sys.platform == "linux":
            check_macos_wezterm_install(parent, binary)
        prefix = parent / "Forge Data"
        command_dir = parent / "command bin"
        installer = ["bash", str(ROOT / "install.sh"), "--prefix", str(prefix),
                     "--command-dir", str(command_dir), "--no-wezterm"]

        def install(candidate: Path, option: str, *, expect_success: bool = True) -> None:
            result = subprocess.run([*installer, "--binary", str(candidate), option],
                                    capture_output=True, text=True, timeout=20)
            if (result.returncode == 0) != expect_success:
                raise RuntimeError(result.stdout + result.stderr)

        install(binary, "--check")
        if prefix.exists() or command_dir.exists():
            raise RuntimeError("the installer check changed the installation directories")

        install(binary, "--yes")
        if (prefix / "demo/rust-toolchain.toml").read_bytes() != toolchain.read_bytes():
            raise RuntimeError("the installed demo must use the project's pinned toolchain and profile")
        launcher = command_dir / "forge-croft"
        version = subprocess.check_output([binary, "--version"])
        if subprocess.check_output([launcher, "--version"]) != version:
            raise RuntimeError("the installed command did not launch the packaged binary")

        def doctor(status: int, expected: str, *projects: Path) -> None:
            result = subprocess.run([launcher, "doctor", *projects], capture_output=True, text=True, timeout=20)
            output = result.stdout + result.stderr
            if result.returncode != status or expected not in output:
                raise RuntimeError(f"expected doctor status {status} and {expected!r}\n{output}")

        doctor(0, "[OK]   Core installation is ready.")
        current = prefix / "current"
        if sys.platform == "linux":
            # A direct guest launch must distinguish a Windows executable on
            # PATH from a native WezTerm and from a validated Windows profile.
            guest_path = parent / "WSL tools"
            guest_path.mkdir()
            for tool in ("bash", "uname"):
                (guest_path / tool).symlink_to(shutil.which(tool))
            env = {**os.environ, "PATH": str(guest_path), "CARGO_HOME": str(parent / "empty-cargo"),
                   "WSL_DISTRO_NAME": "Ubuntu"}
            env.pop("FORGE_CROFT_WINDOWS_HOST", None)
            for visible in (False, True):
                if visible:
                    (guest_path / "wezterm.exe").symlink_to(shutil.which("false"))
                output = subprocess.check_output([launcher, "doctor", "."], env=env, text=True)
                if ("forge-croft.cmd doctor . in PowerShell" not in output
                        or "WezTerm was not found" in output
                        or ("Windows WezTerm executable visible from WSL" in output) != visible
                        or "zoxide (installation test)" not in output):
                    raise RuntimeError(output)
        release = current.read_text()
        config_file = prefix / "config/croft/config.json"
        settings = json.loads(config_file.read_text())
        config_file.write_text(json.dumps({**settings, "vim_mode": False}))
        doctor(1, "vim_mode = false (user)")
        config_file.write_text(json.dumps(settings))
        local = config_file.with_name("config.local.json")
        local.write_text('{"disabled_extensions":["vim"]}')
        doctor(1, "Vim extension is disabled")
        local.write_text('{"vim_mode":false}')
        doctor(1, "vim_mode = false (user-local)")
        local.unlink()
        named = config_file.parent / "profiles" / "Test"
        named.mkdir(parents=True)
        shutil.copyfile(config_file.with_name("keybindings.json"), named / "keybindings.json")
        (named / "config.json").write_text('{"vim_mode":false}')
        project = parent / "named project"
        (project / ".croft").mkdir(parents=True)
        (project / ".croft/profile").write_text("Test\n")
        doctor(1, f"profile Test ({named.resolve()})", project)
        doctor(0, "vim_mode = true (user)", prefix / "demo")
        local.write_text('{"vim_command_keys":{"о":"k"}}')
        doctor(0, "[WARN] Vim command о maps to")
        local.unlink()
        if sys.platform == "darwin" and (shutil.which("wezterm") or any(
            (base / "WezTerm.app/Contents/MacOS/wezterm").is_file()
            for base in (Path("/Applications"), Path.home() / "Applications")
        )):
            profile = prefix / "releases" / release.strip() / "forge/wezterm.lua"
            original = profile.read_bytes()
            profile.write_bytes(original.replace(b"MACOS_FORCE_DISABLE_SHADOW", b"MACOS_FORCE_ENABLE_SHADOW"))
            doctor(1, "shadow check failed")
            profile.write_bytes(original)
            doctor(0, "macOS WezTerm window shadow disabled")
        config_file.write_text("{bad configuration\n")
        doctor(1, "[FAIL] Preferences")
        settings["auto_save"] = False
        # The editor accepts JSONC comments and trailing commas.
        custom_config = "// Local settings\n" + json.dumps(settings)[:-1] + ",\n}\n"
        config_file.write_text(custom_config)
        doctor(0, "[OK]   Preferences")
        keybindings = prefix / "config/croft/keybindings.json"
        original_bindings = keybindings.read_text()
        keybindings.write_text('[{"key":"f8"}]\n')
        doctor(1, "[FAIL] Keybindings")
        keybindings.write_text('[{"key":"f8","command":"unknown_forge_command"}]\n')
        doctor(0, "unknown command id")
        keybindings.write_text(original_bindings)
        current.write_text("broken release\n")
        doctor(1, "Missing or invalid release pointer")
        if current.read_text() != "broken release\n":
            raise RuntimeError("doctor changed the release pointer")
        current.write_text(release)

        demo_file = prefix / "demo/src/main.rs"
        demo_file.write_text("fn main() { println!(\"Local demo edit\"); }\n")

        # Run the published one-liner's stdin entry point with the real release
        # packager. Only the download transport is substituted.
        arch = {"arm64": "aarch64", "amd64": "x86_64"}.get(os.uname().machine, os.uname().machine)
        target = arch + ("-apple-darwin" if sys.platform == "darwin" else "-unknown-linux-musl")
        assets = parent / "assets"
        subprocess.run([sys.executable, ROOT / "forge/package_release.py", target, binary, assets], check=True)
        archive = assets / f"forge-croft-{target}.tar.gz"
        with tarfile.open(archive) as package:
            if "croft" not in package.getnames() or "src" in package.getnames() or "Cargo.toml" in package.getnames():
                raise RuntimeError("release package must contain a prebuilt executable and runtime assets")
        mock_bin = parent / "download-tools"
        mock_bin.mkdir()
        downloader = mock_bin / "curl"
        downloader.write_text(
            '#!/bin/sh\nfor url do case "$url" in https:*) break;; esac; done\n'
            'case "$url" in "https://github.com/cascad/forge-croft/releases/$CHANNEL/$ASSET"'
            '|"https://github.com/cascad/forge-croft/releases/$CHANNEL/$ASSET.sha256") ;; *) exit 2;; esac\n'
            'for output do :; done\ncp "$ASSETS/${url##*/}" "$output"\n'
        )
        downloader.chmod(0o755)
        for name in ("cargo", "rustup", "cc", "pkg-config"):
            stub = mock_bin / name
            stub.write_text('#!/bin/sh\ntouch "$BUILD_ATTEMPT"\nexit 1\n')
            stub.chmod(0o755)
        attempted = parent / "unexpected-build"
        env = {**os.environ, "PATH": f"{mock_bin}:{os.environ['PATH']}", "CARGO_HOME": str(parent / "empty-cargo"),
               "ASSETS": str(assets), "ASSET": archive.name, "BUILD_ATTEMPT": str(attempted)}
        script = (ROOT / "install.sh").read_text()

        uname = mock_bin / "uname"
        uname.write_text('#!/bin/sh\ncase "$1" in -s) echo "$TEST_OS";; -m) echo "$TEST_ARCH";; esac\n')
        uname.chmod(0o755)
        for system, machine, expected in (("Darwin", "arm64", "aarch64-apple-darwin"),
                                          ("Darwin", "x86_64", "x86_64-apple-darwin"),
                                          ("Linux", "aarch64", "aarch64-unknown-linux-musl"),
                                          ("Linux", "x86_64", "x86_64-unknown-linux-musl")):
            plan = subprocess.check_output(["bash", "-s", "--", "--check", "--no-wezterm"], input=script,
                                           env={**env, "TEST_OS": system, "TEST_ARCH": machine}, text=True)
            if f"/latest/download/forge-croft-{expected}.tar.gz" not in plan:
                raise RuntimeError(f"wrong release asset for {system} {machine}: {plan}")
        uname.unlink()

        def run_download(options: list[str], *extra: str, channel: str = "latest/download",
                         error: str = "") -> None:
            result = subprocess.run(["bash", "-s", "--", *options, "--yes", *extra], input=script,
                                    env={**env, "CHANNEL": channel}, cwd=parent, capture_output=True,
                                    text=True, timeout=60)
            if (result.returncode != 0) != bool(error) or error not in result.stderr or attempted.exists():
                raise RuntimeError(result.stdout + result.stderr)

        clean = parent / "download-install"
        clean_cmd = parent / "download-bin"
        run_download(["--prefix", str(clean), "--command-dir", str(clean_cmd), "--no-wezterm"])
        if subprocess.check_output([clean_cmd / "forge-croft", "--version"]) != version:
            raise RuntimeError("release install did not launch the downloaded executable")
        subprocess.run([clean_cmd / "forge-croft", "uninstall", "--yes"], check=True, capture_output=True)
        run_download(installer[2:], "--ref", "forge-v1-test", channel="download/forge-v1-test")
        with archive.open("ab") as stream:
            stream.write(b"corrupt")
        run_download(installer[2:], error="Checksum mismatch")
        archive.unlink()
        run_download(installer[2:], error="No downloadable Forge binary")
        if current.read_text() != release or len(list((prefix / "releases").iterdir())) != 1:
            raise RuntimeError("reinstalling the same bundle created a new release")
        if config_file.read_text() != custom_config or "Local demo edit" not in demo_file.read_text():
            raise RuntimeError("reinstall overwrote user settings or the demo")

        broken = parent / "broken"
        broken.write_text("#!/bin/sh\nexit 7\n")
        broken.chmod(0o755)
        install(broken, "--yes", expect_success=False)
        if current.read_text() != release or subprocess.check_output([launcher, "--version"]) != version:
            raise RuntimeError("a failed update replaced the active install")

        doctor(0, "[OK]   Core installation is ready.")
        tool = (prefix / "releases" / release.strip() / ".forge/bin/zoxide").resolve()
        doctor(0, f"[OK]   zoxide {tool}")
        probe = parent / "project-jump-probe"
        probe.write_text('#!/bin/sh\ncommand -v zoxide && zoxide --version\n')
        probe.chmod(0o755)
        resolved = subprocess.check_output([launcher, project], env={**os.environ, "FORGE_CROFT_BINARY": str(probe)},
                                           text=True).splitlines()
        if resolved != [str(tool), "zoxide (installation test)"]:
            raise RuntimeError(f"the installed IDE resolved a different zoxide: {resolved}")
        tool.unlink()
        doctor(1, "Missing or unusable bundled zoxide")
        # A partial bundle must not replace the active release.
        original_tool = binary.with_name("zoxide").read_bytes()
        binary.with_name("zoxide").write_text("#!/bin/sh\nexit 1\n")
        install(binary, "--yes", expect_success=False)
        if current.read_text() != release:
            raise RuntimeError("an unusable zoxide was activated")
        binary.with_name("zoxide").write_bytes(original_tool)
        install(binary, "--yes")
        doctor(0, "zoxide (installation test)")
        # A purge owns this installation, including the edited demo, old
        # releases and its build cache. Other projects and commands survive.
        sibling = command_dir / "another-command"
        sibling.write_text("keep")
        for path in ("build-cache/artifact", "state/croft/history", "cache/croft/data", "cache/uv/test-entry"):
            target = prefix / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.touch()
        other = parent / "other-install"
        other.mkdir()
        wrong = subprocess.run([*installer, "--uninstall", "--yes", "--prefix", other],
                               capture_output=True, text=True)
        if not wrong.returncode or not launcher.exists() or not config_file.exists():
            raise RuntimeError("uninstall accepted a launcher belonging to another prefix")
        (prefix / ".install-lock").mkdir()
        locked = subprocess.run([launcher, "uninstall", "--yes"], capture_output=True)
        if locked.returncode == 0 or not config_file.exists():
            raise RuntimeError("uninstall ignored a concurrent installer")
        (prefix / ".install-lock").rmdir()
        subprocess.run([launcher, "uninstall", "--yes"], check=True, capture_output=True)
        if prefix.exists() or launcher.exists() or sibling.read_text() != "keep" or not project.is_dir():
            raise RuntimeError("purge did not remove exactly the Forge installation")
        subprocess.run([*installer, "--uninstall", "--yes"], check=True, capture_output=True)
        install(binary, "--yes")
        doctor(0, "vim_mode = true (user)")
        if named.exists() or "Local demo edit" in demo_file.read_text() or not json.loads(config_file.read_text())["auto_save"]:
            raise RuntimeError("a clean reinstall reused old settings or demo")
        if not with_terminal:
            return
        with Demo(launcher, files={"installed.txt": "FORGE_INSTALLED_PROJECT\nsecond\nthird\n"}) as demo:
            demo.start(settle=0)
            on_screen(demo, "Go to File")
            demo.key("C-p")
            on_screen(demo, "Search files by name")
            demo.send_text("installed.txt")
            demo.key("Enter")
            on_screen(demo, "FORGE_INSTALLED_PROJECT")
            on_screen(demo, "NORMAL")
            demo.send_text("jо")
            on_screen(demo, "Ln 3, Col 1")
            demo.send_text("ш")
            on_screen(demo, "INSERT")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", nargs="?", type=Path, default=ROOT / ".forge/bin/croft")
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--install-only", action="store_true",
                       help="test installation and doctor without requiring tmux")
    group.add_argument("--wezterm-only", action="store_true",
                       help="check the displayed editor grid in an isolated WezTerm mux")
    options = parser.parse_args()
    binary = options.binary.resolve()
    if not binary.is_file() or not os.access(binary, os.X_OK):
        parser.error(f"executable not found: {binary}. Build Forge Croft first")
    if not options.install_only:
        import wezterm_e2e
        if wezterm_e2e.available():
            try:
                steps = wezterm_e2e.run(binary, fake_tools)
            except (RuntimeError, OSError, subprocess.SubprocessError) as error:
                print(f"FAIL WezTerm visual regression. {error}", file=sys.stderr)
                return 1
            print(f"OK   WezTerm editor grid, Vim edits and completion navigation ({steps} steps)", flush=True)
            if options.wezterm_only:
                return 0
        elif options.wezterm_only:
            parser.error("WezTerm CLI and wezterm-mux-server are required")
        else:
            print("SKIP WezTerm editor grid (WezTerm CLI or mux server missing)", flush=True)
    if not options.install_only and not shutil.which("tmux"):
        parser.error("tmux is required (sudo apt install tmux in Ubuntu)")

    os.environ["CROFT_DEMO_TERMINAL"] = "xterm"
    os.environ["CROFT_CLIPBOARD"] = "osc52"
    os.environ["SHELL"] = "/bin/bash"
    if sys.platform == "linux":
        os.environ["LC_ALL"] = "C.UTF-8"
    for name in ("TERM_PROGRAM", "TERM_PROGRAM_VERSION", "CROFT_FOCUS", "CROFT_SESSION_PERSISTENT"):
        os.environ.pop(name, None)

    started = time.monotonic()
    try:
        check_installation(binary, with_terminal=not options.install_only)
    except (RuntimeError, OSError, subprocess.SubprocessError) as error:
        print(f"FAIL Installer and installed command. {error}", file=sys.stderr)
        return 1
    print("OK   Installer, doctor, installed command, rejected update, uninstall and clean reinstall", flush=True)
    if options.install_only:
        print(f"Forge installation tests passed in {time.monotonic() - started:.1f}s")
        return 0
    config = json.loads((PROFILE / "config.json").read_text(encoding="utf-8"))
    files = {
        "box/notes.txt": "alpha beta\nА ж з\n",
        "box/sibling.txt": "sibling\n",
        "root.txt": "root\n",
        "cut-paste.txt": "FORGE_DD_строка\nFORGE_DD_KEEP\n",
        "autosave.txt": "FORGE_AUTOSAVE\n",
        "quit-save.txt": "FORGE_QUIT\n",
        "nav-origin.txt": "FORGE_NAV_ORIGIN\n",
        "nav-target.txt": "FORGE_NAV_TARGET\n",
        "symbol-nav.rs": ("fn forge_symbol() {} // FORGE_SYMBOL_NAV\n"
                          "forge_symbol();\nforge_symbol();\nunknown();\nunreferenced();\n"),
        "half-page.txt": "".join(f"repeat SCROLL_LINE_{i:03}\n" for i in range(1, 101)),
        "hover-nav.rs": "fn hover_sample() {}\nfn without_diagnostic() {}\n",
        "vim-objects.txt": "\n".join(OBJECT_LINES) + "\n",
        "run-source.rs": "fn main() { let forge_debug_rust_source = 42; }\n",
        "smoke_debug.py": "smoke_value = 1\nprint(smoke_value)\n",
        "active-debug.py": "forge_active_file_target = 1\n",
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
        ("Visual selection and cursor include both endpoints", check_visual_selection),
        ("Editor and panel tabs, shell Tab forwarding and F8 build task", check_tabs_terminal_and_task),
        ("Terminal keyboard and mouse copy send OSC 52", check_terminal_copy),
        ("Problems shortcut and inline build diagnostics", check_problems),
        ("Explorer file commands on QWERTY and ЙЦУКЕН", check_explorer_file_commands),
        ("Executable Rust source reaches the debugger build", check_rust_source_debug_target),
        ("Debug picker, Python installation retry and automatic Debug Console", check_debugger_setup),
        ("Run and Debug tree navigation on QWERTY and ЙЦУКЕН", check_debug_tree_navigation),
        ("Run and Debug shortcut, focus and split terminal wrapping", check_run_terminal_wrap),
        ("Vim text objects, nested selections and substitute", check_vim_text_objects),
        ("Vim dd and p use the terminal clipboard without Linux helpers", check_vim_clipboard),
        ("Auto Save writes edits after a pause", check_auto_save),
        ("Alt/Cmd brackets navigate back and forward on EN and RU layouts", check_navigation_history),
        ("Alt+J jumps to a definition or offers references", check_symbol_navigation),
        ("Vim Ctrl+D and Ctrl+U scroll the editor by half a screen", check_vim_half_page),
        ("Vim gl shows line diagnostics and focuses their scrollable hover", check_vim_hover),
        ("Save All and Quit writes edits made before Auto Save", check_save_on_quit),
    )
    with Demo(binary, cols=132, rows=45, user_config=config, files=files) as demo:
        (demo.project / "run-source.rs").chmod(0o755)
        shutil.copyfile(PROFILE / "keybindings.json", demo.home / ".config/croft/keybindings.json")
        (demo.home / ".hushlogin").touch()
        fake_bin = fake_tools(demo.home)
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
    print(f"{len(checks) + 1} smoke scenarios passed in {time.monotonic() - started:.1f}s")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
