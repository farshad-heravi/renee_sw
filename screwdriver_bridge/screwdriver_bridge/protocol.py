"""UDP link to the screwdriver firmware (renee_screwdriver_gripper.ino). No ROS dependency.

Frames are ASCII lines  <lead><body>*<CRC-8 hex>\\n  (lead '#' = command/reply, '!' = event).
See the header of the firmware for the full protocol.
"""
import random
import socket
import threading
import time
from dataclasses import dataclass

MODE_NAMES = ('IDLE', 'SCREW_SLOW', 'SCREW_FAST', 'UNSCREW_SLOW', 'UNSCREW_FAST')
NACK_REASONS = {
    1: 'bad argument',
    2: 'unknown command',
    3: 'busy (not IDLE)',
    4: 'duration longer than the screwdriver max-on limit',
    5: 'mode not available (fast modes are disabled in the firmware)',
}
END_REASONS = {
    0: 'completed',
    1: 'stopped by the screwdriver: no heartbeat from the bridge',
    2: 'stopped by the screwdriver: max-on safety limit',
    3: 'stopped: replaced by a newer command',
    4: 'stopped by the screwdriver: WiFi link lost',
}
FLAG_FAILSAFE, FLAG_SERVO_ON, FLAG_SAVED, FLAG_LOW_BATT, FLAG_MAX_ON = 1, 2, 4, 8, 16
FLAG_BOOT_BROWNOUT, FLAG_BOOT_WATCHDOG = 32, 64
RUN_MIN_MS, RUN_MAX_MS = 50, 600000


def crc8(data: bytes) -> int:
    c = 0
    for b in data:
        c ^= b
        for _ in range(8):
            c = ((c << 1) ^ 0x07) & 0xFF if c & 0x80 else (c << 1) & 0xFF
    return c


def make_frame(lead: str, body: str) -> bytes:
    return f'{lead}{body}*{crc8(body.encode()):02X}\n'.encode()


def parse_frame(line: str):
    """(lead, body) for a frame with a valid CRC, else None."""
    line = line.strip()
    if len(line) < 4 or line[0] not in '#!' or line[-3] != '*':
        return None
    body = line[1:-3]
    try:
        ok = int(line[-2:], 16) == crc8(body.encode())
    except ValueError:
        return None
    return (line[0], body) if ok else None


@dataclass
class BoardStatus:
    state: int
    angle_deg: int
    battery_mv: int
    flags: int
    received: float          # time.monotonic() of reception


@dataclass
class Result:
    success: bool
    state: int
    message: str


