#!/usr/bin/env python3
"""Dependency-free durable, idempotent mock API. Run from any working directory."""
import argparse
import json
import sqlite3
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


def connect(path):
    db = sqlite3.connect(path, timeout=10)
    db.row_factory = sqlite3.Row
    return db


def initialize(path):
    with connect(path) as db:
        db.executescript('''
        CREATE TABLE IF NOT EXISTS events (
          event_id TEXT PRIMARY KEY, payload TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS answers (
          attempt_id TEXT NOT NULL, question_id TEXT NOT NULL,
          selected INTEGER NOT NULL, revision INTEGER NOT NULL,
          PRIMARY KEY (attempt_id, question_id));
        ''')


def apply_answer(path, payload, key):
    fields = {'eventId', 'attemptId', 'questionId', 'selected', 'revision'}
    if set(payload) != fields:
        raise ValueError('Unexpected answer fields')
    for name in ('eventId', 'attemptId', 'questionId'):
        if not isinstance(payload[name], str) or not 0 < len(payload[name]) <= 200:
            raise ValueError('Invalid identifier')
    if payload['questionId'] not in {f'math-0{i}' for i in range(1, 6)}:
        raise ValueError('Unknown question')
    if type(payload['selected']) is not int or not 0 <= payload['selected'] <= 3:
        raise ValueError('Invalid option')
    if type(payload['revision']) is not int or payload['revision'] < 1:
        raise ValueError('Invalid revision')
    expected = f"{payload['attemptId']}:{payload['questionId']}:{payload['revision']}"
    if key != payload['eventId'] or key != expected:
        raise ValueError('Idempotency key does not match answer revision')
    canonical = json.dumps(payload, sort_keys=True, separators=(',', ':'))
    with connect(path) as db:
        # Deduplication and answer application commit together, even with concurrent retries.
        db.execute('BEGIN IMMEDIATE')
        old = db.execute('SELECT payload FROM events WHERE event_id = ?', (key,)).fetchone()
        if old:
            if old['payload'] != canonical:
                raise ValueError('Idempotency key reused with different content')
            return {'eventId': key, 'duplicate': True}
        db.execute('INSERT INTO events VALUES (?, ?)', (key, canonical))
        db.execute('''INSERT INTO answers VALUES (?, ?, ?, ?)
          ON CONFLICT(attempt_id, question_id) DO UPDATE SET
            selected = excluded.selected, revision = excluded.revision
          WHERE excluded.revision > answers.revision''',
          (payload['attemptId'], payload['questionId'], payload['selected'], payload['revision']))
    return {'eventId': key, 'duplicate': False}


def handler_for(path, fail_first=0, delay_after_commit=0):
    class Handler(BaseHTTPRequestHandler):
        failures_left = fail_first

        def reply(self, code, body):
            content = json.dumps(body).encode()
            self.send_response(code)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length', str(len(content)))
            self.end_headers()
            try:
                self.wfile.write(content)
            except (BrokenPipeError, ConnectionResetError):
                pass  # Simulated lost acknowledgement: client will retry the same ID.

        def do_GET(self):
            if self.path == '/health':
                self.reply(200, {'ok': True})
            elif self.path == '/answers':
                with connect(path) as db:
                    self.reply(200, {
                        'answers': [dict(row) for row in db.execute('SELECT * FROM answers')],
                        'eventCount': db.execute('SELECT COUNT(*) FROM events').fetchone()[0]})
            else:
                self.reply(404, {'error': 'Not found'})

        def do_POST(self):
            if self.path != '/answers':
                self.reply(404, {'error': 'Not found'})
                return
            if Handler.failures_left > 0:
                Handler.failures_left -= 1
                self.reply(503, {'error': 'Simulated temporary outage'})
                return
            try:
                size = int(self.headers.get('Content-Length', '0'))
                if not 0 < size <= 4096:
                    raise ValueError('Invalid body length')
                payload = json.loads(self.rfile.read(size))
                if not isinstance(payload, dict):
                    raise ValueError('Expected a JSON object')
                result = apply_answer(path, payload, self.headers.get('Idempotency-Key'))
                # Delay only the first ACK. A retry gets an immediate duplicate ACK.
                if not result['duplicate']:
                    time.sleep(delay_after_commit)
                self.reply(200, result)
            except (ValueError, TypeError) as error:
                self.reply(400, {'error': str(error)})
    return Handler


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--host', default='127.0.0.1')
    parser.add_argument('--port', type=int, default=8080)
    parser.add_argument('--db', default=str(Path(__file__).with_name('mock.sqlite3')))
    parser.add_argument('--fail-first', type=int, default=0)
    parser.add_argument('--delay-after-commit', type=float, default=0)
    args = parser.parse_args()
    initialize(args.db)
    server = ThreadingHTTPServer((args.host, args.port),
        handler_for(args.db, args.fail_first, args.delay_after_commit))
    print(f'Mock API: http://{args.host}:{args.port} (Ctrl+C to stop)', flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == '__main__':
    main()
