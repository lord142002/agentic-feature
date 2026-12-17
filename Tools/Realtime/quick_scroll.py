"""One-shot offline decoder for the explicitly armed quick scroll control."""
import ctypes as c
import json
from pathlib import Path
import sys

root = (Path(sys.executable).resolve().parents[2] / "Resources"
        if getattr(sys, "frozen", False) else Path(__file__).parent)
lib = c.CDLL(str(root / "libvosk.dyld"))


def bind(name, result, *arguments):
    fn = getattr(lib, "vosk_" + name)
    fn.restype = result
    fn.argtypes = arguments
    return fn


ptr = c.c_void_p
bind("set_log_level", None, c.c_int)(-1)
model = bind("model_new", ptr, c.c_char_p)(bytes(root / "vosk-model-small-en-us-0.15"))
if not model:
    sys.exit(1)
directions = ("start",) if sys.argv[1:] == ["start"] else ("down", "up")
grammar = json.dumps([*directions, *(word + " and" for word in directions),
                      "stop", "wait", "cancel", "no", "[unk]"]).encode()
decoder = bind("recognizer_new_grm", ptr, ptr, c.c_float, c.c_char_p)(model, 16000, grammar)
if not decoder:
    sys.exit(1)
accept = bind("recognizer_accept_waveform", c.c_int, ptr, c.c_char_p, c.c_int)
partial = bind("recognizer_partial_result", c.c_char_p, ptr)
print("ready", flush=True)
previous = ""
while packet := sys.stdin.buffer.read(640):
    if len(packet) != 640:
        break
    state = accept(decoder, packet, len(packet))
    if state < 0:
        break
    if state == 1:
        break
    words = json.loads(partial(decoder))["partial"].strip()
    # Decoder hypotheses often start as unknown until a word boundary.
    if words in ("stop", "wait", "cancel", "no"):
        break
    if words not in directions and words not in tuple(word + " and" for word in directions):
        previous = ""
        continue
    words = words.split()[0]
    if words and words == previous:
        print(words, flush=True)
        break
    previous = words
