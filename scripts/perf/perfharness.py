#!/usr/bin/env python3
"""Interleaved (ABBA) measurement of two nshell binaries on a PTY.

Writes raw samples as JSON for perfstats.py. Every nshell process runs with
HOME and the XDG directories in a fresh temporary directory and
NSHELL_AI_COMMAND=/nonexistent, so real history, config and AI providers are
never touched.

Metrics (see README.org for definitions):
  startup.*   B1 startup times, one process per sample
  key.*       B2 per-key latency, long-lived processes, 200 measured keys each
  tab.*       Tab completion latency
  prompt.*    prompt display time after Enter on an empty line
              (prompt.new_command_* and prompt.repeat_command_*: after Enter on
              an echo command, with a history file of the named size)
  rss.*       resident set size of the interactive processes

Opt-in series (--extra-series), never gated:
  hist.*      history operations over 100 / 10,000 / 100,000 records
  key.env*    per-key latency with added variables, up to the first frame
  key.relative_path  command-name edits with a relative PATH element
  suggest.*   paste until the expected suggestion shows
  picker.*    Alt-T file picker over 10,000 files
  idle.*      CPU time and context switches of an idle prompt
  prompt.long_path / prompt.direnv  Empty Enter with 50 PATH elements or direnv
  tab.empty_*  Tab from an empty command line or an empty argument
"""

from __future__ import annotations

import argparse
import ctypes
import errno
import fcntl
import json
import os
import platform
import pty
import re
import select
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import time
import uuid
from pathlib import Path
from typing import Any, Callable

FRAME_END = re.compile(rb"\x1b\[[0-9]+ q")
CPR_QUERY = b"\x1b[6n"
CPR_RESPONSE = b"\x1b[1;1R"
PASTE_START = b"\x1b[200~"
PASTE_END = b"\x1b[201~"
CTRL_C = b"\x03"
CTRL_G = b"\x07"
CTRL_R = b"\x12"
CTRL_S = b"\x13"
UP = b"\x1b[A"
ALT_T = b"\x1bt"
CTRL_U = b"\x15"
BACKSPACE = b"\x7f"
ANSI_RE = re.compile(rb"\x1b(?:\[[0-?]*[ -/]*[@-~]|\][^\x07\x1b]*(?:\x07|\x1b\\)|[@-_])")
TERMINAL_SIZE = (24, 100)
PATH_VALUE = "/usr/bin:/bin"
BIG_DIR_ENTRIES = 20_000
HISTORY_ENTRIES = 10_000
HISTORY_PREFIX = b"# nshell-history-v3 "
PROMPT_TIMEOUT = 60.0
FRAME_TIMEOUT = 20.0
COMMAND_TIMEOUT = 60.0
UNIQUE_NAME = "unique-target.txt"

# B2 scenarios: (name, text pasted before typing, character typed).
# Typing alternates the character and Backspace, so the buffer keeps the
# prefilled length and every key triggers a redraw and an autosuggest lookup.
def _fill(prefix: str, length: int) -> str:
    body = prefix + "ab " * length
    return body[:length]


KEY_SCENARIOS: list[tuple[str, str, str]] = [
    ("key.bare_1", "", "x"),
    ("key.bare_200", _fill("echo ", 200), "x"),
    ("key.bare_1000", _fill("echo ", 1000), "x"),
    ("key.sexp_200", _fill("(echo ", 200), "x"),
    # History is empty, so autosuggest falls back to filesystem completion of
    # big/ (20,000 entries) on every key: "item-1" matches 10,000 names and
    # "item-12" 1,000.
    ("key.path_20k", "cat big/item-1", "2"),
]
TAB_VARIANTS: list[tuple[str, str]] = [
    ("tab.path_small", "cat small/uniq"),
    ("tab.path_20k", "cat big/uniq"),
]
# (name, records in the history file, whether every command differs)
HISTORY_COMMAND_VARIANTS: list[tuple[str, int, bool]] = [
    ("prompt.new_command_h10k", 10_000, True),
    ("prompt.new_command_h90k", 90_000, True),
    ("prompt.new_command_h100k", 100_000, True),
    ("prompt.repeat_command_h10k", 10_000, False),
]
# (name, directories in the working directory)
CD_TAB_VARIANTS: list[tuple[str, int]] = [
    ("tab.cd_1k", 1_000),
    ("tab.cd_10k", 10_000),
]
# (label, records in the history file)
HISTORY_OPERATION_SIZES: list[tuple[str, int]] = [("h100", 100), ("h10k", 10_000), ("h100k", 100_000)]
HISTORY_OPERATIONS = ("ctrl_r_open", "ctrl_r_key", "up", "exec")
PICKER_ENTRIES = 10_000
ENVIRONMENT_SIZES = (50, 500)
LONG_PATH_ELEMENTS = 50


class HarnessError(RuntimeError):
    pass


def remove_temporary_tree(path: Path) -> None:
    if os.environ.get("NSHELL_PERF_KEEP_TEMP") != "1":
        shutil.rmtree(path, ignore_errors=True)


def uptime() -> str:
    return subprocess.run(["uptime"], check=True, capture_output=True, text=True).stdout.strip()


def visible(data: bytes) -> str:
    return ANSI_RE.sub(b"", data).decode("utf-8", "replace")


