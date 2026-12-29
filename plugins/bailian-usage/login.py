#!/usr/bin/env python3
"""Bind Qianwen AI platform Token Plan quota to the bailian-usage widget.

Runs the official CLI device authorization flow: opens a browser page, waits
for approval, then writes the management token to ~/.omp/agent/.env as
QWEN_MANAGEMENT_TOKEN (file mode 0600). The widget exchanges it for a
short-lived CLI access token on each refresh.
"""
import base64
import hashlib
import json
import os
import secrets
import sys
import time
import urllib.parse
import urllib.request
import uuid
import webbrowser

DEVICE_CODE = "https://t.qianwenai.com/cli/device/code"
DEVICE_TOKEN = "https://t.qianwenai.com/cli/device/token"
ENV_PATH = os.path.expanduser("~/.omp/agent/.env")


def post(url):
    req = urllib.request.Request(url, method="POST", headers={"Accept": "application/json", "User-Agent": "Mozilla/5.0"})
    with urllib.request.urlopen(req, timeout=30) as resp:
        return json.loads(resp.read().decode())


def upsert_env(path, values):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    lines = []
    if os.path.exists(path):
        lines = open(path).read().splitlines()
    seen = set()
    for i, line in enumerate(lines):
        key = line.split("=", 1)[0].strip()
        if key in values:
            lines[i] = key + "=" + values[key]
            seen.add(key)
    for key, value in values.items():
        if key not in seen:
            lines.append(key + "=" + value)
    with open(path, "w") as fh:
        fh.write("\n".join(lines) + "\n")
    os.chmod(path, 0o600)


def main():
    client_id = str(uuid.uuid4())
    verifier = base64.urlsafe_b64encode(secrets.token_bytes(32)).rstrip(b"=").decode()
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
    query = urllib.parse.urlencode({"client_id": client_id, "code_challenge": challenge, "code_challenge_method": "S256"})
    data = post(DEVICE_CODE + "?" + query).get("Data") or {}
    device_token = data.get("Token")
    url = data.get("VerificationUrl")
    interval = int(data.get("Interval") or 2)
    expires = int(data.get("ExpiresIn") or 300)
    if not device_token or not url:
        print("device code request failed:", data)
        return 1
    print("Open this page and approve (expires in %d s):\n%s\n" % (expires, url))
    try:
        webbrowser.open(url)
    except Exception:
        pass
    deadline = time.time() + expires
    while time.time() < deadline:
        time.sleep(interval)
        query = urllib.parse.urlencode({"client_id": client_id, "token": device_token, "code_verifier": verifier})
        try:
            result = post(DEVICE_TOKEN + "?" + query)
        except Exception as exc:
            print("poll error:", exc)
            continue
        status = (result.get("Data") or {}).get("Status")
        if status == "complete":
            cred = (result.get("Data") or {}).get("Credentials") or {}
            access = cred.get("AccessToken")
            if not access:
                print("complete but no AccessToken")
                return 1
            upsert_env(ENV_PATH, {
                "QWEN_MANAGEMENT_TOKEN": access,
                "QWEN_MANAGEMENT_TOKEN_EXPIRES": cred.get("ExpireTime", ""),
            })
            print("Authorized. Token written to", ENV_PATH)
            return 0
        if status not in ("authorization_pending", "slow_down", None):
            print("authorization", status)
            return 1
    print("timed out waiting for approval")
    return 1


if __name__ == "__main__":
    sys.exit(main())
