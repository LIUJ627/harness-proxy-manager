import ipaddress
import selectors
import socket
import socketserver
import struct
import sys
from pathlib import Path

ready, log = map(Path, sys.argv[1:])


class Connection(socketserver.StreamRequestHandler):
    def handle(self):
        self.connection.settimeout(12)
        greeting = self.rfile.read(2)
        if len(greeting) != 2 or greeting[0] != 5:
            return
        if 0 not in self.rfile.read(greeting[1]):
            self.wfile.write(b"\x05\xff")
            return
        self.wfile.write(b"\x05\x00")
        request = self.rfile.read(4)
        if len(request) != 4 or request[0] != 5:
            return
        if request[1] != 1:
            self.respond(7)
            return
        family = request[3]
        if family == 1:
            dest = str(ipaddress.IPv4Address(self.rfile.read(4)))
        elif family == 4:
            dest = str(ipaddress.IPv6Address(self.rfile.read(16)))
        elif family == 3:
            dest = self.rfile.read(self.rfile.read(1)[0]).decode("ascii").lower()
        else:
            self.respond(8)
            return
        port, = struct.unpack("!H", self.rfile.read(2))
        if port != 443:
            self.respond(2)
            return
        if family in (1, 4):
            if not ipaddress.ip_address(dest).is_global:
                self.respond(2)
                return
        elif not dest.endswith((".google.com", ".googleapis.com", ".gstatic.com", ".googleusercontent.com")):
            self.respond(2)
            return

        try:
            upstream = socket.create_connection((dest, port), timeout=7)
        except OSError:
            self.respond(4)
            return

        with upstream, selectors.DefaultSelector() as events:
            with log.open("a", encoding="ascii") as output:
                output.write(f"CONNECT {dest} {port}\n")
            self.respond(0)
            events.register(self.connection, selectors.EVENT_READ, upstream)
            events.register(upstream, selectors.EVENT_READ, self.connection)
            while changes := events.select(timeout=20):
                for event, _ in changes:
                    data = event.fileobj.recv(65536)
                    if not data:
                        return
                    event.data.sendall(data)

    def respond(self, code):
        self.wfile.write(bytes((5, code, 0, 1, 0, 0, 0, 0, 0, 0)))


class Proxy(socketserver.ThreadingTCPServer):
    daemon_threads = True

    def handle_error(self, request, client_address):
        pass


with Proxy(("127.0.0.1", 0), Connection) as server:
    ready.write_text(str(server.server_address[1]), encoding="ascii")
    server.serve_forever()