class Isolation:
    """A fresh HOME/XDG tree per process."""

    def __init__(self, root: Path, history: Path | None = None):
        self.home = Path(tempfile.mkdtemp(prefix="home-", dir=root))
        for name in ("config", "data", "state", "cache", "tmp"):
            (self.home / name).mkdir()
        output_store = self.home / "cache" / "nshell" / "out"
        output_store.mkdir(parents=True, mode=0o700)
        with os.fdopen(os.open(output_store / "VERSION", os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as version:
            version.write("1\n")
        if history is not None:
            target = self.home / "data" / "nshell" / "history"
            target.parent.mkdir(parents=True)
            shutil.copyfile(history, target)

    def env(self, marker: str | None = None) -> dict[str, str]:
        env = {
            "HOME": str(self.home),
            "XDG_CONFIG_HOME": str(self.home / "config"),
            "XDG_DATA_HOME": str(self.home / "data"),
            "XDG_STATE_HOME": str(self.home / "state"),
            "XDG_CACHE_HOME": str(self.home / "cache"),
            "TMPDIR": str(self.home / "tmp"),
            "PATH": PATH_VALUE,
            "TERM": "xterm-256color",
            "LANG": "C",
            "LC_ALL": "C",
            "NSHELL_GREETING": "",
            "NSHELL_AI_COMMAND": "/nonexistent",
        }
        if marker is not None:
            env["NSHELL_PROMPT"] = marker
        return env

    def remove(self) -> None:
        remove_temporary_tree(self.home)


class Session:
    """An nshell process on a PTY, answering cursor-position queries."""

    def __init__(self, argv: list[str], cwd: Path, env: dict[str, str]):
        self.data = bytearray()
        self.answered = 0
        self.rusage = None
        self.started_ns = time.perf_counter_ns()
        self.pid, self.master = pty.fork()
        if self.pid == 0:
            try:
                os.chdir(cwd)
                os.execve(argv[0], argv, env)
            except OSError as error:
                os.write(2, f"exec failed: {error}\n".encode())
            os._exit(127)
        fcntl.ioctl(self.master, termios.TIOCSWINSZ, struct.pack("HHHH", *TERMINAL_SIZE, 0, 0))

    def _read(self, timeout: float) -> bool:
        ready, _, _ = select.select([self.master], [], [], max(0.0, timeout))
        if not ready:
            return False
        try:
            chunk = os.read(self.master, 65536)
        except OSError as error:
            if error.errno == errno.EIO:
                raise HarnessError(f"nshell exited; tail={visible(bytes(self.data[-300:]))!r}") from error
            raise
        if not chunk:
            raise HarnessError("nshell closed the PTY")
        self.data.extend(chunk)
        queries = self.data.count(CPR_QUERY)
        while self.answered < queries:
            os.write(self.master, CPR_RESPONSE)
            self.answered += 1
        return True

    def wait_for(self, predicate: Callable[[int], bool], start: int, timeout: float) -> int:
        """Read until predicate(start) holds; returns perf_counter_ns at that moment."""
        deadline = time.monotonic() + timeout
        while not predicate(start):
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise HarnessError(f"no frame within {timeout}s; tail={visible(bytes(self.data[-300:]))!r}")
            self._read(remaining)
        return time.perf_counter_ns()

    def frame_after(self, start: int) -> bool:
        return FRAME_END.search(self.data, start) is not None

    def frame_showing(self, *texts: str) -> Callable[[int], bool]:
        """True once a complete frame after `start` shows all the given text."""
        def predicate(start: int) -> bool:
            segment_start = start
            while True:
                match = FRAME_END.search(self.data, segment_start)
                if match is None:
                    return False
                shown = visible(bytes(self.data[segment_start:match.start()]))
                if all(text in shown for text in texts):
                    return True
                segment_start = match.end()
        return predicate

    def frames_between(self, start: int, end: int) -> int:
        return sum(1 for _ in FRAME_END.finditer(self.data, start, end))

    def prompt_frame_after(self, marker: bytes) -> Callable[[int], bool]:
        def predicate(start: int) -> bool:
            index = self.data.find(marker, start)
            return index >= 0 and FRAME_END.search(self.data, index) is not None
        return predicate

    def command_prompt_after(self, output: bytes, marker: bytes) -> Callable[[int], bool]:
        """True once a prompt frame follows a command's `output`; redraws of the input line do not count."""
        def predicate(start: int) -> bool:
            index = self.data.find(output, start)
            return index >= 0 and self.prompt_frame_after(marker)(index)
        return predicate

    def drain(self, quiet: float) -> None:
        """Consume output until none arrives for `quiet` seconds."""
        while self._read(quiet):
            pass

    def send(self, payload: bytes) -> tuple[int, int]:
        """Drain pending output, write payload; return (output offset, perf_counter_ns before the write)."""
        while self._read(0):
            pass
        start = len(self.data)
        sent_ns = time.perf_counter_ns()
        os.write(self.master, payload)
        return start, sent_ns

    def rss_kb(self) -> int | None:
        result = subprocess.run(["ps", "-o", "rss=", "-p", str(self.pid)], capture_output=True, text=True)
        text = result.stdout.strip()
        return int(text) if text.isdigit() else None

    def _signal(self, number: int) -> None:
        # pty.fork makes the child a session leader, so its pid is its process group.
        try:
            os.killpg(self.pid, number)
        except ProcessLookupError:
            try:
                os.kill(self.pid, number)
            except ProcessLookupError:
                pass

    def close(self) -> None:
        self._signal(signal.SIGTERM)
        # Close the master before waiting: an exiting process blocks while the
        # tty drains output that nobody reads.
        try:
            os.close(self.master)
        except OSError:
            pass
        deadline = time.monotonic() + 2.0
        while True:
            try:
                pid, _, rusage = os.wait4(self.pid, os.WNOHANG)
            except ChildProcessError:
                break
            if pid == self.pid:
                self.rusage = rusage
                break
            if time.monotonic() > deadline:
                self._signal(signal.SIGKILL)
                _, _, self.rusage = os.wait4(self.pid, 0)
                break
            time.sleep(0.01)

    def peak_rss_kb(self) -> int | None:
        if self.rusage is None:
            return None
        # ru_maxrss is bytes on macOS and kilobytes on Linux.
        return self.rusage.ru_maxrss // 1024 if sys.platform == "darwin" else self.rusage.ru_maxrss


# --- cold startup ---------------------------------------------------------

_libc = ctypes.CDLL(None, use_errno=True)
_libc.mmap.restype = ctypes.c_void_p
_libc.mmap.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_longlong]
_libc.munmap.argtypes = [ctypes.c_void_p, ctypes.c_size_t]
_libc.mincore.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_char_p]
F_NOCACHE = getattr(fcntl, "F_NOCACHE", 48)


def resident_fraction(path: Path) -> float:
    """Share of the file's pages in the page cache, via mmap + mincore."""
    size = path.stat().st_size
    fd = os.open(path, os.O_RDONLY)
    try:
        address = _libc.mmap(None, size, 1, 1, fd, 0)  # PROT_READ, MAP_SHARED
        if address in (None, ctypes.c_void_p(-1).value):
            raise HarnessError(f"mmap failed for {path}: errno {ctypes.get_errno()}")
        try:
            page = os.sysconf("SC_PAGE_SIZE")
            pages = (size + page - 1) // page
            vector = ctypes.create_string_buffer(pages)
            if _libc.mincore(address, size, vector) != 0:
                raise HarnessError(f"mincore failed: errno {ctypes.get_errno()}")
            return sum(1 for byte in vector.raw[:pages] if byte & 1) / pages
        finally:
            _libc.munmap(address, size)
    finally:
        os.close(fd)


def uncached_copy(source: Path, target: Path) -> None:
    """Copy with F_NOCACHE on both descriptors so the copy is not left in the page cache."""
    source_fd = os.open(source, os.O_RDONLY)
    target_fd = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o644)
    try:
        fcntl.fcntl(source_fd, F_NOCACHE, 1)
        fcntl.fcntl(target_fd, F_NOCACHE, 1)
        while True:
            chunk = os.read(source_fd, 1 << 20)
            if not chunk:
                break
            os.write(target_fd, chunk)
        os.fsync(target_fd)
    finally:
        os.close(source_fd)
        os.close(target_fd)


class ColdLauncher:
    """Launch with an uncached core or an uncached standalone executable."""

    def __init__(self, binary: Path, root: Path):
        self.root = Path(tempfile.mkdtemp(prefix="cold-", dir=root))
        self.core_copy = self.root / "nshell.core"
        with binary.open("rb") as stream:
            outer_is_script = stream.read(2) == b"#!"
        native = None
        if not outer_is_script:
            wrapper = binary.resolve().parent / ".nshell-login-wrapper"
            if not wrapper.exists():
                self.comparable = "superset"
                self.core = binary
                self.launcher = self.core_copy
                return
            native = binary.read_bytes()
            marker = os.fsencode(wrapper) + b"\0"
            if native.count(marker) != 1:
                raise HarnessError("cold startup: native launcher has an unexpected wrapper path")
            binary = wrapper
        outer = binary.read_text(encoding="utf-8", errors="replace")
        hops = re.findall(r'exec -a "\$0" "([^"]+)"', outer)
        if not hops:
            raise HarnessError("cold startup: wrapper has no exec -a hop")
        inner_path = Path(hops[-1])
        with inner_path.open("rb") as stream:
            is_script = stream.read(2) == b"#!"
        self.launcher = self.root / "nshell"
        if is_script:
            inner = inner_path.read_text(encoding="utf-8")
            core = re.search(r"--core\s+(\S+)", inner)
            if core is None:
                raise HarnessError("cold startup: inner wrapper has no --core")
            self.comparable = "same"
            self.core = Path(core.group(1).strip("'\""))
            inner_copy = self.root / "nshell-wrapped"
            inner_copy.write_text(inner.replace(core.group(1), str(self.core_copy)), encoding="utf-8")
            inner_copy.chmod(0o755)
        else:
            self.comparable = "superset"
            self.core = inner_path
            inner_copy = self.core_copy
        outer_copy = self.root / "wrapper" if native is not None else self.launcher
        outer_copy.write_text(outer.replace(str(inner_path), str(inner_copy)), encoding="utf-8")
        outer_copy.chmod(0o755)
        if native is not None:
            replacement = os.fsencode(os.path.relpath(outer_copy, root / "work")) + b"\0"
            if len(replacement) > len(marker):
                raise HarnessError("cold startup: temporary wrapper path is too long")
            self.launcher.write_bytes(native.replace(marker, replacement.ljust(len(marker), b"\0")))
            self.launcher.chmod(0o755)
            if platform.system() == "Darwin" and native[:4] in (b"\xcf\xfa\xed\xfe", b"\xfe\xed\xfa\xcf"):
                result = subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", str(self.launcher)],
                                        capture_output=True, text=True)
                if result.returncode:
                    raise HarnessError(f"cold startup: cannot sign copied launcher: {result.stderr.strip()}")

    def prepare(self) -> float:
        if self.core_copy.exists():
            self.core_copy.unlink()
        uncached_copy(self.core, self.core_copy)
        if self.comparable == "superset":
            self.core_copy.chmod(self.core.stat().st_mode & 0o777)
        return resident_fraction(self.core_copy)


