import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
MOCK = r'''
import json
import os
from pathlib import Path
import plistlib
import sys
name = Path(sys.argv[0]).name
root = Path(os.environ["INSTALL_FIXTURE"])
state_path = root / "state.json"
s = json.loads(state_path.read_text())
s["events"].append(name + " " + " ".join(sys.argv[1:]))
result = 0
dest = root / "destination" / s["install_name"]
target = root / "destination" / "Hamster.app"
latest = s.get("latest", "new")
def foreign_now(moment):
    if s.get("foreign_when") == moment:
        (target / "Contents").mkdir(parents=True)
        (target / "keep").touch()
        (target / "Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": "com.example.hamster"}))
if name == "curl":
    foreign_now("curl")
    url = next(arg for arg in sys.argv if arg.startswith("https://"))
    assert url in {"https://github.com/ffelrm/homyak/releases/latest/download/Hamster.zip", "https://github.com/ffelrm/homyak/releases/latest/download/Homyak.zip"}, url
    if (latest == "new") != url.endswith("/Hamster.zip") or latest == "none":
        print("curl: (22) The requested URL returned error: 404", file=sys.stderr)
        result = 22
    else:
        Path(sys.argv[sys.argv.index("-o") + 1]).touch()
elif name == "ditto":
    if "-x" in sys.argv:
        (Path(sys.argv[-1]) / ("Homyak.app" if latest == "old" else "Hamster.app")).mkdir(parents=True)
    else:
        assert Path(sys.argv[-2]).name == ("Homyak.app" if latest == "old" else "Hamster.app"), sys.argv
        assert Path(sys.argv[-1]) == target, sys.argv
        assert not s["loaded"] and not s["main"] and not s["helper"], s
        target.mkdir(parents=True)
        (target / "new").touch()
        s["copied"] = True
elif name == "ps":
    if sys.argv[1] == "-p":
        assert sys.argv[3:] == ["-o", "pid="]
        pid = int(sys.argv[2])
        alive = {123: s["main"], 124: s["helper"], 223: s["foreign_main"]}.get(pid, any(p[0] == pid for p in s["extra_processes"]))
        if s["mode"] == "ps-check-error":
            result = 2
            s["pid_check_result"] = result
        elif alive:
            print(pid)
        else:
            result = 1
    else:
        def process(pid, uid, command):
            print(str(pid) + " " + (str(uid) + " " if "uid=" in sys.argv[-1] else "") + command)
        if s["main"]:
            process(123, 501, "Contents/MacOS/Pult" if s["relative_ps"] else str(dest / "Contents/MacOS/Pult"))
        if s["helper"]:
            helper = s["helper_executable"]
            process(124, 501, helper if s["relative_ps"] else str(dest / helper))
            if not s["loaded"] and s["mode"] not in {"stuck-helper", "unresolved-helper", "unresolved-brath", "vanished-helper"}:
                s["helper"] = False
        if s["foreign_main"]:
            process(223, 501, "Contents/MacOS/Pult")
        for pid, uid, command in s["extra_processes"]:
            process(pid, uid, command)
elif name == "lsof":
    assert sys.argv[1:4] == ["-a", "-p", sys.argv[3]]
    assert sys.argv[4:] == ["-d", "txt", "-Fn"]
    pid = sys.argv[3]
    if s["mode"] in {"vanished-main", "vanished-helper"}:
        s["main" if pid == "123" else "helper"] = False
        result = 1
    elif int(pid) >= 300 or s["mode"] in ["unresolved-main", "unresolved-helper", "unresolved-agent", "unresolved-brath", "helper-exits-on-bootout", "ps-check-error"]:
        result = 1
    elif s["mode"] == "empty-lsof":
        print("p" + pid)
    else:
        executable = s["helper_executable"] if pid == "124" else "Contents/MacOS/Pult"
        print("p" + pid)
        print("n" + str((Path("/Applications/Another/Homyak.app") if pid == "223" else dest) / executable))
        print("n/usr/lib/dyld")
        if s["mode"] == "ambiguous-lsof":
            print("n/Applications/Another/Homyak.app/" + executable)
elif name == "osascript":
    if s["mode"] == "quit-refused":
        result = 1
    else:
        assert 'to quit' in " ".join(sys.argv)
        if s["mode"] != "stuck-main":
            s["main"] = False
elif name == "launchctl":
    if sys.argv[1] == "print":
        result = 0 if s["loaded"] else 1
        program = "/Applications/Another/Homyak.app/Contents/MacOS/Pult" if s["mode"] == "foreign-agent" else str(dest / "Contents/MacOS/Pult")
        if s["relative_agent"]:
            print("\tprogram identifier = " + ("Contents/MacOS/Other" if s["mode"] == "wrong-identifier" else "Contents/MacOS/Pult") + " (mode: 2)")
            print("\tparent bundle identifier = " + ("other.bundle" if s["mode"] == "wrong-bundle" else "local.pult"))
            if s["main"] or s["foreign_main"] or s["mode"] == "unresolved-agent":
                print("\tpid = " + ("223" if s["foreign_main"] else "123"))
        elif s["mode"] != "missing-program":
            print("\tprogram = " + ('"' + program + '"' if s["mode"] == "quoted-program" else program))
    elif sys.argv[1] == "bootout":
        assert not s["main"]
        foreign_now("bootout")
        if s["mode"] == "bootout-refused":
            result = 1
        else:
            s["loaded"] = False
            if s["mode"] == "helper-exits-on-bootout":
                s["helper"] = False
    else:
        raise AssertionError(sys.argv)
elif name == "open":
    assert s["copied"] and sys.argv[1] == str(target)
    s["opened"] = True
elif name == "id":
    print("501")
elif name == "rm":
    state_path.write_text(json.dumps(s))
    os.execv("/bin/rm", ["/bin/rm"] + sys.argv[1:])
state_path.write_text(json.dumps(s))
sys.exit(result)
'''

