"""Run prediction wire fixtures on a private socket helper or an embedded test dylib."""
import argparse
import ctypes
import os
import socket
import sqlite3
import struct
import subprocess
import tempfile
import time
from contextlib import ExitStack
from pathlib import Path

HEADER = struct.Struct("<4sHHHHIQQQI")
SCHEMA = struct.pack("<HH", 1, 0)
PROBE = b"CASP\x01\x00\x01\x00"


def string(value):
    data = value.encode("utf-8")
    return struct.pack("<I", len(data)) + data


def key(text="", special=0):
    return struct.pack("<HHHHIIIQ", 2, 0, special, 0, 0, 0, 0, 0) + string(text) + bytes(4)


def read_exact(connection, size):
    data = bytearray()
    while len(data) < size:
        part = connection.recv(size - len(data))
        if not part:
            raise EOFError("helper disconnected")
        data.extend(part)
    return bytes(data)


def socket_exchange(stack, path):
    connection = stack.enter_context(socket.socket(socket.AF_UNIX))
    connection.settimeout(5)
    connection.connect(str(path))

    def send(frame):
        connection.sendall(frame)
        header = read_exact(connection, HEADER.size)
        return header + read_exact(connection, HEADER.unpack(header)[-1])
    return send


def embed_exchange(stack, library, dictionary, database, resource_dir):
    lib = ctypes.CDLL(str(library.resolve()))
    lib.cassotis_core_set_option(b"char_lm", 0)
    status = lib.cassotis_core_open(*(os.fsencode(p) for p in
        (dictionary, database, resource_dir, database.parent)))
    assert status == 0, status
    stack.callback(lib.cassotis_core_close)

    def send(frame):
        # Every request, including Choose and CreateContext, gets a too-small
        # buffer twice. The third call must return the original reply.
        small = ctypes.create_string_buffer(8)
        size = lib.cassotis_core_dispatch(frame, len(frame), small, len(small))
        assert size >= HEADER.size and small.raw == bytes(len(small))
        assert lib.cassotis_core_dispatch(frame, len(frame), small, len(small)) == size
        out = ctypes.create_string_buffer(size)
        assert lib.cassotis_core_dispatch(frame, len(frame), out, size) == size
        return out.raw
    return send


class Client:
    def __init__(self, send):
        self.send = send
        self.request = self.generation = 0
        self.call(5)

    def call(self, kind, payload=b"", invalid=False):
        self.request += 1
        if kind in (7, 8, 9, 10, 24):
            self.generation += 1
        frame = HEADER.pack(b"CSIM", 1, 0, kind, 0, 0, self.request, 1, self.generation, len(payload)) + payload
        reply = self.send(frame)
        magic, major, minor, answer, reserved, flags, request, context, generation, size = HEADER.unpack_from(reply)
        expected = 15 if invalid else {3: 4, 10: 11, 23: 11, 24: 11}.get(kind, kind)
        assert (magic, major, minor, answer, reserved, flags, request, context, generation, size) == (
            b"CSIM", 1, 0, expected, 0, 3 if invalid else 1, self.request, 1, self.generation, len(reply) - HEADER.size)
        return reply[HEADER.size:]


def partial(client):
    state = client.call(12, SCHEMA + bytes(1))
    assert state[:2] == bytes((10, 0)) and state[-1] == 0
    return state


def learning_rows(database):
    with sqlite3.connect(database) as db:
        return list(db.iterdump())


