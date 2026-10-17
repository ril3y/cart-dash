#!/usr/bin/env python3
"""EXCAR read-only TCP <-> serial bridge (Mac side, for the emulator / bench).

    TCP 5331  <->  FTDI serial 38400 8N1 (DTR on)  <->  EXCAR controller

The Dart TcpSerialLink connects here. Unlike a plain serial redirect, this
bridge PARSES every host->target FreeMASTER frame and forwards only frames that
are (a) complete, (b) correctly checksummed, (c) canonical, and (d) one of the
whitelisted READ-ONLY opcodes below. Anything else is answered locally with
INVCMD (2b 81 7f) and never reaches the controller. Every byte is logged to a
.hex file in the workbench format: "<unix-time> tx|rx <hex>"; blocked frames
are logged as "# blocked ..." comment lines.

Run by the owner, with the key fully on, using the workbench venv's pyserial:

    /Volumes/External/projects/binextool/bintelli-excar/.venv/bin/python \
        tools/excar_tcp_bridge.py --port /dev/cu.usbserial-CCC0GAUG

Self-test (no hardware: a loopback fake target stands in for the serial port):

    python3 tools/excar_tcp_bridge.py --selftest
"""
from __future__ import annotations

import argparse
import json
import pathlib
import socket
import sys
import threading
import time

SOB = 0x2B
INVCMD_REPLY = bytes([SOB, 0x81, 0x7F])

# THE whitelist (mirrors packages/excar_protocol/assets/opcode_whitelist.json;
# --selftest fails if they ever differ). Spec 4.2: exactly GETINFO, READMEM
# and READMEM_EX. GETINFOBRIEF (C8) and the READVAR forms (D0-D2, E0-E2) are
# reads but not approved. No write opcode (02/05 WRITEMEM*, E3/E4/F0
# WRITEVAR*) and no BREAK (BF) may ever be added here.
READ_ONLY_OPCODES = {
    0xC0: "GETINFO",
    0x01: "READMEM",
    0x04: "READMEM_EX",
}

# Exact data length of each slow (LEN-carrying) command: size + addr16 /
# size + addr32. Anything longer would overrun the controller's 43-byte
# command buffer, so it is answered locally with INVCMD.
SLOW_DATA_LEN = {
    0x01: 3,
    0x04: 5,
}

WHITELIST_JSON = (pathlib.Path(__file__).resolve().parents[1]
                  / "packages" / "excar_protocol" / "assets" / "opcode_whitelist.json")


def checksum(body: bytes) -> int:
    return (-sum(body)) & 0xFF


def stuff(body: bytes) -> bytes:
    return body.replace(bytes([SOB]), bytes([SOB, SOB]))


def encode(cmd: int, data: bytes = b"") -> bytes:
    """Canonical host frame (used to re-encode what we forward)."""
    body = bytes([cmd]) + (data if cmd >= 0xC0 else bytes([len(data)]) + data)
    return bytes([SOB]) + stuff(body + bytes([checksum(body)]))


def fast_len(cmd: int) -> int:
    return ((cmd & 0x30) >> 4) * 2


class HostFrameParser:
    """Incremental parser for the host->target byte stream.

    Yields ("frame", body) for every complete de-stuffed frame (CMD..CS) and
    ("garbage", bytes) for bytes outside any frame. Frame length comes from
    the command: fast (>= 0xC0) = 1 + payload + CS, slow = 2 + LEN + CS.
    """

    MAX_BODY = 2 + 255 + 1

    def __init__(self) -> None:
        self.body = bytearray()
        self.in_frame = False
        self.last_sob = False
        self.garbage = bytearray()

    def _need(self) -> int | None:
        if not self.body:
            return None
        cmd = self.body[0]
        if cmd >= 0xC0:
            return 1 + fast_len(cmd) + 1
        if len(self.body) < 2:
            return None
        return 2 + self.body[1] + 1

    def feed(self, data: bytes):
        out = []
        for b in data:
            if b == SOB:
                if self.last_sob:          # escaped literal
                    self.last_sob = False
                    if self.in_frame:
                        self.body.append(SOB)
                        out.extend(self._maybe_done())
                    else:
                        self.garbage += bytes([SOB, SOB])
                    continue
                self.last_sob = True
                continue
            if self.last_sob:              # SOB + non-SOB: new frame
                self.last_sob = False
                if self.in_frame and self.body:
                    out.append(("garbage", bytes([SOB]) + stuff(bytes(self.body))))
                if self.garbage:
                    out.append(("garbage", bytes(self.garbage)))
                    self.garbage = bytearray()
                self.in_frame = True
                self.body = bytearray()
            if not self.in_frame:
                self.garbage.append(b)
                continue
            self.body.append(b)
            out.extend(self._maybe_done())
        return out

    def _maybe_done(self):
        need = self._need()
        if need is None or len(self.body) < need:
            if len(self.body) > self.MAX_BODY:
                self.in_frame = False
                bad = bytes(self.body)
                self.body = bytearray()
                return [("garbage", bad)]
            return []
        body = bytes(self.body[:need])
        self.in_frame = False
        self.body = bytearray()
        return [("frame", body)]


