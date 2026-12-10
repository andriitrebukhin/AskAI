#!/usr/bin/env python3
"""Ask AI companion: connects the Ask AI World of Warcraft addon to Claude or ChatGPT.

Game -> companion: the addon draws the question as a black/white grid and takes a
screenshot. This script watches the Screenshots folder, decodes the grid and
deletes the screenshot.

Companion -> game: when an answer is ready (and WoW is the front app) this script
presses Ctrl+Option+Shift+F9. The addon focuses a hidden text box and confirms
with a tiny "ready" screenshot, then this script pastes the answer into it with
Cmd+V and restores your clipboard.

Claude is reached through the Anthropic API when credentials are set up (see
README.md), otherwise through the Claude Code CLI (`claude`) and its login.
ChatGPT ("provider": "openai") is reached through the OpenAI API with an API key.
"""

import base64
import collections
import json
import os
import queue
import shutil
import struct
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
GAME_DIR = os.path.abspath(os.path.join(HERE, "..", "..", "..", ".."))
WOW_BUNDLE_ID = "com.blizzard.worldofwarcraft"

COLS = 200  # data columns in the grid; must match Beacon.lua
HEADER = 12
KIND_QUESTION, KIND_READY, KIND_PING = 1, 2, 3
IMAGE_EXTENSIONS = (".jpg", ".jpeg", ".png", ".tga", ".bmp")
RECENT_MESSAGE_WINDOW = 120  # seconds before start-up within which screenshots are still read

DEFAULT_CONFIG = {
    "provider": "claude",       # claude | openai (ChatGPT)
    "backend": "auto",          # auto | api | cli
    "model": "claude-opus-5-5",
    "effort": "medium",         # low | medium | high
    "answer_length": "normal",  # short | normal | detailed
    "instructions": "",         # your own preferences for the answers, in plain words
    "api_key": "",              # optional; ANTHROPIC_API_KEY or `ant auth login` also work
    "openai_api_key": "",       # for ChatGPT; OPENAI_API_KEY also works
    "openai_model": "gpt-6.2-astra",
    "screenshots_dir": "",      # default: <game folder>/Screenshots
    "max_turns": 20,            # start a fresh conversation after this many questions
}

ANSWER_LENGTHS = {
    "short": "Be very brief: give the answer in 1 to 3 short lines, with no preamble and no reasoning unless the player asks for it. Go longer only when the player explicitly asks for details or a guide.",
    "normal": "Be brief: lead with the answer, usually 2 to 6 short lines. Go longer only when the player asks for a guide or step-by-step help.",
    "detailed": "Lead with the answer, then explain the reasoning and add useful tips, up to about 15 short lines. Go longer when the player asks for a guide or step-by-step help.",
}

BASE_PROMPT = """You are a World of Warcraft expert answering questions in the player's in-game chat window (the "Ask AI" tab).

The game is the "WoW Forever" client: classic-era (vanilla-style) content on a modern client, which may differ from the original game in places. Questions can come with:
- <character>: the player's character as read from the game right now (level, race, class, talents, gear, stats, quest log). It is sent again whenever it changes.
- Details of every item or quest the player linked, read from the in-game tooltips and quest log. Items they would replace are listed as "Currently equipped".
Trust this game data over your memory when the two disagree. If you are not sure something applies to this version, say so in a few words.

How to answer:
- Plain text only. The chat window cannot show Markdown: no asterisks, # headings, tables or code blocks. Short lines; a line starting with "- " is fine for a list.
- {LENGTH}
- Write item, quest, spell and talent names exactly as the game spells them, in square brackets like [Name], so the chat can make them clickable.
- Gear: weigh the stats for this character's class, talents and level, and give a clear recommendation.
- Quests: give concrete directions - where to go (zone, landmarks, rough coordinates if you know them), what to kill or collect, and useful tips.
- Talents: recommend specific next points for this character's build and level.
- Reply in the language the player wrote in."""


