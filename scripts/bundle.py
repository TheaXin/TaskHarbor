"""Export only reviewed source files, never the user's working tree or app data."""
from pathlib import Path
import zipfile

ROOT = Path(__file__).resolve().parents[1]
FILES = """
.gitignore Info.plist README.md
Sources/Actions.swift Sources/Application.swift Sources/Board.swift Sources/HarborArt.swift Sources/Inbox.swift Sources/Widget.swift
Tests/InboxTests.swift Tests/TodoTests.swift Sources/Desk.swift Sources/TodoStore.swift Sources/WidgetPreferences.swift
hub/capture.py hub/hub.py hub/integration.py hub/test_context.py hub/test_focus.py hub/test_intervention.py hub/test_simple.py hub/understand.py hub/verify.py hub/使用说明.txt
monitor/requests_local.py monitor/test_requests_local.py monitor/watch.py monitor/test_monitor.py monitor/chatgpt.py monitor/test_chatgpt.py monitor/install.py monitor/test_install.py
scripts/build.sh scripts/package.sh scripts/test.sh scripts/swiftc.sh scripts/bundle.py
Docs/feed.md Docs/clear.png Docs/review.png Docs/requests.png Docs/results.png Docs/notice.png Docs/chats.png Docs/activity.png
""".split()


def build():
    out = ROOT / ".build/TaskHarbor-source.zip"
    out.parent.mkdir(exist_ok=True)
    for name in FILES:
        path = ROOT / name
        if not path.is_file() or path.is_symlink() or path.resolve() != path:
            raise ValueError(name)
        if path.suffix != ".png":
            data = path.read_text()
            if str(Path.home()) in data or ("BEGIN " + "PRIVATE KEY") in data:
                raise ValueError("Review before sharing " + name)
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as archive:
        for name in FILES:
            archive.write(ROOT / name, "TaskHarbor/" + name)
    with zipfile.ZipFile(out) as archive:
        assert archive.testzip() is None
        for name in FILES:
            assert archive.read("TaskHarbor/" + name) == (ROOT / name).read_bytes()
    print(out.name, len(FILES), "files verified")


if __name__ == "__main__":
    build()
