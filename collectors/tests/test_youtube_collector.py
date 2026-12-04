"""Tests for the YouTube collector's per-comment tagging (EVENT_ID=auto)."""

from __future__ import annotations

from datetime import UTC, datetime
from pathlib import Path
from typing import Any

import pytest

from collectors.common.events_config import GENERAL_EVENT_ID, Event
from collectors.youtube import main as yt
from collectors.youtube.main import RunConfig, collect, load_videos_for_event

_VIDEOS = """
videos:
  - id: aaa
    title: A
    event_ids: [launch]
  - id: bbb
    title: B
    event_ids: [trailer_2, launch]
  - id: REPLACE_ME
    title: placeholder
    event_ids: [launch]
"""


@pytest.fixture(autouse=True)
def _release(monkeypatch):
    monkeypatch.setenv("RELEASE", "gta6")


def _config(**overrides: Any) -> RunConfig:
    base: dict[str, Any] = dict(
        target_bucket="b",
        salt="s",
        event_id="auto",
        window_from=datetime(2026, 11, 1, tzinfo=UTC),
        window_to=datetime(2026, 12, 1, tzinfo=UTC),
        api_key="k",
    )
    base.update(overrides)
    return RunConfig(**base)


def _comment(cid: str, published: str, parent: str | None = None) -> dict[str, Any]:
    snippet: dict[str, Any] = {
        "authorDisplayName": "Someone",
        "textOriginal": "hype",
        "likeCount": 1,
        "publishedAt": published,
    }
    if parent:
        snippet["parentId"] = parent
    return {"id": cid, "snippet": snippet}


class _Request:
    def __init__(self, response: dict[str, Any]) -> None:
        """Hold the canned response."""
        self.response = response

    def execute(self) -> dict[str, Any]:
        return self.response


class _Threads:
    def __init__(self, by_video: dict[str, list[dict[str, Any]]]) -> None:
        """Hold canned threads per video."""
        self.by_video = by_video
        self.videos: list[str] = []

    def list(self, **kwargs: Any) -> _Request:
        self.videos.append(kwargs["videoId"])
        return _Request({"items": self.by_video.get(kwargs["videoId"], [])})


class _YouTube:
    def __init__(self, threads: _Threads) -> None:
        """Wrap the threads resource."""
        self.threads = threads

    def commentThreads(self) -> _Threads:  # noqa: N802 - API naming
        return self.threads


def test_auto_loads_every_real_video_once(tmp_path: Path):
    path = tmp_path / "youtube_videos.yaml"
    path.write_text(_VIDEOS)
    assert load_videos_for_event("auto", path) == ["aaa", "bbb"]
    assert load_videos_for_event("trailer_2", path) == ["bbb"]


def test_auto_tags_each_comment_by_its_own_date(monkeypatch):
    events = {
        "launch": Event("launch", "Launch", "launch", "2026-11-19"),
        "review_embargo": Event("review_embargo", "Reviews", "award", "2026-11-18"),
    }
    monkeypatch.setattr(yt, "load_events", lambda: events)
    monkeypatch.setattr(yt, "load_videos_for_event", lambda event_id: ["aaa"])
    written: list[tuple[str, list[dict[str, Any]]]] = []
    monkeypatch.setattr(
        yt,
        "write_batch",
        lambda records, source, tag, bucket=None: written.append((tag, list(records)))
        or "gs://x",
    )
    thread = {
        "snippet": {"topLevelComment": _comment("c1", "2026-11-19T10:00:00Z")},
        "replies": {
            "comments": [
                _comment("c1.r1", "2026-11-18T01:00:00Z", parent="c1"),
                _comment("c1.r2", "2026-11-28T00:00:00Z", parent="c1"),
                _comment("c1.r3", "2026-12-02T00:00:00Z", parent="c1"),  # outside
            ]
        },
    }
    total = collect(_config(), _YouTube(_Threads({"aaa": [thread]})))

    tags = {r["id"]: tag for tag, records in written for r in records}
    assert total == 3
    assert tags == {
        "youtube:c1": "launch",
        "youtube:c1.r1": "review_embargo",
        "youtube:c1.r2": GENERAL_EVENT_ID,
    }
    assert {r["release"] for _, records in written for r in records} == {"gta6"}


def test_a_named_event_still_tags_the_whole_run(monkeypatch):
    monkeypatch.setattr(yt, "resolve_event", lambda event_id: None)
    monkeypatch.setattr(yt, "load_videos_for_event", lambda event_id: ["aaa"])
    written: list[str] = []
    monkeypatch.setattr(
        yt,
        "write_batch",
        lambda records, source, tag, bucket=None: written.append(tag) or "gs://x",
    )
    thread = {"snippet": {"topLevelComment": _comment("c1", "2026-11-28T00:00:00Z")}}
    collect(_config(event_id="launch"), _YouTube(_Threads({"aaa": [thread]})))
    assert written == ["launch"]


def test_video_subset_narrows_the_run(monkeypatch):
    monkeypatch.setattr(yt, "resolve_event", lambda event_id: None)
    monkeypatch.setattr(yt, "load_videos_for_event", lambda event_id: ["aaa", "bbb"])
    monkeypatch.setattr(yt, "write_batch", lambda *a, **k: "gs://x")
    monkeypatch.setenv("YOUTUBE_VIDEO_IDS", " bbb ,")
    threads = _Threads({})
    collect(_config(event_id="launch"), _YouTube(threads))
    assert threads.videos == ["bbb"]


def test_video_subset_rejects_uncurated_ids(monkeypatch):
    monkeypatch.setattr(yt, "resolve_event", lambda event_id: None)
    monkeypatch.setattr(yt, "load_videos_for_event", lambda event_id: ["aaa"])
    monkeypatch.setenv("YOUTUBE_VIDEO_IDS", "zzz")
    with pytest.raises(ValueError, match="zzz"):
        collect(_config(event_id="launch"), _YouTube(_Threads({})))