class ScrewdriverLink:
    """Thread-safe client. start() opens the socket and starts the receive and heartbeat
    threads; set_mode() blocks until the screwdriver answers (and, for timed runs, until
    the run is over)."""

    def __init__(self, host, port=4210, heartbeat_period=0.25, ack_timeout=0.3, retries=5,
                 link_timeout=1.5, completion_margin=2.0, log=None):
        self.host, self.port = host, port
        self.heartbeat_period = heartbeat_period
        self.ack_timeout = ack_timeout
        self.retries = retries
        self.link_timeout = link_timeout
        self.completion_margin = completion_margin
        self._log = log or (lambda level, msg: None)
        self.status = None                    # latest BoardStatus
        self.last_rx = 0.0
        self._lock = threading.Lock()         # protects _acks, _done, _seq
        self._cmd_lock = threading.Lock()     # one command waiting for its ACK at a time
        self._acks = {}                       # seq -> [Event, (kind, value)]
        self._done = {}                       # seq -> [Event, why]
        self._seq = random.randrange(256)     # random start: not taken for a retry after a restart
        self._stop = threading.Event()
        self._sock = None
        self._threads = []

    # ------------------------------------------------------------------ lifecycle
    def start(self):
        self.addr = (socket.gethostbyname(self.host), self.port)
        self._sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self._sock.bind(('', 0))
        self._sock.settimeout(0.1)
        self._stop.clear()
        self._threads = [threading.Thread(target=self._rx_loop, daemon=True),
                         threading.Thread(target=self._heartbeat_loop, daemon=True)]
        for t in self._threads:
            t.start()

    def stop(self, release=True):
        if release and self._sock:
            try:
                self.set_mode(0)
            except (TimeoutError, OSError):
                pass
        self._stop.set()
        for t in self._threads:
            t.join(timeout=1.0)
        if self._sock:
            self._sock.close()
            self._sock = None

    # ------------------------------------------------------------------ state
    @property
    def link_ok(self) -> bool:
        return self.last_rx > 0 and time.monotonic() - self.last_rx < self.link_timeout

    @property
    def state(self) -> int:
        st = self.status
        return st.state if st else 0

    # ------------------------------------------------------------------ commands
    def command(self, cmd: str, expect_done=False):
        """Send one command, retrying with the same seq until ACK/NACK.
        Returns (seq, 'K' | 'N', value). Raises TimeoutError."""
        with self._cmd_lock:
            with self._lock:
                self._seq = (self._seq + 1) % 256
                seq = self._seq
                slot = [threading.Event(), None]
                self._acks[seq] = slot
                if expect_done:                       # register before sending: never miss it
                    self._done[seq] = [threading.Event(), None]
            try:
                for _ in range(self.retries):
                    self._send(f'{seq},{cmd}')
                    if slot[0].wait(self.ack_timeout):
                        kind, value = slot[1]
                        return seq, kind, value
                self.forget_run(seq)
                raise TimeoutError(f'no answer to {cmd!r} after {self.retries} attempts')
            finally:
                with self._lock:
                    self._acks.pop(seq, None)

    def forget_run(self, seq):
        with self._lock:
            self._done.pop(seq, None)

    def set_mode(self, mode: int, duration_s: float = 0.0) -> Result:
        """IDLE / run a mode. duration_s > 0: blocks until the run is over."""
        if not 0 <= mode < len(MODE_NAMES):
            return Result(False, self.state, f'invalid mode {mode} (0..{len(MODE_NAMES) - 1})')
        if not duration_s >= 0:                       # also rejects NaN
            return Result(False, self.state, f'invalid duration {duration_s}')
        ms = 0 if mode == 0 else int(round(duration_s * 1000))
        if ms:
            ms = max(ms, RUN_MIN_MS)
            if ms > RUN_MAX_MS:
                return Result(False, self.state, f'duration too long (max {RUN_MAX_MS / 1000:.0f} s)')
        cmd = f'S,{mode}' + (f',{ms}' if ms else '')

        for _ in range(2):
            seq, kind, value = self.command(cmd, expect_done=bool(ms))
            if kind == 'N':
                self.forget_run(seq)
                return Result(False, self.state, f'refused: {NACK_REASONS.get(value, value)}')
            if value == mode:
                break
            # the ACK reports another state: the board took this seq for a retry of an
            # older command (seq collision after a restart). Send again with a new seq.
            self.forget_run(seq)
        else:
            return Result(False, value, 'the screwdriver did not switch mode')

        name = MODE_NAMES[mode]
        if not ms:
            return Result(True, value, f'{name} active' if mode else 'IDLE')

        with self._lock:
            done = self._done.get(seq)
        try:
            if not done[0].wait(ms / 1000 + self.completion_margin):
                return Result(False, self.state, f'{name}: no completion message from the '
                                                 'screwdriver (link lost?)')
            why = done[1]
        finally:
            self.forget_run(seq)
        if why == 0:
            return Result(True, self.state, f'{name} for {ms / 1000:.2f} s completed')
        return Result(False, self.state, f'{name}: {END_REASONS.get(why, why)}')

    # ------------------------------------------------------------------ threads
    def _send(self, body: str):
        try:
            self._sock.sendto(make_frame('#', body), self.addr)
        except OSError as e:                          # e.g. network unreachable
            self._log('warn', f'send failed: {e}')

    def _heartbeat_loop(self):
        while not self._stop.wait(self.heartbeat_period):
            self._send(f'{self._seq},H')              # H keeps the run alive and us registered

    def _rx_loop(self):
        while not self._stop.is_set():
            try:
                data, _ = self._sock.recvfrom(512)
            except socket.timeout:
                continue
            except OSError:
                if self._stop.is_set():
                    break
                time.sleep(0.1)
                continue
            for raw in data.decode('ascii', 'replace').splitlines():
                frame = parse_frame(raw)
                if frame:
                    self._dispatch(*frame)

    def _dispatch(self, lead, body):
        parts = body.split(',')
        try:
            if lead == '#' and len(parts) == 3 and parts[1] in ('K', 'N'):
                seq = int(parts[0])
                with self._lock:
                    slot = self._acks.get(seq)
                    if slot and slot[1] is None:
                        slot[1] = (parts[1], int(parts[2]))
                        slot[0].set()
            elif lead == '!' and parts[0] == 'S' and len(parts) == 5:
                st, deg, mv, flags = (int(x) for x in parts[1:])
                self.status = BoardStatus(st, deg, mv, flags, time.monotonic())
            elif lead == '!' and parts[0] == 'D' and len(parts) == 3:
                seq, why = int(parts[1]), int(parts[2])
                with self._lock:
                    slot = self._done.get(seq)
                    if slot:
                        slot[1] = why
                        slot[0].set()
            else:
                return
        except ValueError:
            return
        self.last_rx = time.monotonic()
