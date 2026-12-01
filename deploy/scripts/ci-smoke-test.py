"""CI 冒烟测试：不依赖 postgres / redis，只验证应用能装载、路由能响应。

用法（在项目根目录）：
    python deploy/scripts/ci-smoke-test.py
"""

import sys
from pathlib import Path

from fastapi.testclient import TestClient

# 脚本位于 deploy/scripts/ 下，需要把项目根加入 sys.path 才能 import app
ROOT = Path(__file__).resolve().parents[2]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from app.main import app  # noqa: E402


def main() -> int:
    client = TestClient(app)

    # 这两个接口不碰数据库，可以离线验证
    checks = [
        ("/health", 200),
        ("/api/v1/docker-deploy/config", 200),
    ]

    failed = 0
    for path, expected in checks:
        try:
            resp = client.get(path)
        except Exception as exc:  # noqa: BLE001
            print(f"[FAIL] {path} 请求异常: {exc}")
            failed += 1
            continue

        if resp.status_code != expected:
            print(f"[FAIL] {path} -> {resp.status_code}: {resp.text[:200]}")
            failed += 1
        else:
            print(f"[OK]   {path} -> {resp.status_code}")

    # 响应契约检查：统一包装 code / message / data
    body = client.get("/health").json()
    for key in ("code", "message", "data"):
        if key not in body:
            print(f"[FAIL] 响应缺少字段: {key}")
            failed += 1

    route_count = len([r for r in app.routes if hasattr(r, "methods")])
    print(f"[OK]   已注册路由 {route_count} 条")

    if failed:
        print(f"\n冒烟测试失败：{failed} 项")
        return 1

    print("\n冒烟测试全部通过")
    return 0


if __name__ == "__main__":
    sys.exit(main())
