"""Qwen 3.8 Omni Flash Realtime through EmpirioLabs (OpenAI Realtime-style events).

Differences from OpenRouter: audio goes in at 16 kHz as-is, and window frames go
in as input_image_buffer.append events (an image inside a conversation item is
rejected). Replies are text only, so nothing is spoken or billed as audio output.
"""
import base64
import json

from openrouter import OpenRouterSocket

MODEL = 'qwen3-8-omni-flash-realtime'
ENDPOINT = 'wss://api.empiriolabs.ai/v1/realtime?model=' + MODEL


class QwenSocket(OpenRouterSocket):
    def __init__(self, socket):
        super().__init__(socket)
        self.sent_audio = False

    async def send(self, raw):
        message = json.loads(raw)
        if 'setup' in message:
            setup = message['setup']
            function = setup['tools'][0]['functionDeclarations'][0]
            event = {'type': 'session.update', 'session': {
                'modalities': ['text'],
                'instructions': setup['systemInstruction']['parts'][0]['text'],
                'input_audio_format': 'pcm16',
                'turn_detection': {'type': 'server_vad'},
                # Same frames, about a quarter of the input tokens.
                'video_representation_compact': 'normal',
                'tools': [{'type': 'function', **function}],
            }}
        elif 'toolResponse' in message:
            await super().send(raw)
            return
        else:
            media = message['realtimeInput']
            if 'video' in media:
                # Frames are only accepted once audio has started.
                if not self.sent_audio:
                    return
                self.sequence += 1
                event = {'type': 'input_image_buffer.append', 'image': media['video']['data']}
            elif 'audio' in media:
                self.sent_audio = True
                event = {'type': 'input_audio_buffer.append', 'audio': media['audio']['data']}
            elif media.get('audioStreamEnd'):
                # Half a second of 16 kHz silence lets server VAD close the turn.
                event = {'type': 'input_audio_buffer.append', 'audio': base64.b64encode(bytes(16000)).decode('ascii')}
            else:
                raise ValueError('unsupported media')
        await self.socket.send(json.dumps(event))
