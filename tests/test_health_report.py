"""build_health_report 的判定逻辑单元测试。

这是整个健康检查体系的"判决书"：
数据库或 Redis 任何一个挂掉，顶层 status 都必须是 error。
线上 healthcheck.sh / verify.sh / 容器 healthcheck 全都依赖这一条。
"""
import pytest

from app.core import health

OK_DB = {"status": "ok", "result": 1}
OK_REDIS = {"status": "ok"}
BAD_DB = {"status": "error", "error": "connection refused"}
BAD_REDIS = {"status": "error", "error": "redis down"}


def _patch(monkeypatch, db: dict, redis_state: dict) -> None:
    monkeypatch.setattr(health, "check_database", lambda: db)
    monkeypatch.setattr(health, "check_redis", lambda: redis_state)


def test_all_components_ok(monkeypatch):
    _patch(monkeypatch, OK_DB, OK_REDIS)
    report = health.build_health_report()

    assert report["status"] == "ok"
    assert report["database"]["status"] == "ok"
    assert report["redis"]["status"] == "ok"


@pytest.mark.parametrize(
    ("db", "redis_state", "expected"),
    [
        (BAD_DB, OK_REDIS, "error"),
        (OK_DB, BAD_REDIS, "error"),
        (BAD_DB, BAD_REDIS, "error"),
    ],
)
def test_any_component_error_degrades_report(monkeypatch, db, redis_state, expected):
    _patch(monkeypatch, db, redis_state)
    report = health.build_health_report()

    assert report["status"] == expected


def test_report_schema_is_stable(monkeypatch):
    """顶层只有 status / database / redis 三个键。

    探针脚本按这个结构判定，多一个少一个都可能让线上判活出错。
    """
    _patch(monkeypatch, OK_DB, OK_REDIS)
    report = health.build_health_report()

    assert set(report) == {"status", "database", "redis"}


def test_status_only_uses_ok_or_error(monkeypatch):
    """status 只有两种取值，healthcheck.sh 才敢用 grep 做判定。"""
    _patch(monkeypatch, OK_DB, OK_REDIS)
    assert health.build_health_report()["status"] in {"ok", "error"}

    _patch(monkeypatch, BAD_DB, OK_REDIS)
    assert health.build_health_report()["status"] in {"ok", "error"}
