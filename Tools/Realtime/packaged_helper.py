"""Entry point for the optional frozen macOS media helper.

Only the selected command is imported. Quick scroll should not pay for
WebRTC setup, and the bridge never needs the speech model on disk.
"""
import asyncio
import sys


async def check_media():
    """Exercise the frozen extension modules without a provider, key or mic."""
    import base64
    import json
    import ssl

    import av
    from PIL import Image
    from bridge import Bridge, FrameSelector, OpenRouterSocket

    class Sink:
        packet = None

        async def send(self, text):
            self.packet = json.loads(text)

    ssl.create_default_context(cafile="/etc/ssl/cert.pem")
    sink = Sink()
    adapter = OpenRouterSocket(sink)
    audio = base64.b64encode(bytes(640)).decode("ascii")
    await adapter.send(json.dumps({"realtimeInput": {"audio": {"data": audio}}}))
    if sink.packet["type"] != "input_audio_buffer.append" or not sink.packet["audio"]:
        raise RuntimeError("PCM conversion failed")
    image = Image.new("RGB", (320, 240), "navy")
    packet = FrameSelector().encode(av.VideoFrame.from_image(image))
    if not packet or not packet.startswith(b"\xff\xd8"):
        raise RuntimeError("JPEG conversion failed")
    bridge = Bridge()
    try:
        bridge.pc.createDataChannel("bibbles")
        bridge.pc.addTransceiver("video", direction="sendonly")
        offer = await bridge.pc.createOffer()
        if "m=video" not in offer.sdp or "m=application" not in offer.sdp:
            raise RuntimeError("WebRTC offer failed")
    finally:
        await bridge.close()
    print("BibblesMedia ready", flush=True)


def main():
    args = sys.argv[1:]
    if args == ["bridge"]:
        import bridge
        try:
            asyncio.run(bridge.main())
        except Exception:
            # Same fixed failure category as the source helper. Never echo
            # the signaling payload or provider errors into stderr.
            return 51
    elif args in (["quick"], ["quick", "start"]):
        del sys.argv[1]
        import quick_scroll  # noqa: F401  # the decoder runs on import
    elif args == ["self-test"]:
        asyncio.run(check_media())
    else:
        return 64
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
