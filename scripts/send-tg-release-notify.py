#!/usr/bin/env python3
"""Send OSM iOS release notifications to a Telegram chat without pinning."""

from __future__ import annotations

import argparse
import json
import os
import sys
import urllib.error
import urllib.request
from typing import Any

TITLE = "OSM iOS 新版本发布"
DEFAULT_BODY = "详见下载页面"
MAX_MESSAGE_LENGTH = 4096
DEFAULT_API_BASE = "https://api.telegram.org"
REQUEST_TIMEOUT_SECONDS = 30


class NotifyError(Exception):
    """Raised when release notification input or Telegram delivery fails."""


def sanitize_error_text(text: str, token: str) -> str:
    cleaned = " ".join(str(text).split())
    if token:
        cleaned = cleaned.replace(token, "[REDACTED]")
    if len(cleaned) > 200:
        cleaned = cleaned[:199] + "…"
    return cleaned


def load_release_json(input_path: str | None) -> dict[str, Any]:
    try:
        if input_path == "-":
            raw_text = sys.stdin.buffer.read().decode("utf-8")
        else:
            path = (input_path or os.environ.get("GITHUB_EVENT_PATH", "")).strip()
            if not path:
                raise NotifyError("Missing release JSON input (--input or GITHUB_EVENT_PATH).")
            with open(path, encoding="utf-8") as handle:
                raw_text = handle.read()
    except UnicodeDecodeError:
        raise NotifyError("Release JSON input is not valid UTF-8.") from None
    except OSError as exc:
        raise NotifyError(f"Failed to read release JSON input: {exc.strerror or exc}.") from None

    try:
        data = json.loads(raw_text)
    except json.JSONDecodeError:
        raise NotifyError("Release input is not valid JSON.") from None

    if not isinstance(data, dict):
        raise NotifyError("Release input JSON must be an object.")
    return data


def parse_release_payload(raw_data: dict[str, Any]) -> dict[str, str]:
    if not isinstance(raw_data, dict):
        raise NotifyError("Release input JSON must be an object.")

    release = raw_data["release"] if isinstance(raw_data.get("release"), dict) else raw_data

    if "draft" in release:
        is_draft = bool(release["draft"])
    elif "isDraft" in release:
        is_draft = bool(release["isDraft"])
    else:
        raise NotifyError("Release payload is missing draft/isDraft field.")

    if is_draft:
        raise NotifyError("Only published releases can send notifications.")

    name = str(release.get("name") or "").strip()
    tag = str(release.get("tag_name") or release.get("tagName") or "").strip()
    version = name or tag
    if not version:
        raise NotifyError("Release payload is missing version name and tag.")

    url = str(release.get("html_url") or release.get("url") or "").strip()
    if not url:
        raise NotifyError("Release payload is missing download URL.")

    body = str(release.get("body") or "").strip() or DEFAULT_BODY

    return {
        "version": version,
        "body": body,
        "url": url,
    }


def format_release_message(release: dict[str, str], max_length: int = MAX_MESSAGE_LENGTH) -> str:
    heading = f"{TITLE}\n\n版本：{release['version']}"
    link = f"\n\n下载：{release['url']}"
    notes = f"\n\n更新内容：\n{release['body']}"

    available = max_length - len(heading) - len(link)
    if available <= 0:
        raise NotifyError("Release heading and download URL exceed Telegram message limit.")

    if len(notes) > available:
        notes = "…" if available == 1 else notes[: available - 1] + "…"

    return heading + notes + link


def _extract_telegram_description(raw_body: bytes, token: str) -> str:
    if not raw_body:
        return ""
    try:
        parsed = json.loads(raw_body.decode("utf-8", errors="replace"))
    except json.JSONDecodeError:
        return ""
    if isinstance(parsed, dict) and parsed.get("description"):
        return sanitize_error_text(str(parsed["description"]), token)
    return ""


def send_telegram_message(
    token: str,
    chat_id: str,
    text: str,
    api_base: str = DEFAULT_API_BASE,
    timeout: int = REQUEST_TIMEOUT_SECONDS,
) -> int:
    payload = json.dumps(
        {
            "chat_id": chat_id,
            "text": text,
            "link_preview_options": {"is_disabled": True},
        },
        ensure_ascii=False,
    ).encode("utf-8")

    endpoint = f"{api_base.rstrip('/')}/bot{token}/sendMessage"
    request = urllib.request.Request(
        endpoint,
        data=payload,
        headers={"Content-Type": "application/json"},
        method="POST",
    )

    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            status = getattr(response, "status", 200)
            raw_response = response.read()
    except urllib.error.HTTPError as error:
        raw_error = b""
        try:
            raw_error = error.read()
        except OSError:
            pass
        description = _extract_telegram_description(raw_error, token)
        if description:
            raise NotifyError(
                f"Telegram notification failed (HTTP {error.code}: {description})."
            ) from None
        raise NotifyError(f"Telegram notification failed (HTTP {error.code}).") from None
    except (urllib.error.URLError, TimeoutError, OSError):
        raise NotifyError("Telegram notification connection failed.") from None

    if status != 200:
        raise NotifyError(f"Telegram notification failed (HTTP {status}).")

    try:
        result = json.loads(raw_response.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError):
        raise NotifyError("Telegram returned invalid JSON response.") from None

    if not isinstance(result, dict):
        raise NotifyError("Telegram did not confirm delivery.")

    if result.get("ok") is not True:
        description = sanitize_error_text(str(result.get("description") or ""), token)
        if description:
            raise NotifyError(f"Telegram did not confirm delivery: {description}.")
        raise NotifyError("Telegram did not confirm delivery.")

    message_obj = result.get("result")
    message_id = message_obj.get("message_id") if isinstance(message_obj, dict) else None
    if message_id is None or isinstance(message_id, bool) or not str(message_id).strip():
        raise NotifyError("Telegram did not confirm delivery (missing message_id).")

    return message_id


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Send an OSM iOS release notification to Telegram."
    )
    parser.add_argument(
        "--input",
        dest="input_path",
        default=None,
        help="Path to GitHub event JSON or `gh release view --json` output, or '-' for stdin. "
        "Defaults to GITHUB_EVENT_PATH.",
    )
    parser.add_argument(
        "--api-base",
        dest="api_base",
        default=None,
        help="Override Telegram Bot API base URL (default: TELEGRAM_API_BASE or https://api.telegram.org).",
    )
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    token = os.environ.get("TELEGRAM_TOKEN", "").strip()
    chat_id = os.environ.get("TELEGRAM_TO", "").strip()
    api_base = (args.api_base or os.environ.get("TELEGRAM_API_BASE", DEFAULT_API_BASE)).strip()

    try:
        if not token or not chat_id:
            raise NotifyError("Configure TELEGRAM_TOKEN and TELEGRAM_TO repository secrets.")
        raw_data = load_release_json(args.input_path)
        release = parse_release_payload(raw_data)
        message = format_release_message(release)
        message_id = send_telegram_message(
            token=token,
            chat_id=chat_id,
            text=message,
            api_base=api_base,
        )
    except NotifyError as exc:
        print(sanitize_error_text(str(exc), token), file=sys.stderr)
        return 1

    print(f"OSM iOS release notification delivered; message_id={message_id}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