# --- fixtures -------------------------------------------------------------

def write_history_fixture(path: Path, count: int, schema_header: bool = False,
                          latest: tuple[str, ...] = ()) -> None:
    """Write COUNT records byte for byte as the shell's history writer prints them."""
    with path.open("xb") as stream:
        if schema_header:
            stream.write(b"#nshell-history schema_version=4\n")
        for index in range(count):
            tail_index = index - (count - len(latest))
            command = latest[tail_index] if tail_index >= 0 else f"echo NSHELL_P07_RECORD_{index:05d}"
            payload = (
                f'(:TEXT "{command}" :TIMESTAMP {1_700_000_000 + index} :CWD\n'
                ' #A((4) BASE-CHAR . "/p07") :EXIT-CODE 0 :DURATION-MS 1 :ORIGIN :TYPED :HOST\n'
                ' "p07")'
            ).encode("ascii")
            stream.write(HISTORY_PREFIX + str(len(payload)).encode("ascii") + b"\n" + payload + b"\n")


def make_fixtures(root: Path) -> dict[str, Path]:
    work = root / "work"
    big = work / "big"
    small = work / "small"
    big.mkdir(parents=True)
    small.mkdir()
    for index in range(BIG_DIR_ENTRIES):
        (big / f"item-{index:05d}").touch()
    (big / UNIQUE_NAME).touch()
    for index in range(9):
        (small / f"file-{index}").touch()
    (small / UNIQUE_NAME).touch()
    entries = sum(1 for _ in os.scandir(big))
    if entries != BIG_DIR_ENTRIES + 1:
        raise HarnessError(f"fixture big/ has {entries} entries, expected {BIG_DIR_ENTRIES + 1}")
    history = root / "history-10k"
    large_history = root / "history-100k"
    write_history_fixture(history, HISTORY_ENTRIES, schema_header=True)
    write_history_fixture(large_history, 100_000, schema_header=True)
    return {"work": work, "history": history, "large_history": large_history}


def cd_entry_name(index: int) -> str:
    # The first letter varies so that the names share no prefix: with one, the
    # first Tab only extends the line and lists nothing.
    return f"{'abcdefgh'[index % 8]}{index:05d}"


def make_history_command_fixtures(root: Path) -> dict[int, Path]:
    histories = {}
    for count in sorted({count for _, count, _ in HISTORY_COMMAND_VARIANTS}):
        histories[count] = root / f"command-history-{count}"
        write_history_fixture(histories[count], count, schema_header=True)
    return histories


def make_cd_fixtures(root: Path) -> dict[int, Path]:
    directories = {}
    for _, count in CD_TAB_VARIANTS:
        directory = root / f"cd-{count}"
        directory.mkdir()
        for index in range(count):
            (directory / cd_entry_name(index)).mkdir()
        directories[count] = directory
    return directories


# --- measurement primitives ----------------------------------------------

def new_marker() -> str:
    return f"P07_{uuid.uuid4().hex[:12]}> "


def start_session(argv: list[str], fixtures: dict[str, Path], root: Path, history: bool = False,
                  history_large: bool = False,
                  extra_env: dict[str, str] | None = None) -> tuple[Session, Isolation, bytes, int]:
    isolation = Isolation(root, fixtures["large_history" if history_large else "history"] if history else None)
    marker = new_marker()
    session = Session(argv, fixtures["work"], {**isolation.env(marker), **(extra_env or {})})
    marker_bytes = marker.encode()
    try:
        ready_ns = session.wait_for(session.prompt_frame_after(marker_bytes), 0, PROMPT_TIMEOUT)
    except BaseException:
        session.close()
        isolation.remove()
        raise
    return session, isolation, marker_bytes, ready_ns - session.started_ns


def history_guard(session: Session) -> str | None:
    """Check that the 10k history was loaded: a prefix must get a history suggestion."""
    typed = "echo NSHELL_P07_R"
    start, _ = session.send(PASTE_START + typed.encode() + PASTE_END)
    session.wait_for(session.frame_after, start, FRAME_TIMEOUT)
    session.drain(0.2)
    shown = visible(bytes(session.data[start:]))
    if "NSHELL_P07_RECORD_" not in shown:
        return "history suggestion missing after typing 'echo NSHELL_P07_R'"
    return None


def measure_interactive(binary: Path, fixtures: dict[str, Path], root: Path, history: bool,
                        guard: bool, history_large: bool = False) -> dict[str, Any]:
    session, isolation, _, elapsed_ns = start_session([str(binary)], fixtures, root, history, history_large)
    try:
        result: dict[str, Any] = {"value": elapsed_ns / 1e6}
        if guard and history:
            failure = history_guard(session)
            if failure:
                result["guard_failure"] = failure
        return result
    finally:
        session.close()
        isolation.remove()


def measure_cold(launcher: ColdLauncher, fixtures: dict[str, Path], root: Path) -> dict[str, Any]:
    resident = launcher.prepare()
    result = measure_interactive(launcher.launcher, fixtures, root, False, False)
    result["core_resident_fraction"] = resident
    if resident >= 0.01:
        result["guard_failure"] = f"core copy {resident:.1%} resident before launch"
    return result


def measure_command(argv: list[str], fixtures: dict[str, Path], root: Path) -> dict[str, Any]:
    isolation = Isolation(root)
    try:
        started = time.perf_counter_ns()
        completed = subprocess.run(argv, cwd=fixtures["work"], env=isolation.env(), stdin=subprocess.DEVNULL,
                                   capture_output=True, timeout=COMMAND_TIMEOUT)
        elapsed = (time.perf_counter_ns() - started) / 1e6
        if completed.returncode != 0:
            raise HarnessError(f"{argv[1:]} exited {completed.returncode}: {completed.stderr[-200:]!r}")
        return {"value": elapsed}
    finally:
        isolation.remove()


def json_support(binary: Path, fixtures: dict[str, Path], root: Path,
                 timeout: float = COMMAND_TIMEOUT) -> str | None:
    """None when `--json --command true` prints JSON; the reason when the binary rejects `--json`.

    Only nshell's usage-error path (exit 1 with the usage text on stderr)
    counts as "not supported". Any other outcome raises HarnessError, so a
    broken or slow binary is reported as unmeasured instead of excluded.
    """
    isolation = Isolation(root)
    try:
        completed = subprocess.run([str(binary), "--json", "--command", "true"], cwd=fixtures["work"],
                                   env=isolation.env(), stdin=subprocess.DEVNULL, capture_output=True,
                                   timeout=timeout)
    except subprocess.TimeoutExpired as error:
        raise HarnessError(f"--json probe: no exit within {timeout}s") from error
    finally:
        isolation.remove()
    stderr = completed.stderr.decode("utf-8", "replace")
    if completed.returncode == 1 and "Usage: nshell" in stderr:
        return "--json rejected as a usage error (exit 1 with usage text)"
    if completed.returncode != 0:
        raise HarnessError(f"--json probe exited {completed.returncode}: {stderr[-200:]!r}")
    lines = completed.stdout.decode("utf-8", "replace").strip().splitlines()
    try:
        json.loads(lines[-1])
    except (ValueError, IndexError) as error:
        raise HarnessError(f"--json probe printed no JSON on its last line: {lines[-1:]!r}") from error
    return None


