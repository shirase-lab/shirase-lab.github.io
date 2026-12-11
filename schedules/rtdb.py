"""内部フル暗号ファイルを Firebase Realtime Database に置いて読み書きする（ci_run.sh から呼ぶ）。

暗号文（openssl の base64 テキスト）を 1 つの文字列として RTDB の 1 パスに入れる。
そのパスはルールで読み書きとも禁止にしておき、サービスアカウント（ルールを無視できる）だけで触る。

  python schedules/rtdb.py get <path> <file>   # RTDB → ファイル
  python schedules/rtdb.py put <path> <file>   # ファイル → RTDB

環境変数: FIREBASE_SA_KEY（サービスアカウントの鍵 JSON の中身）、
          LIVE_RTDB_URL（既定 https://shiraselab-17a8b-default-rtdb.firebaseio.com）
"""
from __future__ import annotations

import json
import os
import sys

from google.auth.transport.requests import AuthorizedSession
from google.oauth2 import service_account

SCOPES = [
    "https://www.googleapis.com/auth/firebase.database",
    "https://www.googleapis.com/auth/userinfo.email",
]


def main() -> int:
    if len(sys.argv) != 4 or sys.argv[1] not in ("get", "put"):
        print(__doc__, file=sys.stderr)
        return 2
    cmd, path, file = sys.argv[1:]
    base = (os.environ.get("LIVE_RTDB_URL") or "https://shiraselab-17a8b-default-rtdb.firebaseio.com").rstrip("/")
    creds = service_account.Credentials.from_service_account_info(
        json.loads(os.environ["FIREBASE_SA_KEY"]), scopes=SCOPES
    )
    s = AuthorizedSession(creds)
    url = f"{base}/{path.strip('/')}.json"
    if cmd == "get":
        r = s.get(url, timeout=60)
        r.raise_for_status()
        text = r.json()
        if not isinstance(text, str) or not text:
            print(f"rtdb.py: {path} が空か文字列ではない", file=sys.stderr)
            return 1
        with open(file, "w", encoding="utf-8", newline="") as f:
            f.write(text)
        print(f"rtdb get {path} -> {file} ({len(text)} chars)")
    else:
        with open(file, encoding="utf-8", newline="") as f:
            text = f.read()
        r = s.put(url, data=json.dumps(text), timeout=60)
        r.raise_for_status()
        print(f"rtdb put {file} -> {path} ({len(text)} chars)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
