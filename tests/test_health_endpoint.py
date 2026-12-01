"""/api/v1/docker-deploy/health 端点测试。

注意补丁目标是 docker_deploy 模块里的名字，而不是 app.core.health 里的：
该模块用 `from app.core.health import build_health_report` 做了模块级绑定，
patch 源头不会影响已经绑定好的引用。
"""
from app.api.v1 import docker_deploy

HEALTHY = {"status": "ok", "database": {"status": "ok"}, "redis": {"status": "ok"}}
DEGRADED = {
    "status": "error",
    "database": {"status": "error", "error": "connection refused"},
    "redis": {"status": "ok"},
}


def test_health_endpoint_reports_ok(monkeypatch, client):
    monkeypatch.setattr(docker_deploy, "build_health_report", lambda: HEALTHY)

    response = client.get("/api/v1/docker-deploy/health")

    assert response.status_code == 200
    assert response.json()["data"]["status"] == "ok"


def test_degraded_service_still_returns_200(monkeypatch, client):
    """中间件挂了仍返回 HTTP 200，把"不健康"写在 body 里。

    这是刻意的：探针（healthcheck.sh / docker-healthcheck.py）判定的是
    body 里的 status 字段，而不是 HTTP 状态码。若改成 500，
    探针拿到的会是网关错误页而非业务响应，排查时反而丢失信息。
    """
    monkeypatch.setattr(docker_deploy, "build_health_report", lambda: DEGRADED)

    response = client.get("/api/v1/docker-deploy/health")

    assert response.status_code == 200
    assert response.json()["data"]["status"] == "error"


def test_response_is_compact_json(monkeypatch, client):
    """探针用 grep 匹配 `"status":"ok"`，依赖紧凑序列化。

    若改成缩进输出（换行 + 空格），shell 探针的正则会失效。
    """
    monkeypatch.setattr(docker_deploy, "build_health_report", lambda: HEALTHY)

    body = client.get("/api/v1/docker-deploy/health").text

    assert "\n" not in body
    assert '"status":"ok"' in body
