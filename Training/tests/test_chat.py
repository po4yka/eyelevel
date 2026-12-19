"""Exercise the local command protocol without camera or audio access."""

import os
from pathlib import Path
from typing import Any

import pytest
from test_scenarios import make

from eyelevel_data import chat, chat_plan
from eyelevel_data.files import Record
from eyelevel_data.scenario import selected_steps


def invoke(root: Path, *args: str) -> Record:
    return chat.execute(root, chat_plan.parser().parse_args(args))


@pytest.fixture
def data(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    def plan(args: Any) -> Record:
        assert args.command == "plan"
        result = make(args.name, args.seed)
        if args.repeat_steps:
            result.update(version=2, sourceSteps=list(map(int, args.repeat_steps.split(","))))
            result["steps"] = list(selected_steps(result))
        return result

    def forbid_capture(*_args: Any, **_kwargs: Any):
        pytest.fail("unplanned process launch")

    monkeypatch.setattr(chat.subprocess, "Popen", forbid_capture)
    monkeypatch.setattr(chat_plan.scenarios, "run", plan)
    monkeypatch.setattr(chat_plan, "check_deadline", lambda *_: None)
    monkeypatch.setattr(chat_plan, "preflight", lambda *_: 5000)
    return tmp_path / "data"


def test_queue(data: Path):
    item = invoke(
        data,
        "prepare",
        "--lighting",
        "окно слева",
        "--camera-position",
        "справа",
        "--camera-placement",
        "planned,1,2,3,4,5,6",
        "--distance-mm",
        "650",
        "--notes",
        "кофе",
        "--glasses",
        "да",
        "--background",
        "стена",
    )
    second = invoke(data, "prepare", "--reuse", item["id"], "--camera-position", "по центру")
    assert second["settings"]["lighting"] == "окно слева"
    assert second["settings"]["notes"] == "кофе"
    assert second["settings"]["collection"] != item["settings"]["collection"]
    assert not {"distance_mm", "camera_placement"} & second["settings"].keys()
    assert invoke(data, "status") == {"queue": [item, second], "latest": None}
    assert not list((data / "gaze").iterdir())
    assert (data / "chat/queue.json").stat().st_mode & 0o777 == 0o600
    with pytest.raises(ValueError, match="first queued"):
        invoke(data, "start", second["id"])
    invoke(data, "remove", item["id"])
    assert invoke(data, "status")["queue"] == [second]


@pytest.mark.parametrize("command", ["pause", "stop"])
def test_control_lock(data: Path, command: str, monkeypatch: pytest.MonkeyPatch):
    item = invoke(data, "prepare", "--notes", "--microphone is only a note")
    token = item["id"]
    path = chat.folder(data, token)
    active = []

    def spawn(cmd: list[str], **kwargs: Any):
        assert "--chat-control" in cmd
        assert "--session-day" in cmd
        assert "--microphone" not in cmd
        assert "--record-screen" not in cmd
        assert cmd[cmd.index("--camera") + 1] == "built-in"
        active.append(os.dup(kwargs["stdout"].fileno()))

    monkeypatch.setattr(chat.subprocess, "Popen", spawn)
    assert invoke(data, "start", token)["status"] == "starting"
    try:
        (path / "recording").touch()
        assert invoke(data, "status")["latest"]["status"] == "recording"
        with pytest.raises(ValueError, match="already active"):
            invoke(data, "start", token)
        assert invoke(data, command, token)["status"] == command + "_requested"
        assert (path / command).is_file()
        with pytest.raises(ValueError, match="no controllable"):
            invoke(data, command, token)
    finally:
        os.close(active[0])
    assert invoke(data, "report", token)["status"] == "failed"
    assert invoke(data, "history")["attempts"][0]["id"] == token
    with pytest.raises(ValueError, match="verified"):
        invoke(data, "resume", token)


def test_resume_verified(data: Path):
    item = invoke(data, "prepare", "--posture", "сидя")
    path = chat.folder(data, item["id"])
    path.mkdir()
    chat.save(path / "environment.json", {**item, "sources": ["--microphone"]})
    chat.save(
        path / "chat-result.json",
        {
            "sessionID": "session",
            "missing": [2, 6],
            "frames": 30,
            "remainingSeconds": 30,
            "recommendation": "resume",
        },
    )
    chat.save(
        path / "recording-report.json",
        {
            "sessionID": "session",
            "stream": "time/camera",
            "remainingSeconds": 30,
            "frames": 30,
            "failed": 0,
            "dropped": 0,
            "changes": 0,
            "gaps": 0,
            "visits": [
                {"sourceIndex": 2, "outcome": "ended"},
                {"sourceIndex": 6, "outcome": "missing"},
            ],
        },
    )
    (path / "catalog.json").write_text(
        '[{"path":"time/camera","day":"2020-01-01","split":"train"}]'
    )
    resumed = invoke(data, "resume", item["id"])
    assert resumed["id"] != item["id"]
    assert resumed["settings"]["repeat_steps"] == "2,6"
    assert resumed["steps"] == 2
    assert resumed["settings"]["posture"] == "сидя"
    assert resumed["settings"]["seconds"] == 30
    assert "sources" not in resumed
    assert invoke(data, "status")["queue"][0] == resumed
    summary = chat.document(path / "chat-result.json")
    chat.save(path / "chat-result.json", {**summary, "missing": [6]})
    with pytest.raises(ValueError, match="inconsistent"):
        invoke(data, "resume", item["id"])
    chat.save(path / "recording-report.json", {"sessionID": "other"})
    with pytest.raises(ValueError, match="identity"):
        invoke(data, "resume", item["id"])


def test_no_arbitrary_control(data: Path):
    with pytest.raises(ValueError, match="invalid recording ID"):
        invoke(data, "stop", "../another")
    with pytest.raises(ValueError, match="invalid notes"):
        invoke(data, "prepare", "--notes", "я" * 1025)
    with pytest.raises(ValueError, match="physical camera"):
        invoke(data, "prepare", "--camera=--microphone")
    path = chat.folder(data, "a" * 32)
    path.symlink_to(data)
    with pytest.raises(ValueError, match="dataset path"):
        invoke(data, "report", "a" * 32)


def test_queue_rechecks_before_start(data: Path):
    profile = data / "profile.json"
    data.mkdir()
    profile.write_text("original")
    item = invoke(data, "prepare", "--camera-profile", str(profile), "--zoom-setting", "fixed")
    profile.write_text("changed")
    with pytest.raises(ValueError, match="lens profile changed"):
        invoke(data, "start", item["id"])
    assert invoke(data, "status")["queue"] == [item]
    assert not chat.folder(data, item["id"]).exists()
