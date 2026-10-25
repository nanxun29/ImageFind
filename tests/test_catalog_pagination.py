import json
from pathlib import Path

import pytest
from fastapi import HTTPException
from imagefind.api import mobile_home_feed, people, people_page
from imagefind.config import Settings
from imagefind.database import utcnow
from imagefind.main import create_app


@pytest.fixture
def catalog(tmp_path: Path):
    app = create_app(Settings(data_dir=tmp_path, embedding_backend="hash"))
    services = app.state.services
    now = utcnow()
    with services.db.transaction() as conn:
        conn.execute(
            "INSERT INTO sources(id,kind,name,config_json,created_at,updated_at) VALUES(?,?,?,?,?,?)",
            ("source", "local", "test", json.dumps({"path": str(tmp_path)}), now, now),
        )
        for index in range(91):
            conn.execute(
                "INSERT INTO videos(id,source_id,source_key,display_name,location,fingerprint,created_at,updated_at) "
                "VALUES(?,?,?,?,?,?,?,?)",
                (
                    f"video-{index:03}",
                    "source",
                    f"{index}.mp4",
                    f"{index}.mp4",
                    str(tmp_path / f"{index}.mp4"),
                    str(index),
                    f"2025-01-01T00:{index // 60:02}:{index % 60:02}+00:00",
                    now,
                ),
            )
        conn.execute(
            "INSERT INTO video_metadata(video_id,title,updated_at) VALUES(?,?,?)", ("video-000", "organized", now)
        )
    yield services
    services.db.close()


def walk(load):
    result, cursor = [], None
    while True:
        page = load(cursor)
        result.extend(item["id"] for item in page["items"])
        cursor = page["next_cursor"]
        if cursor is None:
            return result


def test_home_channels_have_stable_distinct_pagination(catalog):
    latest = walk(lambda cursor: mobile_home_feed(catalog, {}, "latest", cursor, 24))
    assert latest == [f"video-{index:03}" for index in reversed(range(91))]
    pending = walk(lambda cursor: mobile_home_feed(catalog, {}, "unorganized", cursor, 24))
    assert pending == latest[:-1]
    first = mobile_home_feed(catalog, {}, "recommended", limit=24)
    cursor = first["next_cursor"]
    assert (
        mobile_home_feed(catalog, {}, "recommended", cursor)["items"]
        == mobile_home_feed(catalog, {}, "recommended", cursor)["items"]
    )
    rest = walk(lambda value: mobile_home_feed(catalog, {}, "recommended", value or cursor, 24))
    ids = [item["id"] for item in first["items"]] + rest
    assert len(ids) == len(set(ids)) == 91
    assert ids != latest
    with pytest.raises(HTTPException) as error:
        mobile_home_feed(catalog, {}, "latest", cursor)
    assert error.value.status_code == 422


def test_home_snapshot_excludes_new_uploads(catalog):
    first = mobile_home_feed(catalog, {}, "latest", limit=24)
    with catalog.db.transaction() as conn:
        conn.execute(
            "INSERT INTO videos(id,source_id,source_key,display_name,location,fingerprint,created_at,updated_at) "
            "VALUES('new','source','new','new','new','new',?,?)",
            (utcnow(), utcnow()),
        )
    rest = walk(lambda cursor: mobile_home_feed(catalog, {}, "latest", cursor or first["next_cursor"], 24))
    assert "new" not in rest
    assert mobile_home_feed(catalog, {}, "latest")["items"][0]["id"] == "new"


def test_people_pages_bound_large_catalog_and_keep_legacy_list(catalog):
    now = utcnow()
    with catalog.db.transaction() as conn:
        for index in range(6521):
            conn.execute(
                "INSERT INTO people(id,name,normalized_name,is_named,face_count,created_at,updated_at) "
                "VALUES(?,?,?,?,?,?,?)",
                (f"person-{index:05}", f"Person {index}", f"person {index}", index % 2, index % 7, now, now),
            )
    first = people_page(catalog, {}, limit=30)
    assert len(first["items"]) == 30
    ids = walk(lambda cursor: people_page(catalog, {}, cursor))
    assert len(ids) == len(set(ids)) == 6521
    assert len(people(catalog, {})) == 6521
    with pytest.raises(HTTPException):
        people_page(catalog, {}, "invalid")


