#!/usr/bin/env python3
"""A plain TCP front for a throwaway rex whose links a test can cut.

Usage: python3 -I -B cut_proxy.py HOST:PORT

It listens on a free port of 127.0.0.1, prints the port on one line, and
relays each connection to HOST:PORT. A "cut" line on stdin closes every
relayed connection and closes each new one at once, as a network that went
away; "cut data" does so only to data streams (a request for /api/data),
leaving the control link up, and "cut control" only to the rest, leaving
data streams up; "orphan data" closes each data stream's rex end alone and
leaves nom's open, unread, until nom sends on it, as a server end lost while
the network was away, and "orphan control" does so to the rest; "hold"
drops what rex sends from then on, so none of its answers arrives, and "hold
data" does so only on data streams; "restore control" ends a cut and keeps a
hold; "refuse"
closes every relayed connection and answers each new control link as a rex
of API revision 19 does, with a 1008 close, and closes each new data stream
at once, and "refuse control" does so to the rest, leaving data streams up;
"restore" relays again. Each command is answered "ok", except "dials", which
is answered with how many data streams nom has opened to it.
It ends when its stdin closes.
"""
import base64
import hashlib
import socket
import struct
import sys
import threading

REVISION_REFUSAL = b"no common API revision: server speaks 0 to 19, client needs 27 to 75; update the server"

lock = threading.Lock()
links = {}
orphans = set()
cut = None
holding = False
data_dials = 0


def is_data(first):
    return first.split(b"\r\n", 1)[0].split(b" ")[1:2] == [b"/api/data"]


def refuses(data):
    """Whether the cut closes a link, a data stream or not; under the lock."""
    return cut in ("all", "refuse") or (cut == "data" and data) or (cut in ("control", "refuse control") and not data)


def relay(source, sink, from_rex, data_stream):
    try:
        while True:
            data = source.recv(65536)
            if not data:
                break
            with lock:
                if not (from_rex and (holding == "all" or (holding == "data" and data_stream))):
                    sink.sendall(data)
    except OSError:
        pass
    finally:
        with lock:
            orphaned = source in orphans
        if not orphaned:
            drop((source, sink))


def drop(pair):
    with lock:
        links.pop(pair, None)
        links.pop(pair[::-1], None)
    for end in pair:
        close(end)


def close(end):
    try:
        end.shutdown(socket.SHUT_RDWR)
    except OSError:
        pass
    end.close()


def serve(listener, target):
    while True:
        try:
            conn, _ = listener.accept()
        except OSError:
            return
        threading.Thread(target=front, args=(conn, target), daemon=True).start()


def front(conn, target):
    global data_dials
    try:
        first = conn.recv(65536)
    except OSError:
        first = b""
    data = is_data(first)
    with lock:
        data_dials += data
        refusing = refuses(data)
        revision = cut in ("refuse", "refuse control") and not data
    if first and revision:
        refuse_revision(conn, first)
        return
    if not first or refusing:
        conn.close()
        return
    try:
        plain = socket.create_connection(target)
        plain.sendall(first)
    except OSError:
        conn.close()
        return
    with lock:
        links[(conn, plain)] = data
    threading.Thread(target=relay, args=(conn, plain, False, data), daemon=True).start()
    threading.Thread(target=relay, args=(plain, conn, True, data), daemon=True).start()


def refuse_revision(conn, first):
    key = next((line.split(b":", 1)[1].strip() for line in first.split(b"\r\n") if line.lower().startswith(b"sec-websocket-key:")), b"")
    accept = base64.b64encode(hashlib.sha1(key + b"258EAFA5-E914-47DA-95CA-C5AB0DC85B11").digest())
    close = struct.pack("!H", 1008) + REVISION_REFUSAL
    try:
        conn.sendall(b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: " + accept + b"\r\nSec-WebSocket-Protocol: rex.control.v1\r\n\r\n" + bytes([0x88, len(close)]) + close)
        conn.settimeout(5)
        conn.recv(65536)
    except OSError:
        pass
    conn.close()


def main(argv):
    global cut, holding
    host, port = argv[0].rsplit(":", 1)
    listener = socket.socket()
    listener.bind(("127.0.0.1", 0))
    listener.listen()
    print(listener.getsockname()[1], flush=True)
    threading.Thread(target=serve, args=(listener, (host, int(port))), daemon=True).start()
    for line in sys.stdin:
        word = line.strip()
        if word in ("cut", "cut data", "cut control", "refuse", "refuse control"):
            with lock:
                cut = {"cut": "all", "cut data": "data", "cut control": "control", "refuse": "refuse", "refuse control": "refuse control"}[word]
                held = [pair for pair, data in links.items() if refuses(data)]
            for pair in held:
                drop(pair)
        elif word in ("orphan data", "orphan control"):
            with lock:
                held = [plain for (_, plain), data in links.items() if data == (word == "orphan data")]
                orphans.update(held)
            for plain in held:
                close(plain)
        elif word in ("hold", "hold data"):
            with lock:
                holding = "data" if word == "hold data" else "all"
        elif word == "restore control":
            with lock:
                cut = None
        elif word == "restore":
            with lock:
                cut = None
                holding = False
        elif word == "dials":
            with lock:
                print(data_dials, flush=True)
            continue
        print("ok", flush=True)
    listener.close()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