def system_prompt(config):
    """The instructions sent to the AI, built from the settings."""
    rule = ANSWER_LENGTHS.get(config.get("answer_length"), ANSWER_LENGTHS["normal"])
    prompt = BASE_PROMPT.replace("{LENGTH}", rule)
    extra = str(config.get("instructions") or "").strip()
    if extra:
        prompt += ("\n\nThe player's own preferences. Follow them over the defaults above, "
                   "but always keep to plain text:\n" + extra)
    return prompt


def log(message):
    print(time.strftime("%H:%M:%S"), message, flush=True)


def load_config():
    config = dict(DEFAULT_CONFIG)
    path = os.path.join(HERE, "config.json")
    if os.path.exists(path):
        with open(path, encoding="utf-8") as f:
            config.update(json.load(f))
    return config


# ---------------------------------------------------------------------------
# Reading the grid from a screenshot
# ---------------------------------------------------------------------------

class Bitmap:
    """Loads any image macOS can read (via sips) and gives pixel brightness."""

    def __init__(self, path):
        fd, tmp = tempfile.mkstemp(suffix=".bmp")
        os.close(fd)
        try:
            subprocess.run(["sips", "-s", "format", "bmp", path, "--out", tmp],
                           check=True, capture_output=True)
            with open(tmp, "rb") as f:
                data = f.read()
        finally:
            os.unlink(tmp)
        if data[:2] != b"BM":
            raise ValueError("not a bitmap")
        offset = struct.unpack_from("<I", data, 10)[0]
        header_size = struct.unpack_from("<I", data, 14)[0]
        width, height = struct.unpack_from("<ii", data, 18)
        bpp = struct.unpack_from("<H", data, 28)[0]
        compression = struct.unpack_from("<I", data, 30)[0]
        if bpp not in (24, 32):
            raise ValueError(f"unsupported bitmap depth {bpp}")
        channels = (0, 1, 2)  # B, G, R for plain bitmaps
        if bpp == 32 and compression in (3, 6) and header_size >= 52:
            masks = struct.unpack_from("<III", data, 54)
            channels = tuple(m.bit_length() // 8 - 1 for m in masks)
        self.data = data
        self.offset = offset
        self.width = width
        self.height = abs(height)
        self.top_down = height < 0
        self.step = bpp // 8
        self.stride = (width * bpp + 31) // 32 * 4
        self.channels = channels

    def lum(self, x, y):
        row = y if self.top_down else self.height - 1 - y
        i = self.offset + row * self.stride + x * self.step
        d, (a, b, c) = self.data, self.channels
        return (d[i + a] + d[i + b] + d[i + c]) / 3


def runs(values):
    """Splits a sequence of booleans into (start, length, value) runs."""
    out = []
    start = 0
    for i in range(1, len(values) + 1):
        if i == len(values) or values[i] != values[start]:
            out.append((start, i - start, values[start]))
            start = i
    return out


def timing_centres(values, expected, cell, limit=None):
    """Centres of the alternating white/black timing cells at the start of a line."""
    centres = []
    for index, (start, length, white) in enumerate(runs(values)):
        if white != (index % 2 == 0):
            break
        if not (0.5 * cell <= length <= 1.6 * cell):
            # The run after the last timing cell merges with the black margin.
            break
        centres.append(start + length / 2)
        if limit and len(centres) == limit:
            break
    return centres if len(centres) >= expected else None


def decode_grid(bitmap, threshold=128):
    """Returns (kind, id, payload) if the image carries an Ask AI grid, else None."""
    bm = bitmap
    if bm.width < 50 or bm.height < 20 or bm.lum(1, 1) < threshold:
        return None
    # Size of the top-left (white) cell.
    cell_w = next((x for x in range(min(bm.width, 64)) if bm.lum(x, 1) < threshold), None)
    cell_h = next((y for y in range(min(bm.height, 64)) if bm.lum(1, y) < threshold), None)
    if not cell_w or not cell_h or cell_w < 2 or cell_h < 2:
        return None

    y0 = cell_h // 2
    row = [bm.lum(x, y0) > threshold for x in range(min(bm.width, int(cell_w * (COLS + 4))))]
    col_x = timing_centres(row, COLS + 1, cell_w, limit=COLS + 1)
    if not col_x:
        return None
    x0 = cell_w // 2
    column = [bm.lum(x0, y) > threshold for y in range(bm.height)]
    row_y = timing_centres(column, 2, cell_h)
    if not row_y:
        return None

    # Refine the threshold from the timing cells.
    whites = [bm.lum(int(x), y0) for x in col_x[0::2]]
    blacks = [bm.lum(int(x), y0) for x in col_x[1::2]]
    threshold = (sum(whites) / len(whites) + sum(blacks) / len(blacks)) / 2

    capacity = (len(row_y) - 1) * COLS // 8

    def read(count):
        out = bytearray()
        bit_index = 0
        value = 0
        for r in row_y[1:]:
            for x in col_x[1:]:
                value = value * 2 + (1 if bm.lum(int(x), int(r)) > threshold else 0)
                bit_index += 1
                if bit_index % 8 == 0:
                    out.append(value)
                    value = 0
                    if len(out) == count:
                        return bytes(out)
        return bytes(out)

    if capacity < HEADER:
        return None
    head = read(HEADER)
    if head[:3] != b"AI\x01":
        return None
    kind = head[3]
    msg_id, length, checksum = struct.unpack(">HHI", head[4:12])
    if HEADER + length > capacity:
        return None
    frame = read(HEADER + length)
    payload = frame[HEADER:]
    if zlib.adler32(payload) != checksum:
        log("Found an Ask AI screenshot but it did not decode cleanly (checksum).")
        return None
    return kind, msg_id, payload


def decode_file(path):
    return decode_grid(Bitmap(path))


# ---------------------------------------------------------------------------
# Talking to the game: keys, clipboard
# ---------------------------------------------------------------------------

PERMISSION_HELP = """
macOS blocked the key presses. Give the app you run this from (e.g. Terminal) permission:
  System Settings > Privacy & Security > Accessibility > turn on Terminal
and allow it to control "System Events" if asked. Then restart this companion.
"""
permission_warned = False


def osascript(script):
    global permission_warned
    result = subprocess.run(["osascript", "-e", script], capture_output=True, text=True)
    if result.returncode != 0:
        if not permission_warned:
            permission_warned = True
            log("Key press failed: " + result.stderr.strip())
            print(PERMISSION_HELP, flush=True)
        return False
    return True


def wow_is_front():
    front = subprocess.run(["lsappinfo", "front"], capture_output=True, text=True).stdout.strip()
    if not front:
        return False
    info = subprocess.run(["lsappinfo", "info", "-only", "bundleid", front],
                          capture_output=True, text=True).stdout
    return WOW_BUNDLE_ID in info


def press_hotkey():
    # F9 is key code 101. The addon binds ALT-CTRL-SHIFT-F9.
    return osascript('tell application "System Events" to key code 101 using {control down, option down, shift down}')


def paste(text):
    previous = subprocess.run(["pbpaste"], capture_output=True).stdout
    subprocess.run(["pbcopy"], input=text.encode("utf-8"), check=True)
    ok = osascript('tell application "System Events" to key code 9 using command down')  # Cmd+V

    def restore():
        time.sleep(1.0)
        current = subprocess.run(["pbpaste"], capture_output=True).stdout
        if current == text.encode("utf-8"):
            subprocess.run(["pbcopy"], input=previous)

    threading.Thread(target=restore, daemon=True).start()
    return ok


def encode_reply(msg_id, status, body):
    raw = f"{msg_id}\n{status}\n{body}".encode("utf-8")
    return "#AAI1#" + base64.b64encode(raw).decode("ascii") + "#END"


class Delivery:
    """Hands answers to the game one at a time: hotkey, wait for 'ready', paste."""

    def __init__(self):
        self.outbox = collections.deque()
        self.lock = threading.Lock()
        self.state = "idle"
        self.ready = False
        self.next_try = 0.0
        self.deadline = 0.0

    def push(self, payload):
        with self.lock:
            self.outbox.append(payload)

    def busy(self):
        return bool(self.outbox) or self.state != "idle"

    def on_ready(self):
        self.ready = True

    def step(self):
        now = time.time()
        if self.state == "idle":
            if not self.outbox or now < self.next_try:
                return
            if not wow_is_front():
                self.next_try = now + 1.0
                return
            self.ready = False
            if not press_hotkey():
                self.next_try = now + 10.0
                return
            self.state, self.deadline = "waiting", now + 4.0
        elif self.state == "waiting":
            if self.ready:
                self.state = "idle"
                if wow_is_front():
                    with self.lock:
                        payload = self.outbox[0]
                    if paste(payload):
                        with self.lock:
                            self.outbox.popleft()
                        log("Answer delivered.")
                        self.next_try = now + 1.0
                        return
                self.next_try = now + 2.0
            elif now > self.deadline:
                # Busy typing, in combat, or the game missed the key: try again.
                self.state = "idle"
                self.next_try = now + 2.0


# ---------------------------------------------------------------------------
# Talking to the AI
# ---------------------------------------------------------------------------

class Conversation:
    def __init__(self):
        self.reset()

    def reset(self):
        self.api_messages = []   # Anthropic API history, assistant content kept as returned
        self.cli_turns = []      # (speaker, text) pairs for the CLI backend
        self.openai_input = []   # plain user and assistant messages for the OpenAI API
        self.context = None
        self.turns = 0


class ApiBackend:
    name = "Anthropic API"

    def __init__(self, config):
        import anthropic
        self.anthropic = anthropic
        key = config.get("api_key") or None
        self.client = anthropic.Anthropic(api_key=key) if key else anthropic.Anthropic()
        self.model = config["model"]
        self.effort = config["effort"]
        self.system = system_prompt(config)

    def ask(self, conversation, text):
        anthropic = self.anthropic
        conversation.api_messages.append({"role": "user", "content": text})
        try:
            response = self.client.beta.messages.create(
                model=self.model,
                max_tokens=16000,
                system=self.system,
                output_config={"effort": self.effort},
                betas=["server-side-fallback-2026-07-01"],
                fallbacks="default",
                messages=conversation.api_messages,
            )
        except anthropic.AuthenticationError:
            conversation.api_messages.pop()
            raise RuntimeError("Claude rejected the API credentials. Check your API key or run `ant auth login`.")
        except anthropic.RateLimitError:
            conversation.api_messages.pop()
            raise RuntimeError("Claude is rate limited right now. Try again in a minute.")
        except anthropic.APIStatusError as e:
            conversation.api_messages.pop()
            raise RuntimeError(f"Claude API error {e.status_code}: {e.message}")
        except anthropic.APIConnectionError:
            conversation.api_messages.pop()
            raise RuntimeError("Could not reach Claude. Check the internet connection.")
        if response.stop_reason == "refusal":
            conversation.api_messages.pop()
            raise RuntimeError("Claude declined to answer that one.")
        conversation.api_messages.append({"role": "assistant", "content": response.content})
        return "".join(block.text for block in response.content if block.type == "text").strip()


class CliBackend:
    name = "Claude Code CLI"

    def __init__(self, config, path):
        self.path = path
        self.model = config["model"]
        self.effort = config["effort"]
        self.system = system_prompt(config)
        self.workdir = tempfile.mkdtemp(prefix="askai-")

    def ask(self, conversation, text):
        conversation.cli_turns.append(("player", text))
        if len(conversation.cli_turns) == 1:
            prompt = text
        else:
            parts = [f"<{speaker}>\n{said}\n</{speaker}>" for speaker, said in conversation.cli_turns]
            prompt = ("Our conversation so far, oldest first:\n\n" + "\n\n".join(parts) +
                      "\n\nAnswer the player's last message.")
        command = [self.path, "-p", "--model", self.model, "--effort", self.effort,
                   "--system-prompt", self.system, "--tools", "", "--no-session-persistence",
                   "--output-format", "text"]
        result = subprocess.run(command, input=prompt, capture_output=True, text=True,
                                cwd=self.workdir, timeout=300)
        answer = result.stdout.strip()
        if result.returncode != 0 or not answer:
            conversation.cli_turns.pop()
            detail = (result.stderr.strip() or answer or "no output").splitlines()[0]
            if "auth" in detail.lower() or "login" in detail.lower():
                detail += " - open Terminal, run `claude` and sign in with /login."
            raise RuntimeError("Claude Code: " + detail)
        conversation.cli_turns.append(("assistant", answer))
        return answer


class OpenAIBackend:
    """ChatGPT through the OpenAI Responses API. Nothing is stored at OpenAI
    (`store: false`); the conversation is resent as plain messages each time."""
    name = "OpenAI API"

    def __init__(self, config):
        self.key = config.get("openai_api_key") or os.environ.get("OPENAI_API_KEY")
        if not self.key:
            sys.exit('ChatGPT needs an OpenAI API key: set "openai_api_key" in config.json or OPENAI_API_KEY.')
        self.model = config["openai_model"]
        self.effort = config["effort"]
        self.system = system_prompt(config)

    def ask(self, conversation, text):
        conversation.openai_input.append({"role": "user", "content": text})
        body = {
            "model": self.model,
            "instructions": self.system,
            "input": conversation.openai_input,
            "reasoning": {"effort": self.effort},
            "max_output_tokens": 16000,
            "store": False,
        }
        request = urllib.request.Request(
            "https://api.openai.com/v1/responses", data=json.dumps(body).encode("utf-8"), method="POST",
            headers={"Content-Type": "application/json", "Authorization": f"Bearer {self.key}"})
        try:
            with urllib.request.urlopen(request, timeout=300) as response:
                data = json.load(response)
        except urllib.error.HTTPError as e:
            conversation.openai_input.pop()
            try:
                detail = json.load(e).get("error", {}).get("message") or "no details"
            except Exception:
                detail = "no details"
            if e.code == 401:
                raise RuntimeError("OpenAI rejected the API key. Check openai_api_key in config.json.")
            if e.code == 429:
                raise RuntimeError(f"ChatGPT is rate limited or out of credit: {detail}")
            raise RuntimeError(f"OpenAI API error {e.code}: {detail}")
        except (urllib.error.URLError, TimeoutError, OSError):
            conversation.openai_input.pop()
            raise RuntimeError("Could not reach ChatGPT. Check the internet connection.")
        parts = [part for item in data.get("output") or [] if item.get("type") == "message"
                 for part in item.get("content") or []]
        answer = "".join(p.get("text", "") for p in parts if p.get("type") == "output_text").strip()
        if not answer:
            conversation.openai_input.pop()
            if any(p.get("type") == "refusal" for p in parts):
                raise RuntimeError("ChatGPT declined to answer that one.")
            reason = (data.get("incomplete_details") or {}).get("reason")
            raise RuntimeError(f"ChatGPT stopped before answering ({reason})." if reason
                               else "ChatGPT sent an empty reply.")
        conversation.openai_input.append({"role": "assistant", "content": answer})
        return answer


def make_backend(config):
    if config.get("provider") == "openai":
        return OpenAIBackend(config)
    choice = config["backend"]
    have_sdk = True
    try:
        import anthropic  # noqa: F401
    except ImportError:
        have_sdk = False
    has_credentials = bool(config.get("api_key") or os.environ.get("ANTHROPIC_API_KEY")
                           or os.environ.get("ANTHROPIC_AUTH_TOKEN")
                           or os.path.isdir(os.path.expanduser("~/.config/anthropic")))
    cli = shutil.which("claude") or next(
        (p for p in [os.path.expanduser("~/.local/bin/claude"), "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
         if os.path.exists(p)), None)

    if choice == "api" or (choice == "auto" and have_sdk and has_credentials):
        if not have_sdk:
            sys.exit("The Anthropic SDK is not installed. Run:  python3 -m pip install anthropic")
        return ApiBackend(config)
    if cli and choice in ("auto", "cli"):
        return CliBackend(config, cli)
    sys.exit("No way to reach Claude: install the Anthropic SDK and set up credentials, "
             "or install Claude Code (`claude`). See README.md.")


class Brain:
    """Answers questions one at a time on a background thread."""

    def __init__(self, backend, delivery, max_turns):
        self.backend = backend
        self.delivery = delivery
        self.max_turns = max_turns
        self.conversations = {}
        self.jobs = queue.Queue()
        threading.Thread(target=self.run, daemon=True).start()

    def submit(self, msg_id, payload):
        self.jobs.put((msg_id, payload))

    def run(self):
        while True:
            msg_id, payload = self.jobs.get()
            try:
                body = self.answer(payload)
                reply = encode_reply(msg_id, "ok", body)
            except Exception as e:  # report every failure in game
                log(f"Error: {e}")
                reply = encode_reply(msg_id, "error", str(e))
            self.delivery.push(reply)

    def answer(self, payload):
        fields = payload.decode("utf-8", "replace").split("\x1f")
        fields += [""] * (4 - len(fields))
        who, flags, question, character = fields[:4]
        conversation = self.conversations.setdefault(who, Conversation())
        if "reset" in flags or conversation.turns >= self.max_turns:
            conversation.reset()
        text = question
        if character and character != conversation.context:
            text = f"<character>\n{character}\n</character>\n\n{question}"
        log(f"{who} asks: {question.splitlines()[0][:120]}")
        started = time.time()
        answer = self.backend.ask(conversation, text)
        if character:
            conversation.context = character   # only once it has really been sent
        conversation.turns += 1
        log(f"Answered in {time.time() - started:.1f}s.")
        return answer


# ---------------------------------------------------------------------------
# Main loop
# ---------------------------------------------------------------------------

class ScreenshotWatcher:
    def __init__(self, folder):
        self.folder = folder
        # Screenshots taken shortly before start-up may be questions asked while
        # the companion was not running yet: only older ones are skipped.
        cutoff = time.time() - RECENT_MESSAGE_WINDOW
        self.seen = set()
        for name in self.list():
            try:
                if os.path.getmtime(os.path.join(folder, name)) < cutoff:
                    self.seen.add(name)
            except OSError:
                pass
        self.pending = {}  # name -> (size, attempts)

    def list(self):
        try:
            return [e.name for e in os.scandir(self.folder)
                    if e.is_file() and e.name.lower().endswith(IMAGE_EXTENSIONS)]
        except FileNotFoundError:
            return []

    def poll(self):
        """Yields (path, decoded) for new screenshots that carry a message."""
        for name in self.list():
            if name in self.seen:
                continue
            path = os.path.join(self.folder, name)
            try:
                size = os.path.getsize(path)
            except OSError:
                continue
            last_size, attempts = self.pending.get(name, (-1, 0))
            if size == 0 or size != last_size:
                self.pending[name] = (size, attempts)  # still being written
                continue
            try:
                decoded = decode_file(path)
                readable = True
            except Exception:
                decoded, readable = None, False  # probably not fully written yet
            if readable or attempts >= 3:
                self.seen.add(name)
                self.pending.pop(name, None)
                if decoded:
                    yield path, decoded
            else:
                self.pending[name] = (size, attempts + 1)


def main():
    config = load_config()
    folder = config["screenshots_dir"] or os.path.join(GAME_DIR, "Screenshots")
    backend = make_backend(config)
    delivery = Delivery()
    brain = Brain(backend, delivery, int(config["max_turns"]))
    watcher = ScreenshotWatcher(folder)

    log(f"Ask AI companion running - {backend.name}, model {backend.model}.")
    log(f"Watching {folder}")
    log("Keep this window open while you play. In game, try /ai test. Ctrl+C to quit.")

    while True:
        for path, (kind, msg_id, payload) in watcher.poll():
            try:
                os.remove(path)  # our own grid screenshot, not one of yours
            except OSError:
                pass
            if kind == KIND_QUESTION:
                brain.submit(msg_id, payload)
            elif kind == KIND_READY:
                delivery.on_ready()
            elif kind == KIND_PING:
                log("Test message received from the game.")
                delivery.push(encode_reply(msg_id, "ok", "The bridge works. Ask away!"))
        delivery.step()
        time.sleep(0.05 if delivery.busy() or watcher.pending else 0.2)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
