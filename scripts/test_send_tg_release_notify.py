#!/usr/bin/env python3
"""Local loopback unit tests for scripts/send-tg-release-notify.py."""

from __future__ import annotations

import http.server
import json
import os
import socket
import subprocess
import sys
import tempfile
import threading
import unittest
from pathlib import Path

SCRIPT_PATH = Path(__file__).resolve().parent / "send-tg-release-notify.py"
FAKE_TOKEN = "123456:FAKE_TEST_TOKEN_DO_NOT_LEAK"
FAKE_CHAT = "-1001234567890"


class _MockTelegramServer:
    def __init__(self) -> None:
        self.requests: list[dict[str, object]] = []
        self.status_code = 200
        self.response_body: bytes = json.dumps(
            {"ok": True, "result": {"message_id": 9001}}
        ).encode("utf-8")
        parent = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_POST(self) -> None:  # noqa: N802
                length = int(self.headers.get("Content-Length", "0"))
                raw_body = self.rfile.read(length)
                parent.requests.append(
                    {
                        "method": "POST",
                        "path": self.path,
                        "content_type": self.headers.get("Content-Type"),
                        "body": json.loads(raw_body.decode("utf-8")),
                    }
                )
                self.send_response(parent.status_code)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(parent.response_body)))
                self.end_headers()
                self.wfile.write(parent.response_body)

            def log_message(self, format: str, *args: object) -> None:  # noqa: A002
                return

        self._server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self._thread = threading.Thread(target=self._server.serve_forever, daemon=True)

    @property
    def base_url(self) -> str:
        host, port = self._server.server_address
        return f"http://{host}:{port}"

    def start(self) -> None:
        self._thread.start()

    def stop(self) -> None:
        self._server.shutdown()
        self._server.server_close()
        self._thread.join(timeout=5)


