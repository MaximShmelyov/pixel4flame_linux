#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Minimal forward HTTP proxy (GET/HEAD/POST + CONNECT) for giving the phone
package access over an SSH reverse tunnel before its WiFi is configured.

Host:   python -I tools/http-proxy.py 3128          (listens on 127.0.0.1 only)
Tunnel: ssh -R 3128:127.0.0.1:3128 user@172.16.42.1
Phone:  sudo env http_proxy=http://127.0.0.1:3128 https_proxy=http://127.0.0.1:3128 apk update
"""
import select
import socket
import socketserver
import sys
import urllib.parse

ALLOWED_PORTS = {80, 443}


class Handler(socketserver.StreamRequestHandler):
    def handle(self) -> None:
        line = self.rfile.readline(65536).decode("latin-1")
        if not line:
            return
        method, target, version = line.split()
        headers = []
        while True:
            h = self.rfile.readline(65536).decode("latin-1")
            if h in ("\r\n", "\n", ""):
                break
            headers.append(h)

        if method == "CONNECT":
            host, port = target.rsplit(":", 1)
            if int(port) not in ALLOWED_PORTS:
                self.wfile.write(b"HTTP/1.1 403 Forbidden\r\n\r\n")
                return
            upstream = socket.create_connection((host, int(port)), timeout=30)
            self.wfile.write(b"HTTP/1.1 200 Connection established\r\n\r\n")
            self.pipe(upstream)
            return

        url = urllib.parse.urlsplit(target)
        port = url.port or 80
        if url.scheme != "http" or port not in ALLOWED_PORTS:
            self.wfile.write(b"HTTP/1.1 403 Forbidden\r\n\r\n")
            return
        upstream = socket.create_connection((url.hostname, port), timeout=30)
        path = url.path or "/"
        if url.query:
            path += "?" + url.query
        fwd = [f"{method} {path} {version}\r\n"]
        fwd += [h for h in headers if not h.lower().startswith(("proxy-", "connection:"))]
        fwd.append("Connection: close\r\n\r\n")
        upstream.sendall("".join(fwd).encode("latin-1"))
        self.pipe(upstream)

    def pipe(self, upstream: socket.socket) -> None:
        client = self.connection
        socks = [client, upstream]
        try:
            while True:
                ready, _, _ = select.select(socks, [], [], 60)
                if not ready:
                    return
                for s in ready:
                    data = s.recv(65536)
                    if not data:
                        return
                    (upstream if s is client else client).sendall(data)
        finally:
            upstream.close()


class Server(socketserver.ThreadingMixIn, socketserver.TCPServer):
    daemon_threads = True
    allow_reuse_address = True


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 3128
    with Server(("127.0.0.1", port), Handler) as srv:
        print(f"proxy on 127.0.0.1:{port}", flush=True)
        srv.serve_forever()
