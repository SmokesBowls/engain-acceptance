"""Foundry's sandbox egress: the only network path out of a Foundry Hermes turn.

Every Foundry turn runs in its own empty network namespace (bwrap --unshare-net), so
it cannot reach EngAIn's runtime (8080), authority (8765), presence (8767), facade
(8090) or anything else on this machine. When the dock's config names a non-empty
network_allow list, hermes_bridge.gd's wrapper starts two halves of this script:

  serve  outside the sandbox, on a private unix socket. It answers only HTTP CONNECT
         to a host:port that is exactly on the allowlist, and only when every address
         that host resolves to is globally routable (never loopback, private,
         link-local, multicast, reserved or unspecified), then connects to the
         address it checked. Anything else gets 403 and nothing is opened.
  relay  inside the sandbox, on 127.0.0.1:<port> of the turn's own loopback, forwarding
         each connection to that socket. Hermes uses it through HTTPS_PROXY.

  forward  outside the sandbox, on a second private unix socket, only when the turn's
         provider is a local one the dock's config names (local_inference): every
         connection goes to that ONE fixed loopback host:port (e.g. Ollama's
         127.0.0.1:11434), set by the wrapper, never chosen by the turn. Its relay
         listens on the same port of the turn's own loopback.
The wrapper kills `serve` when the turn ends; `serve` also exits on its own when its
parent shell is gone. Standard library only; this script never reads credentials.
"""

from __future__ import annotations

import argparse
import ipaddress
import os
import re
import socket
import socketserver
import sys
import threading
import time

MAX_HEADER_BYTES = 8192
CONNECT_TIMEOUT_S = 15.0
_ENTRY = re.compile(r"^([a-z0-9]([a-z0-9-]*[a-z0-9])?)(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+:([0-9]{1,5})$")
_REQUEST_LINE = re.compile(r"^CONNECT ([^\s:]+):([0-9]{1,5}) HTTP/1\.[01]$")


def parse_allowlist(entries: list[str]) -> frozenset[tuple[str, int]]:
    allowed = set()
    for entry in entries:
        match = _ENTRY.fullmatch(entry)
        port = int(match.group(5)) if match else 0
        if not match or not 1 <= port <= 65535 or _is_ip_literal(entry.rsplit(":", 1)[0]):
            raise ValueError(f"not a named host:port allowlist entry: {entry!r}")
        allowed.add((entry.rsplit(":", 1)[0], port))
    return frozenset(allowed)


def _is_ip_literal(host: str) -> bool:
    try:
        ipaddress.ip_address(host)
    except ValueError:
        return False
    return True


def is_global(address: str) -> bool:
    ip = ipaddress.ip_address(address.split("%", 1)[0])
    if isinstance(ip, ipaddress.IPv6Address) and ip.ipv4_mapped is not None:
        ip = ip.ipv4_mapped
    return ip.is_global and not ip.is_multicast


def resolve_checked(host: str, port: int, resolver=socket.getaddrinfo, global_check=is_global) -> tuple | None:
    """The first resolved address, or None when any resolved address is not globally routable."""
    try:
        infos = resolver(host, port, type=socket.SOCK_STREAM)
    except OSError:
        return None
    if not infos or not all(global_check(info[4][0]) for info in infos):
        return None
    return infos[0]


def _pipe(source: socket.socket, sink: socket.socket) -> None:
    try:
        while True:
            data = source.recv(65536)
            if not data:
                break
            sink.sendall(data)
    except OSError:
        pass
    finally:
        try:
            sink.shutdown(socket.SHUT_WR)
        except OSError:
            pass


def tunnel(a: socket.socket, b: socket.socket) -> None:
    other = threading.Thread(target=_pipe, args=(b, a), daemon=True)
    other.start()
    _pipe(a, b)
    other.join()


