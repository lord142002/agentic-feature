"""Test-only provider. Use real DTLS, SCTP, RTP, decoding and resampling."""
import asyncio
import base64
import io
import json
import sys
from pathlib import Path

from PIL import Image

sys.path.insert(0, str(Path(__file__).parent))
import bridge


class Model:
    def __init__(self):
        self.replies = asyncio.Queue()
        self.images = 0
        self.audio = 0
        self.ack = False

    async def send(self, payload):
        data = json.loads(payload)
        if "setup" in data:
            assert data["setup"]["inputAudioTranscription"] == {}
            return
        if "toolResponse" in data:
            self.ack = data["toolResponse"]["functionResponses"][0]["response"]["submitted"]
            return
        event = data["realtimeInput"]
        if "video" in event:
            image = Image.open(io.BytesIO(base64.b64decode(event["video"]["data"])))
            assert image.size == (320, 240)
            self.images += 1
        if "audio" in event:
            assert base64.b64decode(event["audio"]["data"]) == bytes([7]) * 640
            self.audio += 1
            if self.audio == 2 and self.images:
                self.replies.put_nowait({"serverContent": {"inputTranscription": {"text": "Find Share"}}})
                self.replies.put_nowait({"toolCall": {"functionCalls": [
                    {"id": "one", "name": "point", "args": {"label": "Share"}}
                ]}})
        if self.images >= 2 and self.ack and self.audio >= 3 and not hasattr(self, "verified"):
            self.verified = True
            self.replies.put_nowait({"serverContent": {"inputTranscription": {"text": " while speaking"}}})
        if event.get("audioStreamEnd"):
            assert self.verified

    async def recv(self):
        return '{"setupComplete": {}}'

    async def __aiter__(self):
        while True:
            yield json.dumps(await self.replies.get())


async def simulate(self, key):
    assert key == "fixture"
    await self.run_model(Model())


bridge.Bridge.connect_model = simulate
asyncio.run(bridge.main())
