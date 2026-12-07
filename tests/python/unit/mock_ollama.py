#!/usr/bin/env python3
"""Threaded mock Ollama server for CLI tests (replaces HTTP::Daemon in Perl tests)."""

import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class MockOllama:
    """Serves queued (status, body) responses; records raw request bodies."""

    def __init__(self, responses):
        self.responses = list(responses)
        self.requests = []
        mock = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = 'HTTP/1.1'

            def log_message(self, *args):
                pass

            def do_POST(self):
                length = int(self.headers.get('Content-Length', 0))
                body = self.rfile.read(length)
                mock.requests.append(body)
                if mock.responses:
                    status, payload = mock.responses.pop(0)
                else:
                    status, payload = 500, 'no more responses queued'
                raw = payload.encode('utf-8')
                self.send_response(status)
                self.send_header('Content-Type', 'application/json')
                self.send_header('Content-Length', str(len(raw)))
                self.end_headers()
                self.wfile.write(raw)

        self.server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        self.thread = threading.Thread(
            target=self.server.serve_forever, daemon=True
        )

    @property
    def url(self):
        return f'http://127.0.0.1:{self.server.server_address[1]}/api/chat'

    def __enter__(self):
        self.thread.start()
        return self

    def __exit__(self, *exc):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=5)


def reply_content(content_dict):
    """Wrap an inner result dict the way Ollama does (message.content JSON)."""
    import json
    return 200, json.dumps({'message': {'content': json.dumps(content_dict)}})
