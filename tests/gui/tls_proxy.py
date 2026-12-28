#!/usr/bin/env python3
"""A TLS front for a throwaway rex, for the window tests.

Usage: python3 -I -B tls_proxy.py CERT KEY HOST:PORT

It serves CERT on a free port of 127.0.0.1, prints the port on one line,
and relays each connection, decrypted, to HOST:PORT over plain TCP. It ends
when its stdin closes, so the test that started it stops it by closing the
pipe.
"""
import os
import socket
import ssl
import sys
import threading

data_link = None
taking = threading.Event()
taking.set()
half_record = b"\x17\x03\x03\x00\x40" + bytes(8)


class Link:
    def __init__(self, conn):
        self.conn = conn
        self.lock = threading.Lock()
        self.stalled = False


def relay(source, sink, link=None):
    try:
        while True:
            if link is None:
                taking.wait()
            data = source.recv(65536)
            if not data:
                break
            if link is None:
                sink.sendall(data)
            else:
                with link.lock:
                    if not link.stalled:
                        sink.sendall(data)
    except OSError:
        pass
    finally:
        for end in (source, sink) if not (link and link.stalled) else ():
            try:
                end.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass


def front(conn, context, target):
    global data_link
    try:
        secure = context.wrap_socket(conn, server_side=True)
    except OSError:
        conn.close()
        return
    try:
        plain = socket.create_connection(target)
        first = secure.recv(65536)
        plain.sendall(first)
    except OSError:
        secure.close()
        return
    link = Link(secure)
    if first.split(b"\r\n", 1)[0].split(b" ")[1:2] == [b"/api/data"]:
        data_link = link
    threading.Thread(target=relay, args=(secure, plain), daemon=True).start()
    relay(plain, secure, link)


def serve(listener, context, target):
    while True:
        try:
            conn, _ = listener.accept()
        except OSError:
            return
        threading.Thread(target=front, args=(conn, context, target), daemon=True).start()


def main(argv):
    cert, key, target = argv
    host, port = target.rsplit(":", 1)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(cert, key)
    listener = socket.socket()
    listener.bind(("127.0.0.1", 0))
    listener.listen()
    print(listener.getsockname()[1], flush=True)
    threading.Thread(target=serve, args=(listener, context, (host, int(port))), daemon=True).start()
    for line in sys.stdin:
        link = data_link
        if line.strip() == "hold" and link:
            with link.lock:
                link.stalled = True
                os.write(link.conn.fileno(), half_record)
        if line.strip() == "full":
            taking.clear()
            threading.Timer(.5, taking.set).start()
        print("ok", flush=True)
    listener.close()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
