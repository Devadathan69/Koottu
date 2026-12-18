"""Exercise real configured providers on staging with an explicitly supplied voice note."""

import argparse
import base64
import getpass
from pathlib import Path
from uuid import uuid4
import httpx


def main():
    p = argparse.ArgumentParser(
        description="Uploads a test recording, previews the extracted facts without creating an order, and synthesizes a short confirmation."
    )
    p.add_argument("origin")
    p.add_argument("recording", type=Path)
    p.add_argument("--language", choices=["ml", "hi", "en", "ta", "kn", "te"], required=True)
    p.add_argument("--title", help="Use only to keep a visible staging draft after transcription.")
    p.add_argument("--expected-date", help="Optional expected delivery day in YYYY-MM-DD format.")
    p.add_argument("--expected-quantity", type=int, required=True)
    p.add_argument("--expected-price-paise", type=int, required=True)
    p.add_argument("--spoken-text", required=True)
    p.add_argument("--audio-output", type=Path, required=True)
    args = p.parse_args()
    if not args.origin.startswith("https://"):
        p.error("An HTTPS staging origin is required.")
    if args.audio_output.exists():
        p.error("Choose a new output WAV.")
    raw = args.recording.read_bytes()
    if raw[:4] != b"RIFF" or raw[8:12] != b"WAVE":
        p.error("Supply your actual PCM WAV recording.")
    with httpx.Client(
        base_url=args.origin.rstrip("/"), timeout=60, follow_redirects=False
    ) as client:
        health = client.get("/health")
        health.raise_for_status()
        cfg = client.get("/v1/config")
        cfg.raise_for_status()
        if health.json()["environment"] != "staging" or cfg.json()["data"]["demo"] is not False:
            raise SystemExit("This command runs only on an isolated, live staging deployment.")
        token = getpass.getpass("Verified staging leader access token (hidden): ").strip()
        client.headers["Authorization"] = "Bearer " + token

        def command(path, body):
            r = client.post("/v1" + path, json=body, headers={"Idempotency-Key": str(uuid4())})
            if r.status_code != 200:
                raise SystemExit(
                    f"{path}: HTTP {r.status_code}, request {r.headers.get('X-Request-ID', 'unavailable')}"
                )
            return r.json()["data"]

        media = command("/media/upload-intent", {"mime": "audio/wav", "size": len(raw)})
        upload = client.put(
            media["upload_path"], content=raw, headers={"Content-Type": "audio/wav"}
        )
        upload.raise_for_status()
        heard = command("/speech/transcribe", {"language": args.language, "media_id": media["id"]})
        if heard.get("provider") != "sarvam" or not heard.get("transcript"):
            raise SystemExit("No Sarvam transcript.")
        if args.title:
            draft = command(
                "/orders", {"title": args.title, "source": heard["transcript"], "media_id": media["id"]}
            )
            extracted = command(
                "/orders/" + draft["id"] + "/extract",
                {"expected_version": draft["version"], "language": args.language},
            )
        else:
            extracted = command(
                "/orders/intake/preview", {"source": heard["transcript"], "language": args.language}
            )
        if extracted.get("provider") != "configured_llm" or (
            extracted.get("quantity"),
            extracted.get("unit_price_paise"),
        ) != (args.expected_quantity, args.expected_price_paise) or (
            args.expected_date and extracted.get("due") != args.expected_date
        ) or extracted.get("requires_confirmation") is not True:
            raise SystemExit(
                "The extracted fields differ from the known recording or require a review of the approval flag."
            )
        response = command("/speech/speak", {"language": args.language, "text": args.spoken_text})
        audio = base64.b64decode(response["audio"], validate=True)
        if response.get("provider") != "sarvam" or audio[:4] != b"RIFF" or audio[8:12] != b"WAVE":
            raise SystemExit("Expected a genuine WAV from Sarvam.")
        with args.audio_output.open("xb") as out:
            out.write(audio)
        print("Real-provider requests succeeded.", "Draft saved." if args.title else "No order created.")
        print(
            "Listen to the private output and have a native speaker verify the transcript, corrections and meaning."
        )


if __name__ == "__main__":
    main()