class SendTgReleaseNotifyTests(unittest.TestCase):
    def setUp(self) -> None:
        self.server = _MockTelegramServer()
        self.server.start()

    def tearDown(self) -> None:
        self.server.stop()

    def _run_cli(
        self,
        *,
        args: list[str] | None = None,
        env_overrides: dict[str, str | None] | None = None,
        stdin_text: str | None = None,
    ) -> subprocess.CompletedProcess[str]:
        env = os.environ.copy()
        for proxy_key in ("HTTP_PROXY", "HTTPS_PROXY", "http_proxy", "https_proxy", "ALL_PROXY", "all_proxy"):
            env.pop(proxy_key, None)
        env["NO_PROXY"] = "127.0.0.1,localhost"
        env["no_proxy"] = "127.0.0.1,localhost"
        env["TELEGRAM_TOKEN"] = FAKE_TOKEN
        env["TELEGRAM_TO"] = FAKE_CHAT
        env["TELEGRAM_API_BASE"] = self.server.base_url
        env["PYTHONUTF8"] = "1"
        env.pop("GITHUB_EVENT_PATH", None)

        if env_overrides:
            for key, value in env_overrides.items():
                if value is None:
                    env.pop(key, None)
                else:
                    env[key] = value

        return subprocess.run(
            [sys.executable, str(SCRIPT_PATH), *(args or [])],
            input=stdin_text,
            text=True,
            encoding="utf-8",
            capture_output=True,
            env=env,
            timeout=15,
        )

    def test_github_event_json_success_and_no_pin(self) -> None:
        event_payload = {
            "action": "published",
            "release": {
                "name": "OSM iOS v0.3.2",
                "tag_name": "v0.3.2",
                "html_url": "https://github.com/hbq0405/osm-ios/releases/tag/v0.3.2",
                "body": "## 变化\n- 新增发版通知",
                "draft": False,
            },
        }
        with tempfile.NamedTemporaryFile("w", encoding="utf-8", suffix=".json", delete=False) as tmp:
            json.dump(event_payload, tmp, ensure_ascii=False)
            event_path = tmp.name

        try:
            proc = self._run_cli(env_overrides={"GITHUB_EVENT_PATH": event_path})
        finally:
            os.unlink(event_path)

        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("message_id=9001", proc.stdout)
        self.assertNotIn(FAKE_TOKEN, proc.stdout + proc.stderr)
        self.assertEqual(len(self.server.requests), 1)

        req = self.server.requests[0]
        self.assertEqual(req["path"], f"/bot{FAKE_TOKEN}/sendMessage")
        self.assertEqual(req["content_type"], "application/json")
        body = req["body"]
        assert isinstance(body, dict)
        self.assertEqual(body["chat_id"], FAKE_CHAT)
        self.assertEqual(body["link_preview_options"], {"is_disabled": True})
        self.assertEqual(
            body["text"],
            "OSM iOS 新版本发布\n\n"
            "版本：OSM iOS v0.3.2\n\n"
            "更新内容：\n"
            "## 变化\n- 新增发版通知\n\n"
            "下载：https://github.com/hbq0405/osm-ios/releases/tag/v0.3.2",
        )

    def test_gh_release_view_json_file_and_stdin_fallbacks(self) -> None:
        gh_payload = {
            "name": "",
            "tagName": "v0.3.2",
            "url": "https://github.com/hbq0405/osm-ios/releases/tag/v0.3.2",
            "body": "   \n  ",
            "isDraft": False,
        }
        with tempfile.NamedTemporaryFile("w", encoding="utf-8", suffix=".json", delete=False) as tmp:
            json.dump(gh_payload, tmp, ensure_ascii=False)
            json_path = tmp.name

        try:
            proc_file = self._run_cli(args=["--input", json_path])
        finally:
            os.unlink(json_path)

        self.assertEqual(proc_file.returncode, 0, proc_file.stderr)

        proc_stdin = self._run_cli(
            args=["--input", "-"],
            stdin_text=json.dumps(gh_payload, ensure_ascii=False),
        )
        self.assertEqual(proc_stdin.returncode, 0, proc_stdin.stderr)
        self.assertEqual(len(self.server.requests), 2)

        for req in self.server.requests:
            body = req["body"]
            assert isinstance(body, dict)
            self.assertEqual(
                body["text"],
                "OSM iOS 新版本发布\n\n"
                "版本：v0.3.2\n\n"
                "更新内容：\n"
                "详见下载页面\n\n"
                "下载：https://github.com/hbq0405/osm-ios/releases/tag/v0.3.2",
            )

    def test_truncation_over_4096_preserves_heading_and_download_link(self) -> None:
        long_body = "更新条目：" + ("测" * 5000)
        url = "https://github.com/hbq0405/osm-ios/releases/tag/v0.3.2"
        gh_payload = {
            "name": "OSM iOS v0.3.2",
            "tagName": "v0.3.2",
            "url": url,
            "body": long_body,
            "isDraft": False,
        }
        proc = self._run_cli(
            args=["--input", "-"],
            stdin_text=json.dumps(gh_payload, ensure_ascii=False),
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(len(self.server.requests), 1)

        sent_text = self.server.requests[0]["body"]["text"]  # type: ignore[index]
        self.assertEqual(len(sent_text), 4096)
        self.assertTrue(sent_text.startswith("OSM iOS 新版本发布\n\n版本：OSM iOS v0.3.2\n\n更新内容：\n"))
        self.assertTrue(sent_text.endswith(f"…\n\n下载：{url}"))

    def test_rejects_draft_releases_in_both_formats(self) -> None:
        cases = [
            {
                "release": {
                    "name": "OSM iOS v0.3.3",
                    "tag_name": "v0.3.3",
                    "html_url": "https://github.com/hbq0405/osm-ios/releases/tag/v0.3.3",
                    "body": "draft notes",
                    "draft": True,
                }
            },
            {
                "name": "OSM iOS v0.3.3",
                "tagName": "v0.3.3",
                "url": "https://github.com/hbq0405/osm-ios/releases/tag/v0.3.3",
                "body": "draft notes",
                "isDraft": True,
            },
        ]
        for payload in cases:
            proc = self._run_cli(
                args=["--input", "-"],
                stdin_text=json.dumps(payload, ensure_ascii=False),
            )
            self.assertNotEqual(proc.returncode, 0)
            self.assertIn("Only published releases", proc.stderr)
            self.assertNotIn(FAKE_TOKEN, proc.stdout + proc.stderr)

        self.assertEqual(len(self.server.requests), 0)

    def test_http_error_sanitizes_token(self) -> None:
        self.server.status_code = 401
        self.server.response_body = json.dumps(
            {"ok": False, "error_code": 401, "description": f"Unauthorized for {FAKE_TOKEN}"}
        ).encode("utf-8")

        gh_payload = {
            "name": "OSM iOS v0.3.2",
            "tagName": "v0.3.2",
            "url": "https://github.com/hbq0405/osm-ios/releases/tag/v0.3.2",
            "body": "notes",
            "isDraft": False,
        }
        proc = self._run_cli(
            args=["--input", "-"],
            stdin_text=json.dumps(gh_payload, ensure_ascii=False),
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("HTTP 401", proc.stderr)
        self.assertNotIn(FAKE_TOKEN, proc.stdout + proc.stderr)

    def test_telegram_ok_false_and_missing_message_id_fail_safely(self) -> None:
        gh_payload = {
            "name": "OSM iOS v0.3.2",
            "tagName": "v0.3.2",
            "url": "https://github.com/hbq0405/osm-ios/releases/tag/v0.3.2",
            "body": "notes",
            "isDraft": False,
        }

        self.server.status_code = 200
        self.server.response_body = json.dumps(
            {"ok": False, "description": f"Bad Request: chat not found ({FAKE_TOKEN})"}
        ).encode("utf-8")
        proc_ok_false = self._run_cli(
            args=["--input", "-"],
            stdin_text=json.dumps(gh_payload, ensure_ascii=False),
        )
        self.assertNotEqual(proc_ok_false.returncode, 0)
        self.assertIn("did not confirm delivery", proc_ok_false.stderr)
        self.assertNotIn(FAKE_TOKEN, proc_ok_false.stdout + proc_ok_false.stderr)

        self.server.response_body = json.dumps({"ok": True, "result": {}}).encode("utf-8")
        proc_no_id = self._run_cli(
            args=["--input", "-"],
            stdin_text=json.dumps(gh_payload, ensure_ascii=False),
        )
        self.assertNotEqual(proc_no_id.returncode, 0)
        self.assertIn("message_id", proc_no_id.stderr)
        self.assertNotIn(FAKE_TOKEN, proc_no_id.stdout + proc_no_id.stderr)

    def test_connection_failure_hides_token(self) -> None:
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
            sock.bind(("127.0.0.1", 0))
            unused_port = sock.getsockname()[1]

        gh_payload = {
            "name": "OSM iOS v0.3.2",
            "tagName": "v0.3.2",
            "url": "https://github.com/hbq0405/osm-ios/releases/tag/v0.3.2",
            "body": "notes",
            "isDraft": False,
        }
        proc = self._run_cli(
            args=["--input", "-"],
            env_overrides={"TELEGRAM_API_BASE": f"http://127.0.0.1:{unused_port}"},
            stdin_text=json.dumps(gh_payload, ensure_ascii=False),
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("connection failed", proc.stderr)
        self.assertNotIn(FAKE_TOKEN, proc.stdout + proc.stderr)

    def test_missing_secrets_fails_without_request(self) -> None:
        gh_payload = {
            "name": "OSM iOS v0.3.2",
            "tagName": "v0.3.2",
            "url": "https://github.com/hbq0405/osm-ios/releases/tag/v0.3.2",
            "body": "notes",
            "isDraft": False,
        }
        proc = self._run_cli(
            args=["--input", "-"],
            env_overrides={"TELEGRAM_TOKEN": ""},
            stdin_text=json.dumps(gh_payload, ensure_ascii=False),
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("TELEGRAM_TOKEN", proc.stderr)
        self.assertEqual(len(self.server.requests), 0)


if __name__ == "__main__":
    unittest.main()
