from fastapi import Request, Response
from sqlalchemy.orm import Session
from .. import db as d, schemas as s
from ..adapters import language, storage
from ..context import Context, api, get, post
from ..security import fail


@post("/media/upload-intent", s.MediaIntent, "leader", "member", "operator")
def intent(c, b):
    mid = d.uid()
    d.insert(
        c.db,
        d.media,
        id=mid,
        owner_id=c.user,
        group_id=c.group,
        mime=b.mime,
        size=b.size,
        storage_key=c.group + "/" + c.user + "/" + mid,
    )
    return {"id": mid, "upload_path": "/v1/media/" + mid + "/content"}


@api.put("/media/{mid}/content")
async def upload(mid: str, request: Request):
    with Session(request.app.state.engine) as db, db.begin():
        c = Context(request, db)
        row = c.local(d.media, mid, owner_id=c.user)
        if request.headers.get("content-type", "").split(";")[0] != row["mime"]:
            fail(422, "invalid_media_type")
        payload = bytearray()
        async for chunk in request.stream():
            if len(payload) + len(chunk) > row["size"]:
                fail(413, "media_too_large")
            payload.extend(chunk)
        storage.persist(c.settings, row, bytes(payload))
        return {
            "data": {"id": mid, "status": "uploaded"},
            "version": None,
            "request_id": request.state.rid,
        }


@api.get("/media/{mid}/content")
def download(mid: str, request: Request):
    with Session(request.app.state.engine) as db, db.begin():
        c = Context(request, db)
        row = c.local(d.media, mid, owner_id=c.user)
        return Response(
            storage.read(c.settings, row),
            media_type=row["mime"],
            headers={"Cache-Control": "no-store", "Content-Disposition": "attachment"},
        )


@get("/media/{mid}/read-url", "leader", "member", "operator")
def media_url(c):
    return storage.signed(c.settings, c.local(d.media, c.params["mid"], owner_id=c.user))


@post("/speech/transcribe", s.Transcribe, "leader", "member", "operator")
def transcribe(c, b):
    row = c.local(d.media, b.media_id, owner_id=c.user)
    if not row["mime"].startswith("audio/"):
        fail(422, "audio_required")
    raw = storage.read(c.settings, row)
    return {
        "transcript": language.transcribe(raw, row["mime"], b.language),
        "provider": "sarvam",
        "confirmed": False,
    }


@post("/speech/speak", s.Speak, "leader", "member", "buyer", "operator")
def speak(c, b):
    return {
        "audio": language.speak(b.text, b.language),
        "mime": "audio/wav",
        "provider": "sarvam",
    }
