import re
import selectors
import socket
import socketserver
import sys
from pathlib import Path

ready = Path(sys.argv[1])
trace = Path(sys.argv[2])


def allowed(host):
    return host.endswith((".google.com", ".googleapis.com", ".gstatic.com", ".googleusercontent.com", ".gvt1.com"))


class Tunnel(socketserver.StreamRequestHandler):
    def handle(self):
        self.connection.settimeout(10)
        line = self.rfile.readline(4096).decode("ascii", "replace").strip()
        match = re.fullmatch(r"CONNECT ([a-zA-Z0-9.-]+):443 HTTP/1\.[01]", line)
        if not match:
            return

        host = match[1].lower()
        with trace.open("a", encoding="ascii") as output:
            output.write(f"{self.client_address[1]} {host}\n")

        for _ in range(100):
            if self.rfile.readline(4096) in (b"\r\n", b"\n", b""):
                break
        else:
            return
        if not allowed(host):
            self.wfile.write(b"HTTP/1.1 403 Forbidden\r\nConnection: close\r\n\r\n")
            return

        try:
            upstream = socket.create_connection((host, 443), timeout=6)
        except OSError:
            self.wfile.write(b"HTTP/1.1 502 Bad Gateway\r\nConnection: close\r\n\r\n")
            return

        with upstream, selectors.DefaultSelector() as events:
            self.wfile.write(b"HTTP/1.1 200 Connection established\r\n\r\n")
            events.register(self.connection, selectors.EVENT_READ, upstream)
            events.register(upstream, selectors.EVENT_READ, self.connection)
            while changes := events.select(timeout=20):
                for event, _ in changes:
                    chunk = event.fileobj.recv(65536)
                    if not chunk:
                        return
                    event.data.sendall(chunk)


class Proxy(socketserver.ThreadingTCPServer):
    daemon_threads = True

    def handle_error(self, request, client_address):
        pass


with Proxy(("127.0.0.1", 0), Tunnel) as server:
    ready.write_text(str(server.server_address[1]), encoding="ascii")
    server.serve_forever()