def run_key_session(binary: Path, fixtures: dict[str, Path], root: Path, prefill: str, char: str,
                    warmup_keys: int, keys: int, history: bool = False,
                    extra_env: dict[str, str] | None = None) -> dict[str, Any]:
    session, isolation, _, _ = start_session([str(binary)], fixtures, root, history, extra_env=extra_env)
    try:
        session.drain(0.1)
        rss_idle = session.rss_kb()
        if prefill:
            start, _ = session.send(PASTE_START + prefill.encode() + PASTE_END)
            session.wait_for(session.frame_showing(prefill[-20:].rstrip()), start, FRAME_TIMEOUT)
            # Autosuggest may redraw again after the paste; let it finish so a
            # late frame is not taken for the first key's redraw.
            session.drain(0.3)
        latencies = []
        guard_failure = None
        stale_frames = 0
        expected_insert = prefill[-20:] + char
        total = warmup_keys + keys
        if total % 2:
            raise HarnessError("warm-up plus measured keys must be even so the buffer returns to the prefill")
        for index in range(total):
            insert = index % 2 == 0
            start, t0 = session.send(char.encode() if insert else BACKSPACE)
            if insert:
                # The first frame that shows the typed character is this key's
                # redraw; earlier frames are late redraws of the previous state.
                t1 = session.wait_for(session.frame_showing(expected_insert), start, FRAME_TIMEOUT)
                stale_frames += session.frames_between(start, len(session.data)) - 1
            else:
                t1 = session.wait_for(session.frame_after, start, FRAME_TIMEOUT)
            if index >= warmup_keys:
                latencies.append((t1 - t0) / 1e6)
        session.drain(0.1)
        tail = prefill[-30:].rstrip()
        last_frame = bytes(session.data[session.data.rfind(b"\r\x1b[2K"):])
        if tail and guard_failure is None and tail not in visible(last_frame):
            guard_failure = "final frame does not show the prefilled buffer"
        rss_after = session.rss_kb()
        return {"latencies": latencies, "rss_idle_kb": rss_idle, "rss_after_kb": rss_after,
                "guard_failure": guard_failure, "stale_frames": stale_frames, "session": session}
    finally:
        session.close()
        isolation.remove()


def run_tab_session(binary: Path, fixtures: dict[str, Path], root: Path, warmup: int,
                    samples: int) -> dict[str, Any]:
    session, isolation, _, _ = start_session([str(binary)], fixtures, root)
    results: dict[str, list[float]] = {}
    try:
        session.drain(0.1)
        for name, prefix in TAB_VARIANTS:
            values = []
            for index in range(warmup + samples):
                start, _ = session.send(PASTE_START + prefix.encode() + PASTE_END)
                session.wait_for(session.frame_after, start, FRAME_TIMEOUT)
                session.drain(0.05)
                start, t0 = session.send(b"\t")

                def completed(offset: int) -> bool:
                    index_found = visible(bytes(session.data[offset:])).find(UNIQUE_NAME)
                    return index_found >= 0 and session.frame_after(offset)

                t1 = session.wait_for(completed, start, FRAME_TIMEOUT)
                if index >= warmup:
                    values.append((t1 - t0) / 1e6)
                session.drain(0.05)
                start, _ = session.send(CTRL_U)
                session.wait_for(session.frame_after, start, FRAME_TIMEOUT)
                session.drain(0.05)
            results[name] = values
        return {"variants": results}
    finally:
        session.close()
        isolation.remove()


def run_prompt_session(binary: Path, fixtures: dict[str, Path], root: Path, warmup: int,
                       samples: int) -> dict[str, Any]:
    session, isolation, marker, _ = start_session([str(binary)], fixtures, root)
    try:
        session.drain(0.1)
        values = []
        for index in range(warmup + samples):
            start, t0 = session.send(b"\r")
            t1 = session.wait_for(session.prompt_frame_after(marker), start, FRAME_TIMEOUT)
            if index >= warmup:
                values.append((t1 - t0) / 1e6)
            session.drain(0.1)
        return {"values": values}
    finally:
        session.close()
        isolation.remove()


def run_history_command_session(binary: Path, fixtures: dict[str, Path], root: Path, vary: bool,
                                warmup: int, samples: int) -> dict[str, Any]:
    session, isolation, marker, _ = start_session([str(binary)], fixtures, root, True)
    try:
        session.drain(0.1)
        guard_failure = history_guard(session)
        start, _ = session.send(CTRL_U)
        session.wait_for(session.frame_after, start, COMMAND_TIMEOUT)
        session.drain(0.1)
        tag = f"NSP{uuid.uuid4().hex[:8]}"
        values = []
        commands = set()
        for index in range(warmup + samples):
            number = index if vary else 0
            # Two spaces are typed and echo prints one, so only the output matches.
            command = f"echo {tag}  {number}.".encode()
            commands.add(command)
            start, _ = session.send(PASTE_START + command + PASTE_END)
            session.wait_for(session.frame_after, start, COMMAND_TIMEOUT)
            session.drain(0.1)
            start, t0 = session.send(b"\r")
            t1 = session.wait_for(session.command_prompt_after(f"{tag} {number}.".encode(), marker),
                                  start, COMMAND_TIMEOUT)
            if index >= warmup:
                values.append((t1 - t0) / 1e6)
            session.drain(0.1)
        history = (isolation.home / "data" / "nshell" / "history").read_bytes()
        missing = sum(command not in history for command in commands)
        if missing:
            guard_failure = f"{missing} of {len(commands)} executed commands are missing from the history file"
        return {"values": values, "guard_failure": guard_failure}
    finally:
        session.close()
        isolation.remove()


def run_cd_tab_session(binary: Path, directory: Path, root: Path, warmup: int, samples: int) -> dict[str, Any]:
    # An inline suggestion can show one name; only the list shows both.
    listed = (cd_entry_name(0), cd_entry_name(8))
    return {"values": run_completion_list_session(binary, directory, root, warmup, samples, b"cd ", listed)}


def run_completion_list_session(binary: Path, work: Path, root: Path, warmup: int, samples: int,
                                prefill: bytes, listed: tuple[str, str],
                                extra_env: dict[str, str] | None = None, *,
                                check_command_path: bool = False) -> list[float]:
    session, isolation, _, _ = start_session([str(binary)], {"work": work}, root, extra_env=extra_env)
    try:
        session.drain(0.1)
        values = []
        for index in range(warmup + samples):
            if prefill:
                start, _ = session.send(PASTE_START + prefill + PASTE_END)
                session.wait_for(session.frame_after, start, COMMAND_TIMEOUT)
                session.drain(0.3)
            start, t0 = session.send(b"\t")

            def completed(offset: int) -> bool:
                shown = visible(bytes(session.data[offset:]))
                return all(name in shown for name in listed) and session.frame_after(offset)

            finish = session.frame_showing(*listed) if check_command_path else completed
            t1 = session.wait_for(finish, start, COMMAND_TIMEOUT)
            if index >= warmup:
                values.append((t1 - t0) / 1e6)
            session.drain(0.1)
            if check_command_path and index == warmup + samples - 1:
                # Filter the existing list after the last timed Tab.
                start, _ = session.send(CTRL_S)
                session.wait_for(session.frame_showing("search: "), start, COMMAND_TIMEOUT)
                start, _ = session.send(PASTE_START + b"perf-cmd-0000" + PASTE_END)
                names = session.frame_showing("perf-cmd-00000", "perf-cmd-00001")
                try:
                    session.wait_for(names, start, COMMAND_TIMEOUT)
                except HarnessError as error:
                    raise HarnessError(f"PATH entries missing from the completion list: {error}") from error
            # v0.7.0 opens a filter for a list taller than the screen, and the
            # filter ignores Ctrl-U; Ctrl-G closes the list in every version.
            for key in (CTRL_G, CTRL_U):
                start, _ = session.send(key)
                session.wait_for(session.frame_after, start, COMMAND_TIMEOUT)
                session.drain(0.1)
        return values
    finally:
        session.close()
        isolation.remove()


