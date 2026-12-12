"""Optional per-user Codex collector for a NEW installation only."""
from pathlib import Path
import json
import os
import re
import runpy
import plistlib
import subprocess
import sys
import time

HOME = Path.home()
DATA = HOME / "Library/Application Support/TaskHarbor"
MONITOR = DATA / "monitor"
LABEL = "local.taskharbor.collector"
AGENT = HOME / "Library/LaunchAgents" / (LABEL + ".plist")
GUI = "gui/" + str(os.getuid())


def service():
    return subprocess.run(
        ["/bin/launchctl", "print", GUI + "/" + LABEL], capture_output=True, text=True
    )


def loaded():
    return service().returncode == 0


def preflight(script):
    """Exercise the seven-day schedule and receipt readers without writing a feed."""
    monitor = runpy.run_path(str(script))
    try:
        options = monitor["settings"]()
        # For this probe, validate the scheduled turn identity and status only.
        # No final message bodies, task names or audit details are printed.
        with monitor["ro"](HOME / ".codex/sqlite/codex.db") as db:
            options["status_only"] = {row[0] for row in db.execute("SELECT id FROM automations")}
        now = int(time.time())
        errors = {}
        monitor["collect"](monitor["fresh"](now - 7 * 86400), now, options, errors)
        if errors:
            raise ValueError("incomplete")
    except Exception:
        raise SystemExit("近七天的本机排程或运行记录无法完整读取，未注册启动项。") from None


def revision(path):
    try:
        stat = path.stat()
        return stat.st_ino, stat.st_mtime_ns
    except FileNotFoundError:
        return None


def verify_tick(before, started):
    """RunAtLoad must have actually finished and published a fresh, healthy snapshot."""
    deadline = time.monotonic() + 160
    while time.monotonic() < deadline:
        result = service()
        if result.returncode:
            raise SystemExit("启动项未加载。")
        exit_code = re.search(r"last exit code = (-?\d+)", result.stdout)
        if exit_code:
            if int(exit_code[1]) != 0 or any(revision(p) == rev for p, rev in before.items()):
                break
            try:
                state, feed = (json.loads(p.read_text()) for p in before)
                if (state["last"] >= started and state["last"] == feed["updatedAt"]
                        and not state["errors"] and not feed["issues"] and feed["version"] == 1):
                    return
            except (OSError, ValueError, KeyError, TypeError):
                pass
            break
        time.sleep(0.5)
    raise SystemExit("首次后台检查未正常完成，请核对本地日志。")


def rollback(created, attempted):
    # Never unload or move an unrelated or replaced launch agent.
    if revision(AGENT) != created:
        raise SystemExit("启动文件已变更，未操作其他启动项，请手动核对。")
    still_loaded = False
    if attempted and loaded():
        result = subprocess.run(
            ["/bin/launchctl", "bootout", GUI, str(AGENT)], capture_output=True
        )
        still_loaded = result.returncode and loaded()
    AGENT.rename(MONITOR / (LABEL + "." + str(time.time_ns()) + ".disabled"))
    if still_loaded:
        raise SystemExit("启动文件已移出，但后台服务未成功卸载，请核对本地日志。")


def enable(chatgpt=False):
    if (DATA / "source.txt").exists():
        raise SystemExit("已有外部数据源，未启用第二个采集器。")
    if loaded() or AGENT.exists() or AGENT.is_symlink():
        raise SystemExit("已有启动项，未覆盖。")
    if not (HOME / ".codex/sqlite/codex.db").is_file():
        raise SystemExit("找不到本地 Codex 记录，未安装。")
    script = MONITOR / "watch.py"
    origin = Path(__file__).resolve().with_name("watch.py")
    MONITOR.mkdir(mode=0o700, parents=True, exist_ok=True)
    if script.exists():
        if script.read_bytes() != origin.read_bytes():
            raise SystemExit("存在不同版本，请先核对，未覆盖。")
    else:
        with script.open("xb") as target:
            target.write(origin.read_bytes())
    if chatgpt:
        try:
            import websocket
            if not hasattr(websocket, "create_connection"):
                raise ImportError
        except ImportError:
            raise SystemExit("当前 Python 未安装 websocket-client，未启动。")
        bridge = MONITOR / "chatgpt.py"
        data = origin.with_name(bridge.name).read_bytes()
        if bridge.exists() and bridge.read_bytes() != data:
            raise SystemExit("检测到其他版本的桥接文件，未覆盖。")
        options = MONITOR / "settings.json"
        if options.exists() and json.loads(options.read_text()).get("chatgpt") is not True:
            raise SystemExit("已有本地配置，未覆盖。请在本地设置中显式启用 chatgpt。")
        if not bridge.exists():
            with bridge.open("xb") as output:
                output.write(data)
        if not options.exists():
            with options.open("x") as output:
                json.dump({"chatgpt": True}, output)
    cmd = [sys.executable, "-IB", str(script)]
    preflight(script)
    before = {MONITOR / name: revision(MONITOR / name) for name in ("status.json", "feed.json")}
    AGENT.parent.mkdir(exist_ok=True)
    opts = dict(Label=LABEL, ProgramArguments=cmd + ["--tick"], StartInterval=600,
                RunAtLoad=True, ProcessType="Background",
                StandardErrorPath=str(MONITOR / "monitor.stderr"))
    created, attempted = None, False
    try:
        with AGENT.open("xb", buffering=0) as f:
            try:
                plistlib.dump(opts, f)
            finally:
                stat = os.fstat(f.fileno())
                created = stat.st_ino, stat.st_mtime_ns
        started = int(time.time())
        attempted = True
        subprocess.run(["/bin/launchctl", "bootstrap", GUI, str(AGENT)], check=True)
        verify_tick(before, started)
    except BaseException:
        if created is not None:
            rollback(created, attempted)
        raise
    print("已启用本机采集器，每 10 分钟检查一次。")


def disable():
    opts = plistlib.loads(AGENT.read_bytes())
    if opts.get("Label") != LABEL or opts.get("ProgramArguments", [])[1:] != [
        "-IB",str(MONITOR / "watch.py"),"--tick"
    ]:
        raise SystemExit("启动项已经更改，未停用。")
    if loaded():
        subprocess.run(["/bin/launchctl","bootout",GUI,str(AGENT)],check=True)
    AGENT.rename(MONITOR / (LABEL + "." + str(time.time_ns()) + ".disabled"))
    print("采集器已停用，保留本地数据。")


if __name__ == "__main__":
    os.umask(0o077)
    if sys.argv[1:] == ["enable"]:
        enable()
    elif sys.argv[1:] == ["enable", "--chatgpt"]:
        enable(chatgpt=True)
    elif sys.argv[1:] == ["disable"]:
        disable()
    else:
        raise SystemExit("usage: install.py enable [--chatgpt] | disable")