def make_serve_handler(allowed: frozenset[tuple[str, int]], resolver=socket.getaddrinfo, global_check=is_global):
    class Handler(socketserver.BaseRequestHandler):
        def handle(self) -> None:
            client: socket.socket = self.request
            header = b""
            while b"\r\n\r\n" not in header:
                chunk = client.recv(1024)
                if not chunk or len(header) + len(chunk) > MAX_HEADER_BYTES:
                    return
                header += chunk
            line = header.split(b"\r\n", 1)[0].decode("latin-1")
            match = _REQUEST_LINE.fullmatch(line)
            host, port = (match.group(1).lower(), int(match.group(2))) if match else ("", 0)
            info = resolve_checked(host, port, resolver, global_check) if (host, port) in allowed else None
            if info is None:
                print(f"foundry egress refused: {line[:200]!r}", file=sys.stderr, flush=True)
                client.sendall(b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n")
                return
            family, kind, proto, _, address = info
            upstream = socket.socket(family, kind, proto)
            upstream.settimeout(CONNECT_TIMEOUT_S)
            try:
                upstream.connect(address)
            except OSError:
                client.sendall(b"HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n")
                upstream.close()
                return
            upstream.settimeout(None)
            client.sendall(b"HTTP/1.1 200 Connection established\r\n\r\n")
            rest = header.split(b"\r\n\r\n", 1)[1]
            if rest:
                upstream.sendall(rest)
            with upstream:
                tunnel(client, upstream)

    return Handler


class _UnixServer(socketserver.ThreadingMixIn, socketserver.UnixStreamServer):
    daemon_threads = True


class _TcpServer(socketserver.ThreadingMixIn, socketserver.TCPServer):
    daemon_threads = True
    allow_reuse_address = True


def _exit_with_parent(parent: int) -> None:
    while os.getppid() == parent:
        time.sleep(1.0)
    os._exit(0)


def serve(socket_path: str, allow: list[str]) -> None:
    server = _UnixServer(socket_path, make_serve_handler(parse_allowlist(allow)))
    os.chmod(socket_path, 0o600)
    threading.Thread(target=_exit_with_parent, args=(os.getppid(),), daemon=True).start()
    server.serve_forever()


_LOCAL_TARGET = re.compile(r"^127\.0\.0\.1:([0-9]{1,5})$")
ENGAIN_PORTS = frozenset({8080, 8090, 8765, 8767})


def parse_local_target(target: str) -> tuple[str, int]:
    """A local inference endpoint: loopback only, never one of EngAIn's ports."""
    m = _LOCAL_TARGET.match(target)
    port = int(m.group(1)) if m else 0
    if not m or not 1 <= port <= 65535 or port in ENGAIN_PORTS:
        raise ValueError(f"local inference target {target!r} must be 127.0.0.1:<port>, never an EngAIn port")
    return "127.0.0.1", port


def forward(socket_path: str, target: str) -> None:
    address = parse_local_target(target)

    class Handler(socketserver.BaseRequestHandler):
        def handle(self) -> None:
            try:
                upstream = socket.create_connection(address, timeout=CONNECT_TIMEOUT_S)
            except OSError:
                return
            upstream.settimeout(None)
            with upstream:
                tunnel(self.request, upstream)

    server = _UnixServer(socket_path, Handler)
    os.chmod(socket_path, 0o600)
    threading.Thread(target=_exit_with_parent, args=(os.getppid(),), daemon=True).start()
    server.serve_forever()


def relay(socket_path: str, port: int) -> None:
    class Handler(socketserver.BaseRequestHandler):
        def handle(self) -> None:
            upstream = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            try:
                upstream.connect(socket_path)
            except OSError:
                return
            with upstream:
                tunnel(self.request, upstream)

    _TcpServer(("127.0.0.1", port), Handler).serve_forever()


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(dest="mode", required=True)
    s = sub.add_parser("serve")
    s.add_argument("--socket", required=True)
    s.add_argument("--allow", action="append", default=[])
    f = sub.add_parser("forward")
    f.add_argument("--socket", required=True)
    f.add_argument("--target", required=True)
    r = sub.add_parser("relay")
    r.add_argument("--socket", required=True)
    r.add_argument("--port", type=int, required=True)
    args = parser.parse_args(argv)
    if args.mode == "serve":
        serve(args.socket, args.allow)
    elif args.mode == "forward":
        forward(args.socket, args.target)
    else:
        relay(args.socket, args.port)
    return 0


if __name__ == "__main__":
    sys.exit(main())
