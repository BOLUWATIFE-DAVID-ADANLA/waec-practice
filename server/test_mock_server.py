import concurrent.futures
import json
import socket
import tempfile
import threading
import time
import unittest
import urllib.request
from pathlib import Path
from http.server import ThreadingHTTPServer
from mock_server import apply_answer, connect, handler_for, initialize


class MockServerTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.path = str(Path(self.tmp.name) / 'mock.db')
        initialize(self.path)

    def tearDown(self):
        self.tmp.cleanup()

    def event(self, revision=1, selected=0, question='math-01'):
        return {'eventId': f'attempt:{question}:{revision}', 'attemptId': 'attempt',
                'questionId': question, 'selected': selected, 'revision': revision}

    def send(self, event):
        return apply_answer(self.path, event, event['eventId'])

    def test_concurrent_retries_apply_once(self):
        with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
            results = list(pool.map(lambda _: self.send(self.event()), range(20)))
        self.assertEqual(sum(not r['duplicate'] for r in results), 1)
        with connect(self.path) as db:
            self.assertEqual(db.execute('SELECT COUNT(*) FROM events').fetchone()[0], 1)
            self.assertEqual(db.execute('SELECT COUNT(*) FROM answers').fetchone()[0], 1)

    def test_late_old_revision_never_overwrites_latest(self):
        self.send(self.event(revision=2, selected=3))
        self.send(self.event(revision=1, selected=0))
        with connect(self.path) as db:
            answer = db.execute('SELECT * FROM answers').fetchone()
            self.assertEqual((answer['selected'], answer['revision']), (3, 2))

    def test_id_reuse_with_changed_body_is_rejected(self):
        self.send(self.event())
        with self.assertRaises(ValueError):
            self.send(self.event(selected=2))

    def test_five_answers_remain_deduplicated_after_server_reopen(self):
        for i in range(1, 6):
            self.send(self.event(question=f'math-0{i}'))
        initialize(self.path)
        for i in range(1, 6):
            self.assertTrue(self.send(self.event(question=f'math-0{i}'))['duplicate'])
        with connect(self.path) as db:
            self.assertEqual(db.execute('SELECT COUNT(*) FROM events').fetchone()[0], 5)
            self.assertEqual(db.execute('SELECT COUNT(*) FROM answers').fetchone()[0], 5)

    def test_real_http_lost_ack_then_retry(self):
        server = ThreadingHTTPServer(('127.0.0.1', 0), handler_for(self.path, delay_after_commit=0.2))
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        event = self.event()
        def request():
            return urllib.request.Request(f'http://127.0.0.1:{server.server_port}/answers',
                data=json.dumps(event).encode(),
                headers={'Content-Type': 'application/json', 'Idempotency-Key': event['eventId']})
        try:
            with self.assertRaises((TimeoutError, socket.timeout)):
                urllib.request.urlopen(request(), timeout=0.04)
            time.sleep(0.05)
            with urllib.request.urlopen(request(), timeout=2) as response:
                self.assertTrue(json.load(response)['duplicate'])
            with connect(self.path) as db:
                self.assertEqual(db.execute('SELECT COUNT(*) FROM events').fetchone()[0], 1)
        finally:
            server.shutdown()
            server.server_close()
            thread.join()


if __name__ == '__main__':
    unittest.main()
