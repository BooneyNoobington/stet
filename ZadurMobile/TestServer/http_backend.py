#!/usr/bin/env python3
"""Smart-HTTP git server for the Zadur mobile spike: hands every request to `git http-backend`
(CGI). Only on 127.0.0.1, push allowed (repos need http.receivepack=true). Without options no
login and plain HTTP; with them, as a server like Gitea over HTTPS:

    python3 http_backend.py <folder with bare repos> [port] [--login user:password]
                            [--tls certificate.pem key.pem]
"""
import base64
import http.server
import os
import ssl
import subprocess
import sys

args = sys.argv[1:]
LOGIN = TLS = None
if "--login" in args:
    i = args.index("--login")
    LOGIN = args[i + 1]
    del args[i:i + 2]
if "--tls" in args:
    i = args.index("--tls")
    TLS = (args[i + 1], args[i + 2])
    del args[i:i + 3]
ROOT = os.path.abspath(args[0])
PORT = int(args[1]) if len(args) > 1 else 8080


class Handler(http.server.BaseHTTPRequestHandler):
    def logged_in(self):
        if LOGIN is None:
            return True
        given = self.headers.get("Authorization", "")
        if given.startswith("Basic ") and base64.b64decode(given[6:]).decode("utf-8", "replace") == LOGIN:
            return True
        # As Gitea: 401 with a Basic challenge, and the body read and dropped.
        length = int(self.headers.get("Content-Length") or 0)
        if length:
            self.rfile.read(length)
        self.send_response(401)
        self.send_header("WWW-Authenticate", 'Basic realm="Zadur test server"')
        self.send_header("Content-Length", "0")
        self.end_headers()
        return False

    def handle_any(self):
        if not self.logged_in():
            return
        path, _, query = self.path.partition("?")
        if self.headers.get("Transfer-Encoding", "").lower() == "chunked":
            # libgit2 sends pushes in chunks; CGI wants the plain body.
            body = b""
            while True:
                size = int(self.rfile.readline().split(b";")[0].strip(), 16)
                if size == 0:
                    self.rfile.readline()
                    break
                body += self.rfile.read(size)
                self.rfile.readline()
        else:
            length = int(self.headers.get("Content-Length") or 0)
            body = self.rfile.read(length) if length else b""
        length = len(body)
        env = {
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "GIT_PROJECT_ROOT": ROOT,
            "GIT_HTTP_EXPORT_ALL": "1",
            "REQUEST_METHOD": self.command,
            "PATH_INFO": path,
            "QUERY_STRING": query,
            "CONTENT_TYPE": self.headers.get("Content-Type", ""),
            "CONTENT_LENGTH": str(length),
            "REMOTE_ADDR": self.client_address[0],
            "GIT_PROTOCOL": self.headers.get("Git-Protocol", ""),
        }
        if self.headers.get("Content-Encoding"):
            env["HTTP_CONTENT_ENCODING"] = self.headers["Content-Encoding"]
        if LOGIN is not None:
            env["REMOTE_USER"] = LOGIN.split(":")[0]  # http-backend lets logged-in users push
        result = subprocess.run(["git", "http-backend"], input=body, env=env, capture_output=True)
        head, _, payload = result.stdout.partition(b"\r\n\r\n")
        if not _:
            head, _, payload = result.stdout.partition(b"\n\n")
        status, headers = 200, []
        for line in head.decode("latin-1").splitlines():
            name, _, value = line.partition(":")
            if name.lower() == "status":
                status = int(value.strip().split()[0])
            elif name:
                headers.append((name, value.strip()))
        self.send_response(status)
        for name, value in headers:
            self.send_header(name, value)
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    do_GET = do_POST = handle_any


if __name__ == "__main__":
    server = http.server.ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    if TLS:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(*TLS)
        server.socket = context.wrap_socket(server.socket, server_side=True)
    server.serve_forever()
