"""Offline checks for opening the provider connection without replaying media."""
import ssl
import json
import unittest
from unittest.mock import AsyncMock, patch

import bridge
from PIL import Image
from types import SimpleNamespace


class FrameSelectorTests(unittest.TestCase):
    def frame(self, level, width=400):
        return SimpleNamespace(to_image=lambda: Image.new("RGB", (width, 300), (level, 30, 60)))

    def test_accumulated_drift_and_resize(self):
        selector = bridge.FrameSelector()
        self.assertIsNotNone(selector.encode(self.frame(20)))
        self.assertIsNone(selector.encode(self.frame(24)))
        self.assertIsNotNone(selector.encode(self.frame(28)))
        self.assertIsNotNone(selector.encode(self.frame(28, 450)))

    def test_periodic_full_check_and_small_change(self):
        selector = bridge.FrameSelector()
        same = self.frame(50)
        first = selector.encode(same)
        for _ in range(5):
            self.assertIsNone(selector.encode(same))
        self.assertEqual(selector.encode(same), first)
        image = same.to_image()
        image.paste((245, 245, 245), (200, 100, 208, 104))
        self.assertIsNotNone(selector.encode(SimpleNamespace(to_image=lambda: image)))


class ConnectionTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.peer = bridge.Bridge()
        self.peer.run_model = AsyncMock()
        self.addAsyncCleanup(self.peer.close)

    async def test_open_timeout_retries_once(self):
        socket = AsyncMock()
        socket.recv.return_value = '{"type":"session.updated"}'
        with patch.object(bridge, "connect", AsyncMock(side_effect=[TimeoutError(), socket])) as dial:
            await self.peer.connect_model("fixture")
            self.assertEqual(dial.await_count, 2)
            self.peer.run_model.assert_awaited_once()
            socket.close.assert_awaited_once()

    async def test_failures_are_bounded(self):
        for failure, count in [(TimeoutError(), 2), (ssl.SSLError(), 1)]:
            with patch.object(bridge, "connect", AsyncMock(side_effect=failure)) as dial:
                with self.assertRaises(type(failure)):
                    await self.peer.connect_model("fixture")
                self.assertEqual(dial.await_count, count)
        self.peer.run_model.assert_not_awaited()

    async def test_no_replay_after_open(self):
        socket = AsyncMock()
        socket.recv.return_value = '{"type":"session.updated"}'
        self.peer.run_model.side_effect = TimeoutError()
        with patch.object(bridge, "connect", AsyncMock(return_value=socket)) as dial:
            with self.assertRaises(TimeoutError):
                await self.peer.connect_model("fixture")
            dial.assert_awaited_once()
            socket.close.assert_awaited_once()


class NativeAudioTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.peer = bridge.Bridge("google")
        self.addAsyncCleanup(self.peer.close)

    async def test_setup_uses_native_tools_without_transcription(self):
        socket = AsyncMock()
        socket.recv.return_value = '{"setupComplete":{}}'
        await self.peer.setup_model(socket)
        setup = json.loads(socket.send.await_args.args[0])["setup"]
        self.assertNotIn("inputAudioTranscription", setup)
        self.assertTrue(setup["realtimeInputConfig"]["automaticActivityDetection"]["disabled"])
        self.assertEqual(setup["tools"][0]["functionDeclarations"][0]["name"], "submit_voice_task")

    async def test_audio_flows_only_inside_the_framed_turn(self):
        socket = AsyncMock()
        packet = bytes(640)
        for message in (packet, "voiceStart", packet, "voiceEnd", packet, "voiceStart"):
            self.peer.receive(message)
        sender = bridge.asyncio.create_task(self.peer.send_audio(socket))
        await bridge.asyncio.sleep(0)
        sender.cancel()
        with self.assertRaises(bridge.asyncio.CancelledError):
            await sender
        events = [next(iter(json.loads(call.args[0])["realtimeInput"])) for call in socket.send.await_args_list]
        self.assertEqual(events, ["activityStart", "audio", "activityEnd"])

    async def test_only_one_goal_can_be_emitted_for_a_spoken_turn(self):
        command = {"id": "a", "name": "submit_voice_task", "args": {"goal": "Find the Next control"}}
        self.peer.native_turn = "recording"
        self.assertIsNone(self.peer.native_goal(command))
        self.peer.native_turn = "waiting"
        self.assertIsNone(self.peer.native_goal({**command, "args": {"goal": " "}}))
        self.assertIsNone(self.peer.native_goal({**command, "args": {"goal": "x" * 8193}}))
        self.assertIsNone(self.peer.native_goal({**command, "name": "point"}))
        socket = AsyncMock()
        socket.__aiter__.return_value = [json.dumps(event) for event in [
            {"toolCall": {"functionCalls": [command, {**command, "id": "b"}]}},
            {"serverContent": {"turnComplete": True}},
            {"toolCall": {"functionCalls": [{**command, "id": "c"}]}},
        ]]
        with patch.object(self.peer, "emit") as emit:
            await self.peer.receive_model(socket)
            self.assertEqual([call.args[0] for call in emit.call_args_list], ["voiceProgress", "voiceTask", "voiceTurnComplete", "error"])
        self.assertIsNone(self.peer.native_turn)


if __name__ == "__main__":
    unittest.main()