def vet(body: bytes) -> tuple[bytes | None, str]:
    """Returns (canonical frame to forward, "") or (None, reason)."""
    cmd = body[0]
    if cmd not in READ_ONLY_OPCODES:
        return None, f"opcode 0x{cmd:02X} not whitelisted"
    if sum(body) & 0xFF:
        return None, "bad checksum"
    data = body[1:-1] if cmd >= 0xC0 else body[2:-1]
    if cmd >= 0xC0 and len(data) != fast_len(cmd):
        return None, "bad fast-command length"
    if cmd < 0xC0 and len(data) != SLOW_DATA_LEN[cmd]:
        return None, f"bad LEN {len(data)} for {READ_ONLY_OPCODES[cmd]} (need {SLOW_DATA_LEN[cmd]})"
    frame = encode(cmd, data)
    return frame, ""


class HexLog:
    def __init__(self, path: str | None) -> None:
        self.fh = open(path, "a", buffering=1) if path else None
        self.lock = threading.Lock()

    def line(self, direction: str, data: bytes) -> None:
        if self.fh:
            with self.lock:
                self.fh.write(f"{time.time():.6f} {direction} {data.hex(' ')}\n")

    def note(self, text: str) -> None:
        if self.fh:
            with self.lock:
                self.fh.write(f"# {time.time():.6f} {text}\n")

    def close(self) -> None:
        if self.fh:
            self.fh.close()


class Bridge:
    def __init__(self, serial_port, host: str, port: int, log: HexLog, verbose: bool = False):
        self.ser = serial_port
        self.log = log
        self.verbose = verbose
        self.srv = socket.create_server((host, port))
        self.port = self.srv.getsockname()[1]
        self.client: socket.socket | None = None
        self.client_lock = threading.Lock()
        self.stop = threading.Event()
        self.forwarded = 0
        self.blocked = 0

    def serve_forever(self) -> None:
        threading.Thread(target=self._serial_reader, daemon=True).start()
        self.srv.settimeout(0.2)
        while not self.stop.is_set():
            try:
                conn, addr = self.srv.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            self.log.note(f"client {addr[0]}:{addr[1]} connected")
            if self.verbose:
                print(f"client {addr} connected", file=sys.stderr)
            with self.client_lock:
                self.client = conn
            self._client_loop(conn)
            with self.client_lock:
                self.client = None
            self.log.note("client disconnected")

    def _client_loop(self, conn: socket.socket) -> None:
        parser = HostFrameParser()
        conn.settimeout(0.2)
        while not self.stop.is_set():
            try:
                data = conn.recv(4096)
            except socket.timeout:
                continue
            except OSError:
                break
            if not data:
                break
            for kind, payload in parser.feed(data):
                if kind == "garbage":
                    self.blocked += 1
                    self.log.note(f"blocked garbage {payload.hex(' ')}")
                    continue
                frame, why = vet(payload)
                if frame is None:
                    self.blocked += 1
                    self.log.note(f"blocked ({why}) {payload.hex(' ')}")
                    try:
                        conn.sendall(INVCMD_REPLY)
                    except OSError:
                        return
                    continue
                self.ser.reset_input_buffer()     # PurgeComm before every send
                self.ser.write(frame)
                self.ser.flush()
                self.forwarded += 1
                self.log.line("tx", frame)
        try:
            conn.close()
        except OSError:
            pass

    def _serial_reader(self) -> None:
        while not self.stop.is_set():
            try:
                data = self.ser.read(256)
            except Exception as e:  # serial unplugged etc.
                self.log.note(f"serial error {e!r}")
                time.sleep(0.2)
                continue
            if not data:
                continue
            self.log.line("rx", data)
            with self.client_lock:
                c = self.client
            if c is not None:
                try:
                    c.sendall(data)
                except OSError:
                    pass

    def shutdown(self) -> None:
        self.stop.set()
        try:
            self.srv.close()
        except OSError:
            pass