# --- opt-in series ---------------------------------------------------------

def _proc_library() -> Any:
    return ctypes.CDLL(None, use_errno=True)


def instructions(pid: int) -> int | None:
    """Retired instructions of PID, or None where the kernel does not report them."""
    if sys.platform != "darwin":
        return None
    buffer = (ctypes.c_uint64 * 128)()
    if _proc_library().proc_pid_rusage(pid, 4, buffer) != 0:
        raise OSError(ctypes.get_errno(), "proc_pid_rusage")
    return buffer[31]


def cpu_and_switches(pid: int) -> tuple[float, int]:
    """CPU seconds and context switches of PID, over all its threads."""
    if sys.platform == "darwin":
        library = _proc_library()

        class TaskInfo(ctypes.Structure):
            _fields_ = [(name, ctypes.c_uint64) for name in
                        ("virtual", "resident", "user", "system", "threads_user", "threads_system")]
            _fields_ += [(name, ctypes.c_int32) for name in
                         ("policy", "faults", "pageins", "cow_faults", "messages_sent", "messages_received",
                          "syscalls_mach", "syscalls_unix", "csw", "threadnum", "numrunning", "priority")]

        class Timebase(ctypes.Structure):
            _fields_ = [("numer", ctypes.c_uint32), ("denom", ctypes.c_uint32)]

        info, timebase = TaskInfo(), Timebase()
        if library.proc_pidinfo(pid, 4, ctypes.c_uint64(0), ctypes.byref(info), ctypes.sizeof(info)) != ctypes.sizeof(info):
            raise OSError(ctypes.get_errno(), "proc_pidinfo")
        library.mach_timebase_info(ctypes.byref(timebase))
        return (info.user + info.system) * timebase.numer / timebase.denom / 1e9, info.csw
    fields = Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()
    seconds = (int(fields[11]) + int(fields[12])) / os.sysconf("SC_CLK_TCK")
    switches = 0
    for status in Path(f"/proc/{pid}/task").glob("*/status"):
        for line in status.read_text().splitlines():
            if line.startswith(("voluntary_ctxt_switches", "nonvoluntary_ctxt_switches")):
                switches += int(line.split()[1])
    return seconds, switches


def _shows(session: Session, *texts: str) -> Callable[[int], bool]:
    def predicate(start: int) -> bool:
        shown = visible(bytes(session.data[start:]))
        return all(text in shown for text in texts) and session.frame_after(start)
    return predicate


def _settle(session: Session, keys: tuple[bytes, ...]) -> None:
    for key in keys:
        start, _ = session.send(key)
        session.wait_for(session.frame_after, start, COMMAND_TIMEOUT)
        session.drain(0.1)


def run_history_operation_session(binary: Path, fixtures: dict[str, Path], root: Path, count: int,
                                  warmup: int, samples: int) -> dict[str, Any]:
    """Time Ctrl-R (open and one key), the first Up and a command run, over COUNT records."""
    session, isolation, marker, _ = start_session([str(binary)], fixtures, root, True)
    times: dict[str, list[float]] = {name: [] for name in HISTORY_OPERATIONS}
    counts: dict[str, list[float]] = {name: [] for name in HISTORY_OPERATIONS}

    def operation(name: str, payload: bytes, done: Callable[[int], bool], keep: bool) -> None:
        session.drain(0.1)
        before = instructions(session.pid)
        start, t0 = session.send(payload)
        t1 = session.wait_for(done, start, COMMAND_TIMEOUT)
        session.drain(0.25)
        if keep:
            times[name].append((t1 - t0) / 1e6)
            if before is not None:
                delta = instructions(session.pid) - before
                if delta <= 0:
                    raise HarnessError(f"non-positive instruction delta for {name}: {delta}")
                counts[name].append(delta / 1e6)

    try:
        newest = f"NSHELL_P07_RECORD_{count - 1:05d}"
        for index in range(warmup + samples):
            keep = index >= warmup
            operation("ctrl_r_open", CTRL_R, _shows(session, "search:", "NSHELL_P07_RECORD_"), keep)
            operation("ctrl_r_key", b"5", _shows(session, "search: 5"), keep)
            _settle(session, (CTRL_G, CTRL_U))
            operation("up", UP, _shows(session, newest), keep)
            start, _ = session.send(CTRL_C)
            session.wait_for(session.prompt_frame_after(marker), start, COMMAND_TIMEOUT)
        # Commands run after every Up sample, because each one becomes the newest record.
        tag = f"NSP{uuid.uuid4().hex[:8]}"
        for index in range(warmup + samples):
            # Two spaces are typed and echo prints one, so only the output matches.
            start, _ = session.send(PASTE_START + f"echo {tag}  {index}.".encode() + PASTE_END)
            session.wait_for(session.frame_after, start, COMMAND_TIMEOUT)
            operation("exec", b"\r", session.command_prompt_after(f"{tag} {index}.".encode(), marker),
                      index >= warmup)
        return {"times": times, "instructions": counts}
    finally:
        session.close()
        isolation.remove()


def run_picker_session(binary: Path, directory: Path, root: Path, warmup: int, samples: int) -> dict[str, Any]:
    session, isolation, _, _ = start_session([str(binary)], {"work": directory}, root)
    try:
        values = []
        for index in range(warmup + samples):
            session.drain(0.3)
            start, t0 = session.send(ALT_T)
            t1 = session.wait_for(session.frame_showing("pick-00000"), start, COMMAND_TIMEOUT)
            if index >= warmup:
                values.append((t1 - t0) / 1e6)
            session.drain(0.1)
            _settle(session, (CTRL_G, CTRL_U))
        return {"values": values}
    finally:
        session.close()
        isolation.remove()


def run_suggestion_session(binary: Path, fixtures: dict[str, Path], root: Path, warmup: int,
                           samples: int, typed: str = "cat small/uniq",
                           suggestions: tuple[str, ...] = ("cat small/" + UNIQUE_NAME,)) -> dict[str, Any]:
    """Time a paste until a frame shows one of the expected suggestions.

    An asynchronous suggestion may not be in the first frame. Ctrl-C clears the
    line between samples without suppressing suggestions after the next paste.
    """
    session, isolation, _, _ = start_session([str(binary)], fixtures, root, True)
    try:
        values = []
        predicates = [session.frame_showing(suggestion) for suggestion in suggestions]
        for index in range(warmup + samples):
            session.drain(0.3)
            start, t0 = session.send(PASTE_START + typed.encode() + PASTE_END)
            t1 = session.wait_for(lambda offset: any(match(offset) for match in predicates),
                                  start, COMMAND_TIMEOUT)
            if index >= warmup:
                values.append((t1 - t0) / 1e6)
            session.drain(0.1)
            _settle(session, (CTRL_C,))
        return {"values": values}
    finally:
        session.close()
        isolation.remove()


def run_idle_session(binary: Path, fixtures: dict[str, Path], root: Path, seconds: float) -> dict[str, float]:
    session, isolation, _, _ = start_session([str(binary)], fixtures, root)
    try:
        session.drain(1.0)
        cpu_before, switches_before = cpu_and_switches(session.pid)
        started = time.monotonic()
        deadline = started + seconds
        while (remaining := deadline - time.monotonic()) > 0:
            session._read(remaining)
        cpu_after, switches_after = cpu_and_switches(session.pid)
        elapsed = time.monotonic() - started
        return {"cpu_percent": (cpu_after - cpu_before) / elapsed * 100,
                "switches_per_second": (switches_after - switches_before) / elapsed}
    finally:
        session.close()
        isolation.remove()