def test_completed_upload_cover_uses_video_cover_then_first_frame(catalog):
    with catalog.db.transaction() as conn:
        conn.execute(
            "INSERT INTO frames(id,video_id,timestamp_ms,segment_start_ms,segment_end_ms,thumbnail_path,created_at) "
            "VALUES('frame','video-000',0,0,0,'frame.webp',?)",
            (utcnow(),),
        )
    record = {"video_id": "video-000"}
    assert catalog.uploads._attach_covers([record])[0]["thumbnail_url"] == "/api/v1/frames/frame/thumbnail"
    with catalog.db.transaction() as conn:
        conn.execute("INSERT INTO video_covers(video_id,path,version) VALUES('video-000','cover.webp','v1')")
    assert catalog.uploads._attach_covers([record])[0]["thumbnail_url"] == "/api/v1/videos/video-000/cover?v=v1"


def test_person_filter_matches_faces_and_linked_actors_without_duplicates(catalog):
    from imagefind.api import videos

    now = utcnow()
    with catalog.db.transaction() as conn:
        for person_id in ("p-one", "p-two"):
            conn.execute(
                "INSERT INTO people(id,name,normalized_name,created_at,updated_at) VALUES(?,?,?,?,?)",
                (person_id, person_id, person_id, now, now),
            )
        conn.execute(
            "INSERT INTO frames(id,video_id,timestamp_ms,segment_start_ms,segment_end_ms,thumbnail_path,created_at) "
            "VALUES('person-frame','video-000',0,0,0,'frame.webp',?)",
            (now,),
        )
        for face_id in ("face-one", "face-two"):
            conn.execute(
                "INSERT INTO faces(id,frame_id,video_id,person_id,bbox_json,confidence,created_at) "
                "VALUES(?,'person-frame','video-000','p-one','[]',0.99,?)",
                (face_id, now),
            )
        for actor_id, person_id, video_id in (
            ("actor-one", "p-one", "video-001"),
            ("actor-two", "p-two", "video-002"),
            ("actor-face", "p-one", "video-000"),
        ):
            conn.execute(
                "INSERT INTO actors(id,name,person_id,created_at,updated_at) VALUES(?,?,?,?,?)",
                (actor_id, actor_id, person_id, now, now),
            )
            conn.execute("INSERT INTO video_actors(video_id,actor_id) VALUES(?,?)", (video_id, actor_id))
    assert {item["id"] for item in videos(catalog, {}, person_id="p-one")} == {"video-000", "video-001"}
    assert [item["id"] for item in videos(catalog, {}, person_id="p-two")] == ["video-002"]
    assert videos(catalog, {}, person_id="missing") == []
    first = videos(catalog, {}, person_id="p-one", limit=1)
    second = videos(catalog, {}, person_id="p-one", limit=1, offset=1)
    assert len(first) == len(second) == 1 and first[0]["id"] != second[0]["id"]
    assert len(videos(catalog, {}, has_people=True)) == 3


def test_large_collection_summary_and_video_pages_keep_legacy_response(catalog, monkeypatch):
    import imagefind.api as api

    now = utcnow()
    with catalog.db.transaction() as conn:
        conn.execute(
            "INSERT INTO collections(id,name,description,created_at,updated_at) "
            "VALUES('large','Large','Description',?,?)",
            (now, now),
        )
        for index in range(91, 531):
            conn.execute(
                "INSERT INTO videos(id,source_id,source_key,display_name,location,fingerprint,created_at,updated_at) "
                "VALUES(?,?,?,?,?,?,?,?)",
                (f"video-{index:03}", "source", f"{index}.mp4", f"{index}.mp4", f"{index}.mp4", str(index), now, now),
            )
        for index in range(531):
            conn.execute(
                "INSERT INTO collection_videos(collection_id,video_id,position,added_at) VALUES('large',?,?,?)",
                (f"video-{index:03}", index, now),
            )
    legacy = api.get_collection("large", catalog, {})
    assert len(legacy["videos"]) == 500
    assert legacy["video_count"] == 531
    ids = []
    for offset in range(0, 531, 24):
        page = api.videos(catalog, {}, collection_id="large", sort="collection", limit=24, offset=offset)
        assert len(page) <= 24
        ids.extend(item["id"] for item in page)
    assert ids == [f"video-{index:03}" for index in range(531)]

    def unexpected(*args, **kwargs):
        raise AssertionError("summary must not load videos or chapter tree")

    monkeypatch.setattr(api, "videos", unexpected)
    monkeypatch.setattr(api, "collection_tree", unexpected)
    summary = api.get_collection("large", catalog, {}, summary_only=True)
    assert summary["video_count"] == 531 and summary["description"] == "Description"
    assert "videos" not in summary and "items" not in summary


