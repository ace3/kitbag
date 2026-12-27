"""Just enough of S3 for one object at a time, with conditional writes. Prints its port."""
import hashlib, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

objects = {}

class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *arguments): pass

    def answer(self, status, body=b"", tag=None):
        self.send_response(status)
        if tag: self.send_header("ETag", tag)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def error(self, status, code):
        self.answer(status, f"<Error><Code>{code}</Code><Message>{code}</Message></Error>".encode())

    def body(self):
        data = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        if "aws-chunked" not in self.headers.get("Content-Encoding", ""): return data
        out = b""
        while data:
            size, data = data.split(b"\r\n", 1)
            size = int(size.split(b";")[0], 16)
            if size == 0: break
            out, data = out + data[:size], data[size + 2:]
        return out

    def do_GET(self):
        if "AWS4-HMAC-SHA256" not in self.headers.get("Authorization", ""): return self.error(403, "AccessDenied")
        found = objects.get(self.path.split("?")[0])
        if found is None: return self.error(404, "NoSuchKey")
        self.answer(200, found, f'"{hashlib.md5(found).hexdigest()}"')

    def do_PUT(self):
        data, path = self.body(), self.path.split("?")[0]
        if path.startswith("/forbidden"): return self.error(403, "AccessDenied")
        found = objects.get(path)
        tag = None if found is None else f'"{hashlib.md5(found).hexdigest()}"'
        if self.headers.get("If-None-Match") == "*" and found is not None: return self.error(412, "PreconditionFailed")
        if "If-Match" in self.headers and self.headers["If-Match"] != tag: return self.error(412, "PreconditionFailed")
        if "If-Match" not in self.headers and "If-None-Match" not in self.headers: return self.error(400, "Unconditional")
        objects[path] = data
        self.answer(200, tag=f'"{hashlib.md5(data).hexdigest()}"')

server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
print(server.server_port, flush=True)
server.serve_forever()
