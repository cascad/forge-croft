"""Exercise Croft through a private WezTerm mux, including Windows ConPTY on WSL."""

from __future__ import annotations

from contextlib import contextmanager, suppress
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parent.parent
DISTRO = os.environ.get("WSL_DISTRO_NAME")
SUFFIX = ".exe" if DISTRO else ""
CLI = "wezterm" + SUFFIX
SERVER = "wezterm-mux-server" + SUFFIX
DEMO = """fn main() {
    let count = 1;
    let label = "demo";
    println!("alpha");
    println!("bravo");
    println!("gamma");
    some_call();
    keep_here();
}
"""


def available() -> bool:
    return bool(shutil.which(CLI) and shutil.which(SERVER))


def host_path(path: Path) -> str:
    if DISTRO:
        return subprocess.check_output(["wslpath", "-w", path], text=True).strip()
    return str(path)


@contextmanager
def private_mux(project: Path, guest: list[str]):
    # Neither the GUI nor the user's panes should see test keystrokes or yanks.
    # Use a unique socket, disable auto-start, and verify the random project title
    # before sending anything, including cleanup commands.
    with tempfile.TemporaryDirectory(prefix="mux-") as tmp:
        socket = host_path(Path(tmp) / "sock")
        config = Path(tmp) / "test.lua"
        profile = host_path(ROOT / "forge/wezterm.lua")
        config.write_text(
            f"local c = dofile({json.dumps(profile, ensure_ascii=False)})\n"
            'c.initial_cols=140\nc.initial_rows=36\nc.exit_behavior="Close"\n'
            'c.unix_domains={{name="forge-grid",socket_path=' + json.dumps(socket, ensure_ascii=False)
            + '}}\nreturn c\n', encoding="utf-8")
        env = {**os.environ, "WEZTERM_UNIX_SOCKET": socket}
        env.pop("WEZTERM_PANE", None)
        if DISTRO:
            env["WSLENV"] = "WEZTERM_UNIX_SOCKET/w"
            guest = ["wsl.exe", "--distribution", DISTRO, "--cd", str(project), "--exec", *guest]
        conf = ["--config-file", host_path(config)]

        def cli(*args: str) -> str:
            return subprocess.check_output([CLI, *conf, "cli", "--no-auto-start", "--prefer-mux", *args],
                                           stderr=subprocess.PIPE, timeout=5, env=env).decode()

        server = subprocess.Popen([SERVER, *conf, "--", *guest], env=env, cwd=ROOT if DISTRO else project,
                                  stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        pane = None
        try:
            deadline = time.monotonic() + 12
            while time.monotonic() < deadline:
                if server.poll() is not None:
                    raise RuntimeError(f"WezTerm mux exited early: {server.stderr.read().decode()[:500]}")
                time.sleep(0.08)
                try:
                    panes = json.loads(cli("list", "--format", "json"))
                except subprocess.CalledProcessError:
                    continue  # socket not ready
                if len(panes) == 1 and project.name in panes[0]["title"]:
                    pane = str(panes[0]["pane_id"])
                    break
            if pane is None:
                raise RuntimeError("WezTerm did not open the isolated demo")
            yield cli, pane
        finally:
            if pane is not None:
                with suppress(subprocess.SubprocessError):
                    cli("kill-pane", "--pane-id", pane)
            if server.poll() is None:
                server.terminate()
            server.wait(timeout=5)
            server.stderr.close()


def check_grid(cli, pane: str, document: Path) -> int:
    expected = DEMO.splitlines()
    origin = None
    steps = 0

    def step(keys: str, row: int, col: int, *, mode="NORMAL", saved=False) -> None:
        nonlocal origin, steps
        if keys:
            cli("send-text", "--pane-id", pane, "--no-paste", "--", keys)
        deadline = time.monotonic() + 5
        problem = "no editor frame"
        while time.monotonic() < deadline:
            lines = cli("get-text", "--pane-id", pane).splitlines()
            try:
                y = next(i for i, line in enumerate(lines) if "fn main() {" in line)
                x = lines[y].index("fn main() {")
                if origin is None:
                    origin = x, y, lines[0].index("▕")
                left, top, divider = origin
                if (x, y) != (left, top):
                    raise ValueError(f"editor origin {(x, y)} instead of {(left, top)}")
                if "Run" not in lines[y] or "Debug" not in lines[y]:
                    raise ValueError("rust-analyzer CodeLens is missing")
                for n, text in enumerate(expected, 1):
                    line = lines[y + n - 1]
                    if line[divider] != "▕" or line[x-3:x] != f"{n}  ":
                        raise ValueError(f"row {n} gutter moved, expected divider at {divider}: {line[:x+10]!r}")
                    actual = line[x:].rstrip()
                    if actual.startswith("│"):
                        actual = " " + actual[1:]  # indent guide on the first space
                    if n == 1:
                        actual = actual.split("▶")[0].rstrip()
                    if actual != text:
                        raise ValueError(f"row {n}: expected {text!r}, got {actual!r}")
                if mode not in lines[-1] or (not saved and f"Ln {row}, Col {col} " not in lines[-1]):
                    raise ValueError(f"expected {mode} at {row}:{col}, got {lines[-1].strip()!r}")
                state = json.loads(cli("list", "--format", "json"))[0]
                caret = state["cursor_x"], state["cursor_y"]
                if caret != (x + col - 1, y + row - 1):
                    raise ValueError(f"terminal cursor {caret} disagrees with {row}:{col}")
                if mode == "VISUAL":
                    styled = cli("get-text", "--pane-id", pane, "--escapes").splitlines()[y + row - 1]
                    # The background must cover all four letters including the
                    # cursor's letter, and stop before the underscore.
                    if not re.search(r"\x1b\[48[:;][0-9:;]+msome\x1b\[(?:48[:;][0-9:;]+|49)m_", styled):
                        raise ValueError("selection background does not span exactly 'some'")
                if saved and document.read_bytes() != ("\n".join(expected) + "\n").encode():
                    raise ValueError("saved bytes differ from the expected editor text")
                steps += 1
                return
            except (StopIteration, IndexError, ValueError) as error:
                problem = str(error) or "missing editor rows"
                time.sleep(0.05)
        raise RuntimeError(f"after {keys!r} at step {steps + 1}: {problem}")

    step("", 1, 1, saved=True)
    for row in range(2, 8):
        step("j", row, 1)
    step("k", 6, 1)
    step("j", 7, 1)
    step("$", 7, 17)
    step("0", 7, 1)
    step("^", 7, 5)
    step("vlll", 7, 8, mode="VISUAL")
    step("y", 7, 5, saved=True)
    step("$", 7, 17)
    expected[6] += "some"
    step("p", 7, 21)
    step(":w\r", 7, 21, saved=True)
    expected[6] = DEMO.splitlines()[6]
    step("u", 7, 17)
    step("0lli", 7, 3, mode="INSERT")
    expected[6] = "  ao  some_call();"
    step("ao", 7, 5, mode="INSERT")
    step("\x1b", 7, 4)
    step(":w\r", 7, 4, saved=True)
    step("j", 8, 4)
    step("k", 7, 4)
    expected[6] = DEMO.splitlines()[6]
    step("u", 7, 3)
    step(":w\r", 7, 3, saved=True)
    step("gg", 1, 1, saved=True)
    return steps


def run(binary: Path, fake_tools) -> int:
    with tempfile.TemporaryDirectory(prefix="grid-") as tmp:
        home = Path(tmp)
        project = home / home.name
        document = project / "src/main.rs"
        document.parent.mkdir(parents=True)
        document.write_text(DEMO, encoding="utf-8")
        (project / "Cargo.toml").write_text('[package]\nname = "grid"\nversion = "0.1.0"\n')
        config = home / "config/croft"
        config.mkdir(parents=True)
        profile = ROOT / "forge/profile"
        shutil.copy(profile / "keybindings.json", config)
        prefs = json.loads((profile / "config.json").read_text(encoding="utf-8"))
        prefs["theme"] = "loch"
        (config / "config.json").write_text(json.dumps(prefs))
        guest = ["env", "-i", f"HOME={home}", f"PATH={fake_tools(home)}", "SHELL=/bin/bash",
                 "TERM_PROGRAM=WezTerm", "TERM=xterm-256color", "COLORTERM=truecolor", "LANG=en_US.UTF-8",
                 "CROFT_CLIPBOARD=osc52", "CROFT_NO_UPDATE_CHECK=1", f"XDG_CONFIG_HOME={config.parent}"]
        if DISTRO:
            guest.extend([f"WSL_DISTRO_NAME={DISTRO}", "LC_ALL=C.UTF-8"])
        with private_mux(project, [*guest, str(binary), ".", "--open-file", "src/main.rs"]) as (cli, pane):
            return check_grid(cli, pane, document)
