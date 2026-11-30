import json, os, socket
from http.server import BaseHTTPRequestHandler, HTTPServer

RECORDS = [
    {'id': 1, 'patient': 'P-1001', 'note': 'routine check'},
    {'id': 2, 'patient': 'P-1002', 'note': 'follow-up'},
]

class Handler(BaseHTTPRequestHandler):
    server_version = 'records-api'
    sys_version = ''

    def _send(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == '/health':
            try:
                socket.create_connection((os.environ.get('DB_HOST', 'db'), 5432), 2).close()
                db = 'reachable'
            except OSError:
                db = 'unreachable'
            self._send(200, {'service': 'records-api', 'status': 'ok', 'db': db})
        elif self.path == '/records':
            self._send(200, RECORDS)
        else:
            self._send(404, {'error': 'not found'})

HTTPServer(('0.0.0.0', 8080), Handler).serve_forever()
