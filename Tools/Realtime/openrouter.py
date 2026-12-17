"""Translate OpenRouter's Realtime events to the receiver's internal events."""
import base64
import json
import audioop

MODEL = 'google/gemini-3.8-live'
ENDPOINT = 'wss://openrouter.ai/api/alpha/realtime?model=google%2Fgemini-3.8-live'


class OpenRouterSocket:
    def __init__(self, socket):
        self.socket = socket
        self.resampler = None
        self.setup = False
        self.sequence = 0

    async def send(self, raw):
        message = json.loads(raw)
        if 'setup' in message:
            setup = message['setup']
            function = setup['tools'][0]['functionDeclarations'][0]
            event = {'type': 'session.update', 'session': {
                'modalities': ['text'],
                'instructions': setup['systemInstruction']['parts'][0]['text'],
                'input_audio_format': 'pcm16',
                'input_audio_transcription': {'model': 'whisper-1'},
                'turn_detection': {'type': 'server_vad'},
                'tools': [{'type': 'function', **function}],
            }}
        elif 'toolResponse' in message:
            for response in message['toolResponse']['functionResponses']:
                await self.socket.send(json.dumps({'type': 'conversation.item.create', 'item': {
                    'type': 'function_call_output', 'call_id': response['id'],
                    'output': json.dumps(response['response'])}}))
            return
        else:
            media = message['realtimeInput']
            if 'video' in media:
                self.sequence += 1
                event = {'type': 'conversation.item.create', 'item': {
                    'type': 'message', 'role': 'user',
                    'content': [{'type': 'input_image', 'image_url': 'data:image/jpeg;base64,' + media['video']['data']}]}}
            elif 'audio' in media:
                samples = base64.b64decode(media['audio']['data'], validate=True)
                converted, self.resampler = audioop.ratecv(samples, 2, 1, 16000, 24000, self.resampler)
                event = {'type': 'input_audio_buffer.append', 'audio': base64.b64encode(converted).decode('ascii')}
            elif media.get('audioStreamEnd'):
                # Server VAD commits the audio after a short silence. Explicit
                # commit can race a VAD commit and fail on an empty buffer.
                silence = base64.b64encode(bytes(24000)).decode('ascii')
                event = {'type': 'input_audio_buffer.append', 'audio': silence}
            else:
                raise ValueError('unsupported media')
        await self.socket.send(json.dumps(event))

    async def recv(self):
        while True:
            event = json.loads(await self.socket.recv())
            kind = event.get('type')
            if kind == 'error':
                code = (event.get('error') or {}).get('code', '')
                if code in ('input_audio_buffer_commit_empty', 'response_cancel_not_active'):
                    continue
                # Expose a fixed category only. Provider messages may contain
                # user text or credentials and never reach the UI or logs.
                safe = code if code in ('insufficient_quota', 'invalid_api_key', 'permission_denied', 'model_not_found') else 'provider_error'
                return json.dumps({'error': {'code': safe}})
            if kind == 'session.updated' and not self.setup:
                self.setup = True
                return '{"setupComplete": {}}'
            if kind in ('conversation.item.input_audio_transcription.delta',):
                return json.dumps({'serverContent': {'inputTranscription': {'text': event.get('delta', '')}}})
            if kind == 'conversation.item.input_audio_transcription.completed':
                return json.dumps({'serverContent': {'inputTranscription': {
                    'text': event.get('transcript', ''), 'finished': True}}})
            if kind == 'response.function_call_arguments.done':
                try:
                    arguments = json.loads(event.get('arguments', '{}'))
                except (ValueError, TypeError):
                    continue
                if not isinstance(arguments, dict) or not event.get('call_id') or not event.get('name'):
                    continue
                return json.dumps({'toolCall': {'functionCalls': [{
                    'id': event['call_id'], 'name': event['name'], 'args': arguments}]}})

    def __aiter__(self):
        return self

    async def __anext__(self):
        return await self.recv()
