"""/api/v1/docker-deploy/config 的契约测试。

只断言"字段存在"和"不泄露敏感信息"，不断言具体配置值——
因为本地有 .env、CI 没有，值会不一样，但接口契约必须始终一致。
"""
EXPECTED_FIELDS = {
    "app_name",
    "app_env",
    "app_debug",
    "postgres_host",
    "postgres_port",
    "postgres_db",
    "redis_host",
    "redis_port",
    "default_llm_provider",
    "default_llm_model",
}


def test_config_returns_all_expected_fields(client):
    response = client.get("/api/v1/docker-deploy/config")

    assert response.status_code == 200
    payload = response.json()
    assert payload["code"] == 0

    missing = EXPECTED_FIELDS - set(payload["data"])
    assert not missing, f"config 接口缺少字段: {missing}"


def test_config_never_leaks_credentials(client):
    """这个接口是公开可读的，任何密码/密钥/连接串都不能出现在响应里。"""
    body = client.get("/api/v1/docker-deploy/config").text.lower()

    assert "password" not in body
    assert "api_key" not in body
    assert "secret" not in body
