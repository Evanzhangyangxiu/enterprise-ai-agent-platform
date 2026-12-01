"""pytest 公共夹具。

设计原则：这些测试一律不连接 PostgreSQL / Redis。
CI 的 test job 跑在裸 python 容器里，没有中间件；
需要中间件的行为全部用 monkeypatch 伪造，保证测试既快又不依赖环境。
"""
import pytest
from fastapi.testclient import TestClient

from app.main import app


@pytest.fixture(scope="session")
def client() -> TestClient:
    """整个会话共用一个 TestClient。

    用 with 语句是为了让 lifespan 正常触发（logging 初始化等），
    与线上 uvicorn 启动行为保持一致。
    """
    with TestClient(app) as test_client:
        yield test_client