CASES = [
    ("success", {}),
    ("ps-check-error", dict(relative_ps=True, helper=False)),
    ("unrelated-relative", dict(extra_processes=[(300, 501, "Contents/MacOS/Other"), (301, 501, "Contents/Helpers/Other.app/Contents/MacOS/Other")])),
    ("other-user-relative", dict(extra_processes=[(300, 502, "Contents/MacOS/Pult"), (301, 502, "Contents/Helpers/HomyakUpdater.app/Contents/MacOS/HomyakUpdater")])),
    ("root-relative", dict(extra_processes=[(300, 0, "Contents/MacOS/Pult")])),
    ("vanished-main", dict(loaded=False, relative_ps=True, helper=False)),
    ("vanished-helper", dict(loaded=False, relative_ps=True, main=False)),
    ("helper-exits-on-bootout", dict(relative_ps=True, main=False)),
    ("relative-brath", dict(relative_ps=True, helper_executable="Contents/Helpers/Brath.app/Contents/MacOS/Brath")),
    ("unresolved-brath", dict(relative_ps=True, main=False, helper_executable="Contents/Helpers/Brath.app/Contents/MacOS/Brath")),
    ("quit-refused", {}),
    ("bootout-refused", {}),
    ("stuck-helper", {}),
    ("not-running", dict(loaded=False, main=False, helper=False)),
    ("foreign-agent", dict(main=False, helper=False)),
    ("quoted-program", {}),
    ("relative-ps", dict(relative_ps=True)),
    ("relative-agent", dict(relative_agent=True)),
    ("relative-both", dict(relative_ps=True, relative_agent=True)),
    ("foreign-process", dict(loaded=False, main=False, helper=False, foreign_main=True)),
    ("relative-foreign-agent", dict(relative_agent=True, main=False, helper=False, foreign_main=True)),
    ("stopped-relative-agent", dict(relative_agent=True, main=False, helper=False)),
    ("unresolved-main", dict(relative_ps=True)),
    ("unresolved-helper", dict(relative_ps=True, main=False)),
    ("unresolved-agent", dict(relative_agent=True, main=False, helper=False)),
    ("empty-lsof", dict(relative_ps=True)),
    ("ambiguous-lsof", dict(relative_ps=True)),
    ("wrong-bundle", dict(relative_agent=True)),
    ("wrong-identifier", dict(relative_agent=True)),
    ("missing-program", dict(main=False, helper=False)),
    ("stuck-main", dict(relative_ps=True)),
]
SUCCESS = {"success", "not-running", "quoted-program", "relative-ps", "relative-agent", "relative-both", "foreign-process", "unrelated-relative", "relative-brath", "vanished-main", "vanished-helper", "helper-exits-on-bootout"}