def long_path(root: Path) -> str:
    """PATH of LONG_PATH_ELEMENTS elements: empty directories, then the standard ones."""
    standard = PATH_VALUE.split(":")
    empty = []
    for index in range(LONG_PATH_ELEMENTS - len(standard)):
        directory = root / "long-path" / f"{index:02d}"
        directory.mkdir(parents=True, exist_ok=True)
        empty.append(str(directory))
    return ":".join(empty + standard)


def run_relative_path_session(binary: Path, work: Path, root: Path, warmup: int,
                              samples: int) -> list[float]:
    directory = work / "relative-bin"
    directory.mkdir(exist_ok=True)
    command = "perf-lookup"
    for name in (command, command + "x"):
        program = directory / name
        program.write_text("#!/bin/sh\nexit 0\n")
        program.chmod(0o755)
    result = run_key_session(binary, {"work": work}, root, command, "x", warmup, samples,
                             extra_env={"PATH": f"{long_path(root)}:relative-bin"})
    if result["guard_failure"]:
        raise HarnessError(result["guard_failure"])
    return result["latencies"]


def make_direnv_fixture(root: Path) -> tuple[str, Path]:
    directory = root / "direnv-bin"
    directory.mkdir()
    program = directory / "direnv"
    program.write_text(
        '#!/bin/sh\n'
        '[ "$#" -eq 2 ] && [ "$1" = export ] && [ "$2" = json ] || exit 2\n'
        'printf \'{}\\n\' && printf x >> "$XDG_STATE_HOME/perf-direnv-exports"\n'
    )
    program.chmod(0o755)
    return f"{directory}:{PATH_VALUE}", program


def run_hook_session(binary: Path, fixtures: dict[str, Path], root: Path, path: str,
                     warmup: int, samples: int, *, verify_direnv: bool = False) -> list[float]:
    session, isolation, marker, _ = start_session([str(binary)], fixtures, root, extra_env={"PATH": path})
    try:
        session.drain(0.1)
        exports = isolation.home / "state" / "perf-direnv-exports"
        if verify_direnv and (not exports.is_file() or exports.stat().st_size != 1):
            raise HarnessError("expected one direnv export at the first prompt")
        values = []
        for index in range(warmup + samples):
            start, t0 = session.send(b"\r")
            t1 = session.wait_for(session.prompt_frame_after(marker), start, FRAME_TIMEOUT)
            if verify_direnv and exports.stat().st_size != index + 2:
                raise HarnessError(f"expected one direnv export on prompt {index + 2}")
            if index >= warmup:
                values.append((t1 - t0) / 1e6)
            session.drain(0.1)
        return values
    finally:
        session.close()
        isolation.remove()


# --- orchestration --------------------------------------------------------

class Metric:
    def __init__(self, name: str, kind: str, unit: str, planned: int, required: bool = False):
        self.data: dict[str, Any] = {
            "name": name, "kind": kind, "unit": unit, "planned_groups_per_arm": planned,
            "blocks": [], "errors": [], "guard_failures": [], "support": {"A": True, "B": True},
            "extra": [],
        }
        if required:
            # perfstats rules out a pass when this metric cannot be judged,
            # even though its values are not gated.
            self.data["required"] = True
        # Set when the metric cannot be measured at all; its samples stay
        # empty, so perfstats judges it inconclusive from the recorded errors.
        self.skip = False

    def new_block(self) -> None:
        self.data["blocks"].append({"A": [], "B": []})

    def add(self, arm: str, values: list[float]) -> None:
        self.data["blocks"][-1][arm].append(values)


ABBA = ("A", "B", "B", "A")


def log(message: str) -> None:
    print(f"[perf {time.strftime('%H:%M:%S')}] {message}", file=sys.stderr, flush=True)


def _measure_series(metrics: list[Metric], series: list[Metric], blocks: int, binaries: dict[str, Path],
                    action: Callable[[Path], dict[str, list[float]]]) -> None:
    """Fill SERIES, whose values one ACTION call yields by metric name, in ABBA blocks."""
    metrics.extend(series)
    for block in range(blocks):
        log(f"{series[0].data['name']} block {block + 1}/{blocks}")
        for metric in series:
            metric.new_block()
        for arm in ABBA:
            try:
                result = action(binaries[arm])
            except (HarnessError, OSError) as error:
                for metric in series:
                    metric.data["errors"].append(f"{arm} block {block}: {error}")
                continue
            for metric in series:
                metric.add(arm, result[metric.data["name"]])


def run_p4_series(metrics: list[Metric], binaries: dict[str, Path], root: Path, args: argparse.Namespace) -> None:
    work = root / "work"
    for label, count in HISTORY_OPERATION_SIZES:
        history = root / f"operation-history-{label}"
        write_history_fixture(history, count, schema_header=True)
        blocks = args.prompt_blocks
        series = [Metric(f"hist.{name}_{label}", "prompt_history", "ms", 2 * blocks, required=True)
                  for name in HISTORY_OPERATIONS]
        if sys.platform == "darwin":
            series += [Metric(f"hist.{name}_{label}.instr", "instructions", "M", 2 * blocks, required=True)
                       for name in HISTORY_OPERATIONS]

        def action(binary: Path) -> dict[str, list[float]]:
            result = run_history_operation_session(binary, {"work": work, "history": history}, root, count,
                                                   3, args.prompt_samples)
            values = {f"hist.{name}_{label}": result["times"][name] for name in HISTORY_OPERATIONS}
            values.update({f"hist.{name}_{label}.instr": result["instructions"][name]
                           for name in HISTORY_OPERATIONS})
            return values

        _measure_series(metrics, series, blocks, binaries, action)


def run_p10_series(metrics: list[Metric], binaries: dict[str, Path], fixtures: dict[str, Path], root: Path,
                   args: argparse.Namespace) -> None:
    for label, records in (("h0", 0), ("h10k", HISTORY_ENTRIES)):
        history = root / f"env-history-{label}"
        write_history_fixture(history, records, schema_header=True)
        for count in ENVIRONMENT_SIZES:
            name = f"key.env{count}_{label}"
            variables = {f"P07_PAD_{index}": "value" for index in range(count)}
            _measure_series(
                metrics, [Metric(name, "prompt_history", "ms", 2 * args.key_blocks, required=True)],
                args.key_blocks, binaries, lambda binary: {name: run_key_session(
                    binary, {"work": fixtures["work"], "history": history}, root, "", "x",
                    args.warmup_keys, args.keys, True, variables)["latencies"]})

    for label in ("h0", "h10k"):
        name = f"suggest.miss_{label}"
        history = root / f"env-history-{label}"
        _measure_series(
            metrics, [Metric(name, "prompt_history", "ms", 2 * args.tab_blocks, required=True)],
            args.tab_blocks, binaries, lambda binary: {name: run_suggestion_session(
                binary, {"work": fixtures["work"], "history": history}, root, 2, args.tab_samples)["values"]})

    relative_work = root / "relative-work"
    relative_work.mkdir()
    _measure_series(
        metrics, [Metric("key.relative_path", "prompt_history", "ms", 2 * args.key_blocks, required=True)],
        args.key_blocks, binaries, lambda binary: {"key.relative_path": run_relative_path_session(
            binary, relative_work, root, args.warmup_keys, args.keys)})

    directory = root / "picker"
    directory.mkdir()
    for index in range(PICKER_ENTRIES):
        (directory / f"pick-{index:05d}").touch()
    _measure_series(
        metrics, [Metric("picker.open_10k", "tab", "ms", 2 * args.tab_blocks, required=True)], args.tab_blocks,
        binaries, lambda binary: {"picker.open_10k": run_picker_session(
            binary, directory, root, 2, args.tab_samples)["values"]})

    def idle(binary: Path) -> dict[str, list[float]]:
        result = run_idle_session(binary, fixtures, root, args.idle_seconds)
        return {"idle.cpu_60s": [result["cpu_percent"]], "idle.switches_60s": [result["switches_per_second"]]}

    _measure_series(
        metrics, [Metric("idle.cpu_60s", "idle", "%", 2 * args.prompt_blocks, required=True),
                  Metric("idle.switches_60s", "idle", "/s", 2 * args.prompt_blocks, required=True)],
        args.prompt_blocks, binaries, idle)

    path = long_path(root)
    _measure_series(
        metrics, [Metric("prompt.long_path", "prompt_history", "ms", 2 * args.prompt_blocks, required=True)],
        args.prompt_blocks, binaries, lambda binary: {"prompt.long_path": run_hook_session(
            binary, fixtures, root, path, 3, args.prompt_samples)})

    direnv_path, _ = make_direnv_fixture(root)
    _measure_series(
        metrics, [Metric("prompt.direnv", "prompt_history", "ms", 2 * args.prompt_blocks, required=True)],
        args.prompt_blocks, binaries, lambda binary: {"prompt.direnv": run_hook_session(
            binary, fixtures, root, direnv_path, 3, args.prompt_samples, verify_direnv=True)})


