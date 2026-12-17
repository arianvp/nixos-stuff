import http.server
import sys

USER_DATA = open(sys.argv[1], "rb").read()


class Handler(http.server.BaseHTTPRequestHandler):
    def reply(self, body):
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_PUT(self):
        if self.path == "/latest/api/token":
            self.reply(b"token")
        else:
            self.send_error(404)

    def do_GET(self):
        token = self.headers.get("X-aws-ec2-metadata-token")
        if self.path == "/latest/user-data" and token == "token":
            self.reply(USER_DATA)
        else:
            self.send_error(404)


http.server.ThreadingHTTPServer(("", 80), Handler).serve_forever()