def verify(current, old, other, database, expected_default):
    assert current.call(3, b"hello") == b"hello"
    assert current.call(3, PROBE) == b"CASA" + PROBE[4:]
    state = partial(current)
    assert state[-2] == expected_default, "unexpected prediction default in a fresh dictionary"
    phrases = struct.pack("<I", 1) + string("ppcs") + string("协议测试")
    current.call(13, state[:-2] + bytes((1, 1)) + phrases)
    assert current.call(12).endswith(phrases)
    current.call(13, partial(current))
    if old:
        # Both connections use external context ID 1. Legacy partial updates
        # have neither a prediction flag nor a custom phrase list.
        legacy = old.call(12, SCHEMA + bytes(1))
        assert legacy[:2] == bytes((8, 0))
        old.call(13, legacy)
        assert old.call(12)[:2] == bytes((9, 0))
        old.call(23, b"", invalid=True)
    assert partial(current)[-2:] == bytes((1, 0)) and current.call(12).endswith(phrases)
    current.call(13, partial(current)[:-1] + bytes((1,)) + bytes(4))
    assert current.call(12).endswith(bytes((1, 1)) + bytes(4))
    for payload in (b"", SCHEMA + bytes(24), SCHEMA + bytes(4200)):
        current.call(23, payload, invalid=True)
    current.call(13, partial(current)[:-2] + bytes((2, 0)), invalid=True)

    current.call(8, SCHEMA + bytes((1,)))
    for char in "nuli":
        current.call(10, key(char))
    commit = current.call(10, key(special=5))
    assert commit[:2] == bytes((8, 0)) and commit[-9] == 1 and string("努力") in commit
    token = struct.unpack_from("<Q", commit, len(commit) - 8)[0]
    if other:
        assert other.call(3, PROBE) == b"CASA" + PROBE[4:]
        other.call(8, SCHEMA + bytes((1,)))
        for char in "nuli":
            other.call(10, key(char))
        own_commit = other.call(10, key(special=5))
        own_token = struct.unpack_from("<Q", own_commit, len(own_commit) - 8)[0]
        assert own_token != token
        foreign = SCHEMA + struct.pack("<QQQ", token, 2, 4) + string("努力")
        assert other.call(23, foreign)[4] == 0
        own = SCHEMA + struct.pack("<QQQ", own_token, 2, 4) + string("努力")
        assert other.call(23, own)[-9] == 2
    snapshot = learning_rows(database)
    observed = SCHEMA + struct.pack("<QQQ", token, 2, 4) + string("努力")
    if old:
        old.call(23, observed, invalid=True)
    listing = current.call(23, observed)
    assert listing[-9] == 2 and struct.unpack_from("<i", listing, 8)[0] == -1
    assert string("学习") in listing and current.call(23, observed)[4] == 0
    def choose(epoch, seq, rev, slot, word):
        return SCHEMA + struct.pack("<QQQQi", token, epoch, seq, rev, slot) + string(word)
    current.call(24, choose(2, 5, token, 5, "学习"), invalid=True)
    for wrong in (choose(9, 5, token, 0, "学习"), choose(2, 4, token, 0, "学习"),
                  choose(2, 5, token + 1, 0, "学习"), choose(2, 5, token, 0, "工作")):
        assert current.call(24, wrong)[4] == 0
    selection = choose(2, 5, token, 0, "学习")
    append = current.call(24, selection)
    assert append[-9] == 3 and string("学习") in append and current.call(24, selection)[4] == 0
    next_token = struct.unpack_from("<Q", append, len(append) - 8)[0]
    listing = current.call(23, SCHEMA + struct.pack("<QQQ", next_token, 2, 5) + string("努力学习"))
    assert listing[-9] == 2 and string("方法") in listing
    assert learning_rows(database) == snapshot, "prediction wrote to the user database"
    current.call(25, SCHEMA + struct.pack("<QQQ", next_token, 2, 6))
    assert learning_rows(database) == snapshot, "cancellation changed the user database"
    for char in "mingtian":
        current.call(10, key(char))
    assert string("明天") in current.call(10, key(special=5))
    assert learning_rows(database) != snapshot, "ordinary pinyin stopped learning"
    # The pinyin completion key and punctuation-triggered commit use their
    # existing routes and must never start a post-commit suggestion chain.
    for event in (key(special=6), key(".")):
        current.call(7)
        for char in "nuli":
            current.call(10, key(char))
        assert current.call(10, event)[:2] != bytes((8, 0))
    english = bytearray(partial(current))
    english[4] = 1
    current.call(13, english)
    assert current.call(10, key("a"))[:2] != bytes((8, 0))
    english[4] = 0
    english[-2] = 0
    current.call(13, english)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--engine", type=Path)
    mode.add_argument("--embedded", type=Path, help="macOS dylib linked from the iOS embedded engine")
    parser.add_argument("dictionary", type=Path)
    parser.add_argument("--expect-default", type=int, choices=(0, 1), default=1,
                        help="expected preference in a fresh user dictionary")
    args = parser.parse_args()
    dictionary = args.dictionary.resolve()
    resources = Path(__file__).resolve().parents[2] / "data"
    with tempfile.TemporaryDirectory(prefix="cassotis-wire-", dir="/tmp") as folder:
        root = Path(folder)
        database = root / "user.db"
        for reopened in (False, True):
            with ExitStack() as stack:
                old = other = None
                if args.engine:
                    path = root / "engine.sock"
                    proc = subprocess.Popen([args.engine, "--serve", "--socket", path,
                        "--dictionary", dictionary, "--user-dictionary", database],
                        env={**os.environ, "CASSOTIS_MODEL_DIRECTORY": str(root / "no-model")})
                    stack.callback(proc.wait, 5)
                    stack.callback(proc.terminate)
                    for attempt in range(200):
                        try:
                            current = Client(socket_exchange(stack, path))
                            break
                        except (FileNotFoundError, ConnectionRefusedError):
                            if proc.poll() is not None or attempt == 199:
                                raise
                            time.sleep(0.025)
                    old = Client(socket_exchange(stack, path))
                    other = Client(socket_exchange(stack, path))
                else:
                    current = Client(embed_exchange(stack, args.embedded, dictionary, database, resources))
                if reopened:
                    current.call(3, PROBE)
                    assert partial(current)[-2] == 0
                else:
                    verify(current, old, other, database, args.expect_default)
    print("PASS: negotiation, settings, stale actions, repeated receipts, learning and restart")


if __name__ == "__main__":
    main()