def run_q10_series(metrics: list[Metric], binaries: dict[str, Path], root: Path,
                   args: argparse.Namespace) -> None:
    path = root / "commands"
    path.mkdir()
    for index in range(2_000):
        program = path / f"perf-cmd-{index:05d}"
        program.touch(mode=0o755)

    directory = root / "completion-files"
    directory.mkdir()
    for index in range(10_000):
        (directory / f"file-{index:05d}.txt").touch()

    blocks = args.tab_blocks
    for name, work, prefill, listed, env in (
        ("tab.empty_command_2k", root / "work", b"", ("abbr", "agent"),
         {"PATH": str(path)}),
        ("tab.empty_word_10k", directory, b"cat ", ("file-00000.txt", "file-00001.txt"), None),
    ):
        _measure_series(
            metrics, [Metric(name, "tab", "ms", 2 * blocks, required=True)], blocks, binaries,
            lambda binary: {name: run_completion_list_session(
                binary, work, root, 2, args.tab_samples, prefill, listed, extra_env=env,
                check_command_path=not prefill)})


def run_extra_series(metrics: list[Metric], binaries: dict[str, Path], fixtures: dict[str, Path],
                     root: Path, args: argparse.Namespace) -> None:
    if "p4" in args.extra_series:
        run_p4_series(metrics, binaries, root, args)
    if "p10" in args.extra_series:
        run_p10_series(metrics, binaries, fixtures, root, args)
    if "q10" in args.extra_series:
        run_q10_series(metrics, binaries, root, args)
    if "bundle-d" in args.extra_series:
        history = root / "case-history"
        write_history_fixture(history, HISTORY_ENTRIES, schema_header=True,
                              latest=("echo Nope older", "echo Nope newer"))
        name = "suggest.history_case_h10k"
        _measure_series(
            metrics, [Metric(name, "prompt_history", "ms", 2 * args.tab_blocks, required=True)],
            args.tab_blocks, binaries, lambda binary: {name: run_suggestion_session(
                binary, {"work": fixtures["work"], "history": history}, root, 2, args.tab_samples,
                typed="echo n", suggestions=("echo nope newer",))["values"]})