SCENARIOS = [(mode, overrides, name, True) for name in ["Pult.app", "Homyak.app", "Hamster.app"] for mode, overrides in CASES]
SCENARIOS += [("not-running", dict(loaded=False, main=False, helper=False), "Homyak.app", False)]
SCENARIOS += [("relative-ps", dict(relative_ps=True, helper_executable="Contents/Helpers/PultUpdater.app/Contents/MacOS/PultUpdater"), "Pult.app", True)]
SCENARIOS += [("success", dict(both=True), "Pult.app", True)]
SCENARIOS += [("success", dict(both_ours=True), "Pult.app", True)]
SCENARIOS += [("not-running", dict(loaded=False, main=False, helper=False), "Hamster.app", False)]
SCENARIOS += [("foreign-target", dict(foreign_target=kind), "Homyak.app", True) for kind in ["other-id", "no-plist", "file", "symlink"]]
SCENARIOS += [("foreign-race", dict(foreign_when=moment), "Homyak.app", True) for moment in ["curl", "bootout"]]
SCENARIOS += [("success", dict(latest="old"), name, True) for name in ["Pult.app", "Homyak.app"]]
SCENARIOS += [("not-running", dict(loaded=False, main=False, helper=False, latest="old"), "Homyak.app", False)]
SCENARIOS += [("no-archive", dict(latest="none"), "Homyak.app", True)]
for mode, overrides, install_name, existing in SCENARIOS:
    with tempfile.TemporaryDirectory(prefix="homyak-install-") as temporary:
        fixture = Path(temporary)
        binaries = fixture / "bin"
        binaries.mkdir()
        for name in ["curl", "ditto", "codesign", "ps", "lsof", "osascript", "launchctl", "open", "sleep", "id"] + (["rm"] if mode == "ps-check-error" else []):
            path = binaries / name
            path.write_text("#!" + sys.executable + "\n" + MOCK)
            path.chmod(0o755)
        old = fixture / "destination" / install_name
        old.parent.mkdir(parents=True)
        def homyak_bundle(path):
            (path / "Contents").mkdir(parents=True)
            (path / "Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": "local.pult"}))
        if existing:
            homyak_bundle(old)
            (old / "old").touch()
        if overrides.get("both"):
            (old.parent / "Homyak.app").mkdir()
            (old.parent / "Homyak.app/keep").touch()
        if overrides.get("both_ours"):
            homyak_bundle(old.parent / "Homyak.app")
        target = old.parent / "Hamster.app"
        kind = overrides.get("foreign_target")
        if kind in {"other-id", "no-plist"}:
            target.mkdir()
            (target / "keep").touch()
            if kind == "other-id":
                (target / "Contents").mkdir()
                (target / "Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": "com.example.hamster"}))
        elif kind == "file":
            target.write_text("keep")
        elif kind == "symlink":
            (fixture / "elsewhere").mkdir()
            homyak_bundle(fixture / "elsewhere")
            target.symlink_to(fixture / "elsewhere")
        state = fixture / "state.json"
        initial = dict(mode=mode, install_name=install_name, events=[], loaded=True, main=True, helper=True, foreign_main=False, relative_ps=False, relative_agent=False, extra_processes=[], helper_executable="Contents/Helpers/HomyakUpdater.app/Contents/MacOS/HomyakUpdater", copied=False, opened=False)
        initial.update(overrides)
        state.write_text(json.dumps(initial))
        env = dict(os.environ, PATH=str(binaries) + ":/usr/bin:/bin", INSTALL_FIXTURE=str(fixture), HOMYAK_DEST=str(old.parent), HOMYAK_OPEN="1")
        run = subprocess.run(["/bin/bash", str(ROOT / "scripts/install.sh")], env=env, capture_output=True, text=True, timeout=60)
        final = json.loads(state.read_text())
        assert "Traceback" not in run.stderr, (mode, run.stderr)
        if mode in SUCCESS:
            assert run.returncode == 0 and final["copied"] and final["opened"], (mode, run.stderr, final)
            assert not (old / "old").exists()
            assert (old.parent / "Hamster.app/new").exists(), final
            if install_name != "Hamster.app":
                assert not old.exists(), (mode, install_name)
            if mode == "success":
                order = [event.split()[0] for event in final["events"]]
                assert order.index("osascript") < next(i for i, event in enumerate(final["events"]) if event.startswith("launchctl bootout")) < len(order) - 1
        else:
            assert run.returncode != 0 and not final["copied"] and not final["opened"], (mode, final)
            assert (old / "old").exists()
            if mode not in {"quit-refused", "bootout-refused"}:
                assert run.stderr.strip(), (mode, run)
            if mode not in {"quit-refused", "bootout-refused", "stuck-helper", "unresolved-helper", "unresolved-brath", "stuck-main"} and overrides.get("foreign_when") != "bootout":
                assert not any("bootout" in event for event in final["events"]), final
        if overrides.get("both"):
            assert (old.parent / "Homyak.app/keep").exists(), final
        if overrides.get("both_ours"):
            assert not (old.parent / "Homyak.app").exists(), final
        if kind:
            assert "другая программа Hamster.app" in run.stderr, run.stderr
            assert not any(event.split()[0] in {"curl", "osascript", "launchctl"} for event in final["events"]), final
            if kind in {"other-id", "no-plist"}:
                assert (target / "keep").exists(), kind
            elif kind == "file":
                assert target.read_text() == "keep"
            else:
                assert target.is_symlink() and (fixture / "elsewhere/Contents/Info.plist").exists()
        if mode == "foreign-race":
            assert "другая программа Hamster.app" in run.stderr, run.stderr
            assert (target / "keep").exists() and (target / "Contents/Info.plist").exists(), final
            if overrides["foreign_when"] == "curl":
                assert not any(event.split()[0] in {"osascript", "launchctl"} for event in final["events"]), final
            else:
                assert any(event.startswith("launchctl bootout") for event in final["events"]), final
        curls = [next(word for word in event.split() if word.startswith("https://")) for event in final["events"] if event.startswith("curl ")]
        if overrides.get("latest") in {"old", "none"}:
            assert [url.rsplit("/", 1)[1] for url in curls] == ["Hamster.zip", "Homyak.zip"], curls
        elif curls:
            assert [url.rsplit("/", 1)[1] for url in curls] == ["Hamster.zip"], curls
        if mode == "no-archive":
            assert not any(event.split()[0] in {"osascript", "launchctl"} for event in final["events"]), final
        if mode == "foreign-process":
            assert not any(event.startswith("osascript") for event in final["events"]), final
        if mode == "ps-check-error":
            assert "lsof -a -p 123 -d txt -Fn" in final["events"], final
            assert "ps -p 123 -o pid=" in final["events"] and final["pid_check_result"] == 2, final
            assert "Не удалось определить полный путь процесса 123" in run.stderr, run.stderr
            assert final["main"] and final["loaded"], final
            assert not any(event.startswith("osascript") or event.startswith("launchctl bootout") for event in final["events"]), final
            assert f"rm -rf {old}" not in final["events"], final
        if mode == "unrelated-relative":
            assert not run.stderr, (mode, run.stderr)
            for pid, uid, command in initial["extra_processes"]:
                assert not any(event.startswith(f"lsof -a -p {pid} ") for event in final["events"]), final
        if mode in {"other-user-relative", "root-relative"}:
            assert "lsof -a -p 300 -d txt -Fn" in final["events"], final
            assert "ps -p 300 -o pid=" in final["events"], final
        if mode in {"unresolved-helper", "unresolved-brath"}:
            bootout = next(i for i, event in enumerate(final["events"]) if event.startswith("launchctl bootout"))
            resolve = final["events"].index("lsof -a -p 124 -d txt -Fn")
            assert bootout < resolve, final
            assert "Не удалось определить полный путь процесса 124" in run.stderr, run.stderr
        if mode == "helper-exits-on-bootout":
            assert any(event.startswith("launchctl bootout") for event in final["events"]), final
            assert not any(event.startswith("lsof -a -p 124 ") for event in final["events"]), final
        if mode in {"vanished-main", "vanished-helper"}:
            pid = 123 if mode == "vanished-main" else 124
            assert f"lsof -a -p {pid} -d txt -Fn" in final["events"], final
            assert f"ps -p {pid} -o pid=" in final["events"], final
            assert not run.stderr, (mode, run.stderr)
        if mode == "wrong-identifier":
            assert "копию Хомяка для агента" in run.stderr, run.stderr
            assert not any(event.startswith("osascript") or event.startswith("launchctl bootout") for event in final["events"]), final
print(f"install fixtures: {len(SCENARIOS)} passed")