def open_serial(port: str, baud: int):
    import serial  # pyserial (bintelli-excar/.venv)
    s = serial.Serial(port, baudrate=baud, bytesize=8, parity="N", stopbits=1,
                      timeout=0.01, xonxoff=False, rtscts=False, dsrdtr=False)
    s.dtr = True
    return s


# --------------------------------------------------------------- selftest --

class FakeTarget:
    """Loopback stand-in for the serial port: a tiny CM7-like target."""

    def __init__(self) -> None:
        self.ram = bytearray(0x10000)
        self.ram[0x7A:0x7A + 18] = bytes.fromhex("0000950004 00c9001300020003000100 0100".replace(" ", ""))
        self.ram[0xC0:0xC0 + 12] = bytes.fromhex("001300 14f012f812 00157c15".replace(" ", ""))
        self.rx = bytearray()
        self.lock = threading.Lock()
        self.seen: list[int] = []

    def reply(self, status: int, data: bytes = b"") -> bytes:
        body = bytes([status]) + data
        return bytes([SOB]) + stuff(body + bytes([checksum(body)]))

    def write(self, frame: bytes) -> None:
        p = HostFrameParser()
        for kind, body in p.feed(frame):
            assert kind == "frame", (kind, body)
            cmd = body[0]
            self.seen.append(cmd)
            if cmd == 0xC0:
                info = bytes([3, 0, 1, 2, 0, 0x2B]) + (4132).to_bytes(2, "little") + (0x8064).to_bytes(2, "little")
                out = self.reply(0, info + b"CM7 FreeMASTER".ljust(25, b"\0"))
            elif cmd == 0x04:
                n, a = body[2], int.from_bytes(body[3:7], "little")
                out = self.reply(0, bytes(self.ram[a:a + n]))
            else:
                out = self.reply(0x81)
            with self.lock:
                self.rx += out

    def flush(self) -> None:
        pass

    def read(self, n: int) -> bytes:
        time.sleep(0.002)
        with self.lock:
            out, self.rx = bytes(self.rx[:n]), self.rx[n:]
        return out

    def reset_input_buffer(self) -> None:
        with self.lock:
            self.rx.clear()

    def close(self) -> None:
        pass