def run(args: argparse.Namespace) -> dict[str, Any]:
    binaries = {"A": Path(args.a).resolve(), "B": Path(args.b).resolve()}
    for arm, path in binaries.items():
        if not path.is_file() or not os.access(path, os.X_OK):
            raise SystemExit(f"arm {arm}: not an executable file: {path}")
    root = Path(tempfile.mkdtemp(prefix="nshell-perf-"))
    raw: dict[str, Any] = {
        "schema": "nshell-perf-raw/1",
        "arms": {arm: str(path) for arm, path in binaries.items()},
        "uptime": {"before": uptime()},
        "host": {"platform": platform.platform(), "machine": platform.machine(), "python": platform.python_version()},
        "config": {
            "startup_blocks": args.startup_blocks, "startup_warmup_blocks": 1,
            "key_blocks": args.key_blocks, "path_key_blocks": args.path_key_blocks,
            "keys": args.keys, "warmup_keys": args.warmup_keys,
            "tab_blocks": args.tab_blocks, "tab_samples": args.tab_samples, "tab_warmup": 2,
            "prompt_blocks": args.prompt_blocks, "prompt_samples": args.prompt_samples, "prompt_warmup": 3,
            "order": "ABBA within every block", "bootstrap": "hierarchical (block, process, value), 2000 iterations",
            "terminal": f"{TERMINAL_SIZE[1]}x{TERMINAL_SIZE[0]}", "path": PATH_VALUE,
            "extra_series": args.extra_series, "only_extra_series": args.only_extra_series,
        },
        "metrics": [],
        "notes": [],
    }
    metrics: list[Metric] = []
    try:
        fixtures = make_fixtures(root)
        log(f"fixtures ready in {root}")
        if args.only_extra_series:
            run_extra_series(metrics, binaries, fixtures, root, args)
            return raw
        cold = {}
        cold_metric = Metric("startup.interactive_cold", "startup", "ms", 2 * args.startup_blocks)
        for arm, path in binaries.items():
            try:
                cold[arm] = ColdLauncher(path, root)
            except (HarnessError, OSError) as error:
                cold_metric.skip = True
                cold_metric.data["errors"].append(f"{arm}: {error}")
        if "B" in cold:
            cold_metric.data["comparable"] = cold["B"].comparable
        json_metric = Metric("startup.json_command_true", "startup", "ms", 2 * args.startup_blocks)
        for arm, path in binaries.items():
            try:
                rejected = json_support(path, fixtures, root)
            except (HarnessError, OSError) as error:
                json_metric.skip = True
                json_metric.data["errors"].append(f"{arm}: {error}")
                continue
            if rejected is not None:
                json_metric.data["support"][arm] = False
                json_metric.data.setdefault("unsupported", {})[arm] = rejected

        startup: list[tuple[Metric, Callable[[str, bool], dict[str, Any]]]] = [
            (Metric("startup.interactive_warm", "startup", "ms", 2 * args.startup_blocks),
             lambda arm, guard: measure_interactive(binaries[arm], fixtures, root, False, guard)),
            (Metric("startup.interactive_history_10k", "startup", "ms", 2 * args.startup_blocks),
             lambda arm, guard: measure_interactive(binaries[arm], fixtures, root, True, guard)),
            (Metric("startup.interactive_history_100k", "startup", "ms", 2 * args.startup_blocks),
             lambda arm, guard: measure_interactive(binaries[arm], fixtures, root, True, guard, True)),
            (cold_metric, lambda arm, guard: measure_cold(cold[arm], fixtures, root)),
            (Metric("startup.c_true", "startup", "ms", 2 * args.startup_blocks),
             lambda arm, guard: measure_command([str(binaries[arm]), "-c", "true"], fixtures, root)),
            (Metric("startup.command_true", "startup", "ms", 2 * args.startup_blocks),
             lambda arm, guard: measure_command([str(binaries[arm]), "--command", "true"], fixtures, root)),
            (json_metric,
             lambda arm, guard: measure_command([str(binaries[arm]), "--json", "--command", "true"], fixtures, root)),
        ]
        metrics.extend(metric for metric, _ in startup)
        for block in range(1 + args.startup_blocks):
            warm = block == 0
            log(f"startup block {block}{' (warm-up, discarded)' if warm else ''}")
            for metric, action in startup:
                if metric.skip or not all(metric.data["support"].values()):
                    continue
                if not warm:
                    metric.new_block()
                for arm in ABBA:
                    try:
                        result = action(arm, warm)
                    except (HarnessError, OSError, subprocess.TimeoutExpired) as error:
                        metric.data["errors"].append(f"{arm} block {block}: {error}")
                        continue
                    if result.get("guard_failure"):
                        metric.data["guard_failures"].append(f"{arm}: {result['guard_failure']}")
                    if "core_resident_fraction" in result:
                        metric.data["extra"].append({"arm": arm, "block": block,
                                                     "core_resident_fraction": result["core_resident_fraction"]})
                    if not warm:
                        metric.add(arm, [result["value"]])

        rss_idle = Metric("rss.idle_kb", "rss", "KiB", 0)
        rss_metrics: dict[str, Metric] = {}
        metrics.append(rss_idle)
        for name, prefill, char in KEY_SCENARIOS:
            blocks = args.path_key_blocks if name == "key.path_20k" else args.key_blocks
            metric = Metric(name, "key", "ms", 2 * blocks)
            peak = Metric(f"rss.peak_kb.{name.split('.', 1)[1]}", "rss", "KiB", 2 * blocks)
            rss_metrics[name] = peak
            metrics.extend([metric, peak])
            for block in range(blocks):
                log(f"{name} block {block + 1}/{blocks}")
                metric.new_block()
                peak.new_block()
                if name == KEY_SCENARIOS[0][0]:
                    rss_idle.new_block()
                for arm in ABBA:
                    try:
                        result = run_key_session(binaries[arm], fixtures, root, prefill, char,
                                                 args.warmup_keys, args.keys)
                    except (HarnessError, OSError) as error:
                        metric.data["errors"].append(f"{arm} block {block}: {error}")
                        continue
                    if result["guard_failure"]:
                        metric.data["guard_failures"].append(f"{arm}: {result['guard_failure']}")
                    if result["stale_frames"]:
                        metric.data["extra"].append({"arm": arm, "block": block, "stale_frames_skipped": result["stale_frames"]})
                    metric.add(arm, result["latencies"])
                    peak_kb = result["session"].peak_rss_kb()
                    if peak_kb is not None:
                        peak.add(arm, [float(peak_kb)])
                    if result["rss_idle_kb"] is not None and name == KEY_SCENARIOS[0][0]:
                        rss_idle.add(arm, [float(result["rss_idle_kb"])])
        rss_idle.data["planned_groups_per_arm"] = 2 * args.key_blocks

        tab_metrics = {name: Metric(name, "tab", "ms", 2 * args.tab_blocks) for name, _ in TAB_VARIANTS}
        metrics.extend(tab_metrics.values())
        for block in range(args.tab_blocks):
            log(f"tab block {block + 1}/{args.tab_blocks}")
            for metric in tab_metrics.values():
                metric.new_block()
            for arm in ABBA:
                try:
                    result = run_tab_session(binaries[arm], fixtures, root, 2, args.tab_samples)
                except (HarnessError, OSError) as error:
                    for metric in tab_metrics.values():
                        metric.data["errors"].append(f"{arm} block {block}: {error}")
                    continue
                for name, values in result["variants"].items():
                    tab_metrics[name].add(arm, values)

        prompt = Metric("prompt.empty_enter", "prompt", "ms", 2 * args.prompt_blocks)
        metrics.append(prompt)
        for block in range(args.prompt_blocks):
            log(f"prompt block {block + 1}/{args.prompt_blocks}")
            prompt.new_block()
            for arm in ABBA:
                try:
                    result = run_prompt_session(binaries[arm], fixtures, root, 3, args.prompt_samples)
                except (HarnessError, OSError) as error:
                    prompt.data["errors"].append(f"{arm} block {block}: {error}")
                    continue
                prompt.add(arm, result["values"])

        # These series run last, and their fixtures are built only now and
        # outside work/, so the series above are measured as before.
        histories = make_history_command_fixtures(root)
        for name, count, vary in HISTORY_COMMAND_VARIANTS:
            metric = Metric(name, "prompt_history", "ms", 2 * args.prompt_blocks, required=True)
            metrics.append(metric)
            for block in range(args.prompt_blocks):
                log(f"{name} block {block + 1}/{args.prompt_blocks}")
                metric.new_block()
                for arm in ABBA:
                    try:
                        result = run_history_command_session(
                            binaries[arm], {"work": fixtures["work"], "history": histories[count]}, root,
                            vary, 3, args.prompt_samples)
                    except (HarnessError, OSError) as error:
                        metric.data["errors"].append(f"{arm} block {block}: {error}")
                        continue
                    if result["guard_failure"]:
                        metric.data["guard_failures"].append(f"{arm}: {result['guard_failure']}")
                    metric.add(arm, result["values"])

        cd_directories = make_cd_fixtures(root)
        for name, count in CD_TAB_VARIANTS:
            metric = Metric(name, "tab", "ms", 2 * args.tab_blocks, required=True)
            metrics.append(metric)
            for block in range(args.tab_blocks):
                log(f"{name} block {block + 1}/{args.tab_blocks}")
                metric.new_block()
                for arm in ABBA:
                    try:
                        result = run_cd_tab_session(binaries[arm], cd_directories[count], root, 2,
                                                    args.tab_samples)
                    except (HarnessError, OSError) as error:
                        metric.data["errors"].append(f"{arm} block {block}: {error}")
                        continue
                    metric.add(arm, result["values"])

        run_extra_series(metrics, binaries, fixtures, root, args)
    except KeyboardInterrupt:
        raw["fatal_error"] = "interrupted"
    except (HarnessError, OSError) as error:
        raw["fatal_error"] = f"{type(error).__name__}: {error}"
    finally:
        remove_temporary_tree(root)
        raw["uptime"]["after"] = uptime()
        raw["metrics"] = [metric.data for metric in metrics]
    return raw


def main() -> int:
    parser = argparse.ArgumentParser(description="Interleaved ABBA measurement of two nshell binaries.")
    parser.add_argument("--a", required=True, help="baseline binary (arm A)")
    parser.add_argument("--b", required=True, help="candidate binary (arm B)")
    parser.add_argument("--out", required=True, help="raw JSON output path")
    parser.add_argument("--startup-blocks", type=int, default=12)
    parser.add_argument("--key-blocks", type=int, default=2)
    parser.add_argument("--path-key-blocks", type=int, default=2)
    parser.add_argument("--keys", type=int, default=200)
    parser.add_argument("--warmup-keys", type=int, default=20)
    parser.add_argument("--tab-blocks", type=int, default=2)
    parser.add_argument("--tab-samples", type=int, default=15)
    parser.add_argument("--prompt-blocks", type=int, default=2)
    parser.add_argument("--prompt-samples", type=int, default=30)
    parser.add_argument("--extra-series", action="append", choices=("p4", "p10", "q10", "bundle-d"), default=[],
                        help="also measure the opt-in series (repeatable)")
    parser.add_argument("--only-extra-series", action="store_true",
                        help="skip the standard series and measure only selected opt-in series")
    parser.add_argument("--idle-seconds", type=float, default=60.0, help="window of the idle series")
    args = parser.parse_args()
    if args.only_extra_series and not args.extra_series:
        parser.error("--only-extra-series requires --extra-series")
    if args.idle_seconds <= 0:
        parser.error("--idle-seconds must be positive")
    for name in ("startup_blocks", "key_blocks", "path_key_blocks", "keys", "tab_blocks", "tab_samples",
                 "prompt_blocks", "prompt_samples"):
        if getattr(args, name) < 1:
            parser.error(f"--{name.replace('_', '-')} must be positive")
    if args.warmup_keys < 0 or (args.keys + args.warmup_keys) % 2:
        parser.error("--keys plus --warmup-keys must be even and warm-up nonnegative")
    started = time.monotonic()
    raw = run(args)
    raw["elapsed_seconds"] = round(time.monotonic() - started, 1)
    Path(args.out).write_text(json.dumps(raw, indent=1) + "\n", encoding="utf-8")
    log(f"raw results written to {args.out} ({raw['elapsed_seconds']} s)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
