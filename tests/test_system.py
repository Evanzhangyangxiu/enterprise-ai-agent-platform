"""系统级约定：进程探活与统一响应包装。"""


def test_process_health_returns_ok(client):
    """/health 是进程级探活，不依赖任何外部中间件，必须永远可用。"""
    response = client.get("/health")

    assert response.status_code == 200
    payload = response.json()
    assert payload["code"] == 0
    assert payload["message"] == "ok"
    assert payload["data"] == {"status": "ok"}


def test_unknown_path_returns_404(client):
    response = client.get("/api/v1/this-path-does-not-exist")

    assert response.status_code == 404


def test_response_envelope_shape_is_stable(client):
    """所有接口都必须包在 {code, message, data} 里，前端只依赖这三个键。"""
    payload = client.get("/health").json()

    assert set(payload) == {"code", "message", "data"}
