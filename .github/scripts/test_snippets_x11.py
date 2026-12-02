"""Exercise the packaged application against GTK and WebKitGTK editors in CI's Xvfb session."""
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


def web_editor(output):
    import gi
    gi.require_version("Gtk", "3.0")
    gi.require_version("WebKit2", "4.1")
    from gi.repository import Gtk, WebKit2

    window = Gtk.Window(title="Web snippet fixture")
    manager = WebKit2.UserContentManager()

    def record(_manager, message):
        snapshot = output.with_suffix(".tmp")
        snapshot.write_text(message.get_js_value().to_string(), encoding="utf-8")
        snapshot.replace(output)

    manager.connect("script-message-received::state", record)
    assert manager.register_script_message_handler("state")
    view = WebKit2.WebView.new_with_user_content_manager(manager)
    window.add(view)
    view.load_html("""
        <!doctype html><meta charset="utf-8">
        <input id="single"><textarea id="multi"></textarea>
        <script>
          const model = { single: '', multi: '' };
          function report(field) {
            window.webkit.messageHandlers.state.postMessage(
              JSON.stringify([field.id, field.value, model[field.id]]));
          }
          for (const field of document.querySelectorAll('input, textarea')) {
            field.addEventListener('focus', () => report(field));
            field.addEventListener('input', () => {
              model[field.id] = field.value;
              report(field);
            });
          }
          document.querySelector('input').focus();
        </script>
    """, None)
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
    rules = [rule(":sig", "你好\n:sig"), rule(":ttt", "1111"), rule(":calc", "print(6 * 7, end='')", "python"),
             rule(":php", "<?php echo '结果 ', 6 * 7;", "php"),
             rule(":off", "disabled", enabled=False), rule(":slow", slow, "python")]
    (config / "snippets.json").write_text(json.dumps(rules))
    (config / "expansion-enabled").write_text("1")
    contents = directory / "contents"

    def xdo(*args):
        return subprocess.check_output(["xdotool", *args], env=env, timeout=40, text=True).strip()

    def type_text(value):
        xdo("type", "--clearmodifiers", "--delay", "35", value)

    def await_text(expected, path=contents):
        deadline = time.monotonic() + 7
        while time.monotonic() < deadline:
            actual = path.read_text(encoding="utf-8") if path.exists() else None
            if actual == expected:
                return
            time.sleep(0.03)
        raise AssertionError(f"Expected {expected!r}, got {actual!r}")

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

        # Exercise the actual WebKit Escape handler and keep testing expansion while hidden.
        xdo("windowfocus", "--sync", app_window)
        xdo("key", "Escape")
        deadline = time.monotonic() + 7
        while app_window in xdo("search", "--onlyvisible", "--name", ".*").splitlines():
            if time.monotonic() >= deadline:
                raise AssertionError("Escape did not hide the DevKit main window")
            time.sleep(0.05)

        web_state = directory / "web-state.json"
        web = subprocess.Popen([sys.executable, __file__, "--web-editor", web_state], env=env)
        children.callback(stop, web)
        web_window = xdo("search", "--sync", "--onlyvisible", "--name", "^Web snippet fixture$").splitlines()[-1]
        xdo("windowfocus", "--sync", web_window)

        # Stable XKB mappings in this private Xvfb avoid xdotool remapping a spare key
        # between characters. A real layout change intentionally cancels an active match.
        subprocess.run(["xmodmap", "-e", "keycode 248 = UFF1A", "-e", "keycode 249 = UFF54",
                        "-e", "keycode 250 = UFF34"], env=env, check=True, timeout=10)

        def await_field(field, value):
            # Both the DOM value and the model updated by the page's input listener must agree.
            await_text(json.dumps([field, value, value], ensure_ascii=False, separators=(",", ":")), web_state)

        await_field("single", "")
        type_text("before :ttt")
        await_field("single", "before 1111")
        xdo("key", "Tab")
        await_field("multi", "")
        type_text(":ttt")
        await_field("multi", "1111")
        type_text(" :sig")
        await_field("multi", "1111 你好\n:sig")
        type_text(" ：ｔｔｔ")
        await_field("multi", "1111 你好\n:sig 1111")
        type_text(" ：tｔt")
        await_field("multi", "1111 你好\n:sig 1111 1111")
        type_text(" :ｔＴt")
        await_field("multi", "1111 你好\n:sig 1111 1111 :ｔＴt")
        assert app.poll() is None
        # A second launch should restore the same window, including on desktops without a tray.
        subprocess.run([binary], env=env, check=True, timeout=15)
        restored = xdo("search", "--sync", "--onlyvisible", "--name", "^DevKit$").splitlines()
        assert app_window in restored
    print("Verified GTK expansions and cancellation, and WebKitGTK input/textarea DOM values and input events.")


if __name__ == "__main__":
    if sys.argv[1] == "--editor":
        editor(sys.argv[2], Path(sys.argv[3]))
    elif sys.argv[1] == "--web-editor":
        web_editor(Path(sys.argv[2]))
    else:
        with tempfile.TemporaryDirectory(prefix="devkit-x11-") as temp:
            check(Path(sys.argv[1]).resolve(), Path(temp))
