import os
import sys
import urllib.request


host = os.getenv("APP_HOST", "127.0.0.1")
port = os.getenv("APP_PORT", "8000")

# 容器内部检查自己时，使用 127.0.0.1 更稳。
url = f"http://127.0.0.1:{port}/api/v1/docker-deploy/health"

try:
    with urllib.request.urlopen(url, timeout=3) as response:
        if response.status != 200:
            sys.exit(1)

        body = response.read().decode("utf-8")

        if '"status":"ok"' not in body and '"status": "ok"' not in body:
            sys.exit(1)

        sys.exit(0)
except Exception:
    sys.exit(1)