def test_actor_pages_are_bounded_searchable_and_stable(catalog):
    from imagefind.api import actors_page, list_actors

    now = utcnow()
    with catalog.db.transaction() as conn:
        for index in range(95):
            conn.execute(
                "INSERT INTO actors(id,name,aliases_json,created_at,updated_at) VALUES(?,?,?,?,?)",
                (f"actor-{index:03}", f"Actor {index:03}", "[]", now, now),
            )
    ids = walk(lambda cursor: actors_page(catalog, {}, cursor, 30))
    assert len(ids) == len(set(ids)) == 95
    assert len(actors_page(catalog, {}, limit=1000)["items"]) == 60
    assert len(actors_page(catalog, {}, q="Actor 001")["items"]) == 1
    assert len(list_actors(catalog, {})) == 95
    with pytest.raises(HTTPException):
        actors_page(catalog, {}, "invalid")


def test_person_video_pages_deduplicate_faces_and_actor_links(catalog):
    from imagefind.api import person_videos_page

    now = utcnow()
    with catalog.db.transaction() as conn:
        conn.execute(
            "INSERT INTO people(id,name,normalized_name,created_at,updated_at) VALUES('p','P','p',?,?)", (now, now)
        )
        conn.execute(
            "INSERT INTO people(id,name,normalized_name,created_at,updated_at) VALUES('other','Other','other',?,?)",
            (now, now),
        )
        conn.execute(
            "INSERT INTO actors(id,name,aliases_json,person_id,created_at,updated_at) VALUES('actor','A','[]','p',?,?)",
            (now, now),
        )
        for index in range(91):
            conn.execute("INSERT INTO video_actors(video_id,actor_id) VALUES(?,?)", (f"video-{index:03}", "actor"))
        conn.execute(
            "INSERT INTO frames(id,video_id,timestamp_ms,segment_start_ms,segment_end_ms,"
            "thumbnail_path,created_at) VALUES('paged-frame','video-000',0,0,0,"
            "'frame.webp',?)",
            (now,),
        )
        for face_id in ("paged-face-one", "paged-face-two"):
            conn.execute(
                "INSERT INTO faces(id,frame_id,video_id,person_id,bbox_json,confidence,"
                "created_at) VALUES(?,'paged-frame','video-000','p','[]',0.99,?)",
                (face_id, now),
            )
    ids = walk(lambda cursor: person_videos_page("p", catalog, {}, cursor, 30))
    assert len(ids) == len(set(ids)) == 91
    first = person_videos_page("p", catalog, {}, limit=30)
    with pytest.raises(HTTPException):
        person_videos_page("other", catalog, {}, first["next_cursor"])
    with pytest.raises(HTTPException):
        person_videos_page("p", catalog, {}, "invalid")
    with pytest.raises(HTTPException) as missing:
        person_videos_page("missing", catalog, {})
    assert missing.value.status_code == 404


def test_video_cursor_matches_legacy_and_binds_filters(catalog):
    from imagefind.api import videos, videos_page

    for sort in ("updated", "added", "last_played", "favorited"):
        cursor = None
        items = []
        while True:
            page = videos_page(catalog, {}, sort=sort, cursor=cursor, limit=17)
            items.extend(page["items"])
            cursor = page["next_cursor"]
            if cursor is None:
                break
        assert items == videos(catalog, {}, sort=sort, limit=100)
    first = videos_page(catalog, {}, sort="added", limit=10)
    with pytest.raises(HTTPException) as error:
        videos_page(catalog, {}, sort="updated", cursor=first["next_cursor"])
    assert error.value.status_code == 422
    with pytest.raises(HTTPException):
        videos_page(catalog, {}, sort="added", q="different", cursor=first["next_cursor"])
    with pytest.raises(HTTPException):
        videos_page(catalog, {}, cursor="broken")
    now = utcnow()
    with catalog.db.transaction() as conn:
        conn.execute(
            "INSERT INTO videos(id,source_id,source_key,display_name,location,fingerprint,created_at,updated_at) "
            "VALUES(?,?,?,?,?,?,?,?)",
            ("late", "source", "late.mp4", "late", "late", "late", now, now),
        )
    remainder = videos_page(catalog, {}, sort="added", cursor=first["next_cursor"], limit=100)
    assert "late" not in [item["id"] for item in remainder["items"]]
