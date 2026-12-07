#!/usr/bin/env python3
"""Shared Ollama HTTP chat helper (port of LWP usage in guess-dep.pl / guess-wp.pl)."""

import json
import urllib.error
import urllib.request


class OllamaError(Exception):
    """Raised with the exact legacy die-message text (no trailing newline)."""


def chat(url, payload, timeout=300, no_content_status=False):
    """
    POST payload to Ollama /api/chat and return the parsed inner result dict.

    Reproduces the Perl die strings:
      Ollama request failed: <status>
      Ollama JSON decode error: <err>
      Ollama result is not a hash
      Ollama returned no message content[ : <status>]
      Result JSON decode error: <err>
      Result is not a hash
    """
    data = json.dumps(payload, ensure_ascii=False).encode('utf-8')
    req = urllib.request.Request(
        url, data=data, headers={'Content-Type': 'application/json'}
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            status_line = f'{resp.status} {resp.reason}'
            body = resp.read().decode('utf-8')
    except urllib.error.HTTPError as exc:
        raise OllamaError(
            f'Ollama request failed: {exc.code} {exc.reason}'
        ) from exc
    except urllib.error.URLError as exc:
        raise OllamaError(f'Ollama request failed: {exc.reason}') from exc

    try:
        result = json.loads(body)
    except json.JSONDecodeError as exc:
        raise OllamaError(f'Ollama JSON decode error: {exc}') from exc
    if not isinstance(result, dict):
        raise OllamaError('Ollama result is not a hash')

    message = result.get('message')
    if not isinstance(message, dict) or 'content' not in message:
        if no_content_status:
            raise OllamaError(
                f'Ollama returned no message content: {status_line}'
            )
        raise OllamaError('Ollama returned no message content')

    try:
        inner = json.loads(message['content'])
    except json.JSONDecodeError as exc:
        raise OllamaError(f'Result JSON decode error: {exc}') from exc
    if not isinstance(inner, dict):
        raise OllamaError('Result is not a hash')
    return inner