def selftest() -> int:
    import tempfile
    checks = 0

    def check(cond: bool, what: str) -> None:
        nonlocal checks
        if not cond:
            raise AssertionError(what)
        checks += 1
        print(f"  ok  {what}")

    print("excar_tcp_bridge selftest (loopback fake target, no hardware)")
    shared = json.loads(WHITELIST_JSON.read_text())["opcodes"]
    check({int(k, 16): v for k, v in shared.items()} == READ_ONLY_OPCODES,
          "whitelist equals packages/excar_protocol/assets/opcode_whitelist.json")
    check(set(READ_ONLY_OPCODES) == {0xC0, 0x01, 0x04}, "whitelist is exactly C0, 01, 04 (spec 4.2)")
    check(set(SLOW_DATA_LEN) == {c for c in READ_ONLY_OPCODES if c < 0xC0}, "every slow opcode has an exact LEN")
    for bad in (0x02, 0x05, 0xE3, 0xE4, 0xF0, 0xBF, 0xC8, 0xD1, 0xE1):
        check(bad not in READ_ONLY_OPCODES, f"opcode 0x{bad:02X} not whitelisted")

    # Encoder vectors shared with the Dart tests.
    check(encode(0xC0) == bytes.fromhex("2bc040"), "GETINFO encodes as 2b c0 40")
    check(encode(0x04, bytes.fromhex("0cc0000000")) == bytes.fromhex("2b04050cc00000002b2b"),
          "READMEM_EX 12@0xC0 encodes with stuffed checksum 2b 2b")

    with tempfile.TemporaryDirectory() as td:
        logp = str(pathlib.Path(td) / "bridge.hex")
        log = HexLog(logp)
        fake = FakeTarget()
        br = Bridge(fake, "127.0.0.1", 0, log)
        t = threading.Thread(target=br.serve_forever, daemon=True)
        t.start()
        cli = socket.create_connection(("127.0.0.1", br.port), timeout=2)

        def ask(frame: bytes, want_len: int) -> bytes:
            cli.sendall(frame)
            buf = b""
            deadline = time.time() + 2
            while len(buf) < want_len and time.time() < deadline:
                cli.settimeout(max(0.01, deadline - time.time()))
                try:
                    chunk = cli.recv(4096)
                except socket.timeout:
                    break
                if not chunk:
                    break
                buf += chunk
            return buf

        r = ask(bytes.fromhex("2bc040"), 39)
        check(r.startswith(bytes.fromhex("2b000300010200 2b2b 241064 80".replace(" ", ""))) and b"CM7 FreeMASTER" in r,
              "GETINFO forwarded and answered (stuffed cmdBuffSize)")
        r = ask(bytes.fromhex("2b04051 27a0000006b".replace(" ", "")), 21)
        check(r == bytes.fromhex("2b0000009500040 0c90013000200030001000100 84".replace(" ", "")),
              "READMEM_EX 18@0x7A identity block forwarded and answered")
        r = ask(bytes.fromhex("2b04050cc00000002b2b"), 15)
        check(r[:2] == bytes([SOB, 0]) and len(r) >= 15, "frame with stuffed checksum forwarded intact")

        seen_before = list(fake.seen)
        for name, hx in (("WRITEMEM", "2b020301000000fa"), ("WRITEMEM_EX", "2b0506010000000000f4"),
                         ("WRITEVAR8", "2be37a000000a3"), ("WRITEVAR32", "2bf07a00000000000000 96".replace(" ", "")),
                         ("bad checksum READMEM_EX", "2b0405027a0000007c"), ("BREAK", "2bbf0041"),
                         ("GETINFOBRIEF", "2bc838"), ("READVAR16", "2bd17a00b5"),
                         ("READVAR16_EX", "2be17a000000a5"),
                         ("oversize READMEM_EX (LEN 200)", encode(0x04, bytes(200)).hex()),
                         ("oversize READMEM_EX (LEN 6)", encode(0x04, bytes([2, 0x7A, 0, 0, 0, 0])).hex()),
                         ("short READMEM (LEN 2)", encode(0x01, bytes([2, 0x7A])).hex())):
            r = ask(bytes.fromhex(hx), 3)
            check(r == INVCMD_REPLY, f"{name} blocked with local INVCMD")
        check(fake.seen == seen_before, "no blocked frame reached the serial side")

        r = b""
        frame = bytes.fromhex("2b0405027c00000079")
        cli.sendall(frame[:3])
        time.sleep(0.05)
        r = ask(frame[3:], 5)
        check(r == bytes.fromhex("2b0095006b"), "frame split across TCP packets is reassembled")

        n_before = len(fake.seen)
        r = ask(bytes.fromhex("ff0013") + bytes.fromhex("2bc040"), 39)
        check(len(fake.seen) == n_before + 1 and fake.seen[-1] == 0xC0,
              "garbage before SOB dropped, following frame forwarded")

        check(all(c in READ_ONLY_OPCODES for c in fake.seen), "serial side saw only whitelisted opcodes")
        cli.close()
        time.sleep(0.1)
        br.shutdown()
        t.join(timeout=2)
        log.close()
        text = pathlib.Path(logp).read_text()
        check(" tx 2b c0 40" in text and " rx 2b 00 03 00" in text, "hex log has tx/rx lines")
        check("# " in text and "blocked (opcode 0x02 not whitelisted)" in text, "hex log records blocked frames")
        check(br.blocked >= 13 and br.forwarded >= 5, f"counters: forwarded {br.forwarded}, blocked {br.blocked}")
    print(f"selftest OK ({checks} checks)")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--port", help="serial device, e.g. /dev/cu.usbserial-CCC0GAUG")
    ap.add_argument("--baud", type=int, default=38400)
    ap.add_argument("--host", default="127.0.0.1",
                    help="listen address (127.0.0.1 also serves the emulator via 10.0.2.2 / adb reverse)")
    ap.add_argument("--tcp-port", type=int, default=5331)
    ap.add_argument("--log", default=None, help="hex log path (default excar-bridge-<time>.hex)")
    ap.add_argument("--selftest", action="store_true", help="run against a loopback fake target and exit")
    ap.add_argument("-v", "--verbose", action="store_true")
    a = ap.parse_args()
    if a.selftest:
        return selftest()
    if not a.port:
        ap.error("--port is required (or --selftest)")
    log = HexLog(a.log or time.strftime("excar-bridge-%Y%m%d-%H%M%S.hex"))
    ser = open_serial(a.port, a.baud)
    br = Bridge(ser, a.host, a.tcp_port, log, a.verbose)
    print(f"bridging tcp {a.host}:{br.port} <-> {a.port} @ {a.baud} 8N1 (read-only whitelist)", file=sys.stderr)
    try:
        br.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        br.shutdown()
        ser.close()
        log.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
