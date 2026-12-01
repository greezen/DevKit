"""Exercise the packaged application against a separate GTK editor in CI's Xvfb session."""
import json
import os
from contextlib import ExitStack
from pathlib import Path
import subprocess
import sys
import tempfile
import time


def editor(title, output):
    import gi
    gi.require_version("Gtk", "3.0")
    from gi.repository import Gtk

    window = Gtk.Window(title=title)
    view = Gtk.TextView()
    window.add(view)
    buffer = view.get_buffer()

    def record(buffer):
        output.write_text(buffer.get_text(*buffer.get_bounds(), True), encoding="utf-8")

    buffer.connect("changed", record)
    record(buffer)
    window.connect("destroy", Gtk.main_quit)
    window.show_all()
    view.grab_focus()
    Gtk.main()


def check(binary, directory):
    env = dict(os.environ, HOME=str(directory), GDK_BACKEND="x11", XDG_SESSION_TYPE="x11",
               LIBGL_ALWAYS_SOFTWARE="1", WEBKIT_DISABLE_COMPOSITING_MODE="1")
    env.pop("WAYLAND_DISPLAY", None)
    for name in ["CONFIG_HOME", "DATA_HOME", "CACHE_HOME", "STATE_HOME", "RUNTIME_DIR"]:
        folder = directory / name.lower()
        folder.mkdir(mode=0o700)
        env["XDG_" + name] = str(folder)
    config = Path(env["XDG_CONFIG_HOME"]) / "app.devkit.toolbox"
    config.mkdir()

    def rule(trigger, body, kind="text", enabled=True):
        return dict(id=trigger[1:], name=trigger, trigger=trigger, body=body, kind=kind, enabled=enabled)

    started = directory / "started"
    finished = directory / "finished"
    resume = directory / "resume"
    slow = (f"from pathlib import Path\nimport time\nPath({str(started)!r}).touch()\n"
            f"gate = Path({str(resume)!r})\nwhile not gate.exists(): time.sleep(0.01)\ngate.unlink()\n"
            f"print('late', end='', flush=True)\nPath({str(finished)!r}).touch()")
    rules = [rule(":sig", "你好\n:sig"), rule(":calc", "print(6 * 7, end='')", "python"),
             rule(":php", "<?php echo '结果 ', 6 * 7;", "php"),
             rule(":off", "disabled", enabled=False), rule(":slow", slow, "python")]
    (config / "snippets.json").write_text(json.dumps(rules))
    (config / "expansion-enabled").write_text("1")
    contents = directory / "contents"

    def xdo(*args):
        return subprocess.check_output(["xdotool", *args], env=env, timeout=40, text=True).strip()

    def type_text(value):
        xdo("type", "--clearmodifiers", "--delay", "35", value)

    def await_text(expected):
        deadline = time.monotonic() + 7
        while time.monotonic() < deadline:
            if contents.read_text() == expected:
                return
            time.sleep(0.03)
        raise AssertionError(f"Expected {expected!r}, got {contents.read_text()!r}")

    def wait_for_marker(marker):
        deadline = time.monotonic() + 4
        while time.monotonic() < deadline:
            if marker.exists():
                marker.unlink()
                return
            time.sleep(0.01)
        raise AssertionError(f"Missing script marker {marker.name!r}")

    def check_cancelled(expected):
        resume.touch()
        wait_for_marker(finished)
        deadline = time.monotonic() + 1
        while time.monotonic() < deadline:
            actual = contents.read_text()
            if actual != expected:
                raise AssertionError(f"Cancelled expansion changed the editor: {actual!r}")
            time.sleep(0.03)

    def stop(process):
        process.terminate()
        try:
            process.wait(timeout=3)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()

    with ExitStack() as children:
        app = subprocess.Popen([binary], env=env)
        children.callback(stop, app)
        app_window = xdo("search", "--sync", "--onlyvisible", "--name", "^DevKit$").splitlines()[-1]
        # Opening the toolbox twice must leave only one global expansion service.
        duplicate = subprocess.Popen([binary], env=env)
        children.callback(stop, duplicate)
        assert duplicate.wait(timeout=15) == 0
        fixture = subprocess.Popen([sys.executable, __file__, "--editor", "Snippet fixture", contents], env=env)
        children.callback(stop, fixture)
        win = xdo("search", "--sync", "--onlyvisible", "--name", "^Snippet fixture$").splitlines()[-1]
        xdo("windowfocus", "--sync", win)

        type_text("before :sig")
        result = "before 你好\n:sig"
        await_text(result)
        type_text(" :calc")
        result += " 42"
        await_text(result)
        type_text(" :php")
        result += " 结果 42"
        await_text(result)
        type_text(" :slow")
        wait_for_marker(started)
        resume.touch()
        wait_for_marker(finished)
        result += " late"
        await_text(result)
        type_text(" :off :slow")
        wait_for_marker(started)
        type_text("X")
        result += " :off :slowX"
        check_cancelled(result)
        type_text(" :slow")
        wait_for_marker(started)
        xdo("windowfocus", "--sync", app_window)
        xdo("windowfocus", "--sync", win)
        check_cancelled(result + " :slow")
        type_text(" :calc")
        await_text(result + " :slow 42")
        assert app.poll() is None
    print("Verified multiline text, non-recursive expansion, Python and PHP scripts, a disabled rule and cancellation on typing/focus.")


if __name__ == "__main__":
    if sys.argv[1] == "--editor":
        editor(sys.argv[2], Path(sys.argv[3]))
    else:
        with tempfile.TemporaryDirectory(prefix="devkit-x11-") as temp:
            check(Path(sys.argv[1]).resolve(), Path(temp))
