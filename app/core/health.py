import redis
import psycopg

from app.core.config import get_settings


def check_database() -> dict:
    settings = get_settings()

    # settings.sync_database_url 是 SQLAlchemy 风格（postgresql+psycopg://…），
    # psycopg.connect() 只认原生 libpq DSN，必须先去掉驱动后缀，
    # 否则会抛 'missing "=" after …' 而不是真正去连库。
    dsn = settings.sync_database_url.replace("postgresql+psycopg://", "postgresql://")

    try:
        with psycopg.connect(
            dsn,
            connect_timeout=3,
        ) as conn:
            with conn.cursor() as cur:
                cur.execute("SELECT 1")
                result = cur.fetchone()

        return {
            "status": "ok",
            "result": result[0],
        }
    except Exception as exc:
        return {
            "status": "error",
            "error": str(exc),
        }


def check_redis() -> dict:
    settings = get_settings()

    try:
        client = redis.Redis.from_url(
            settings.redis_url,
            socket_connect_timeout=3,
            socket_timeout=3,
        )
        pong = client.ping()

        return {
            "status": "ok" if pong else "error",
        }
    except Exception as exc:
        return {
            "status": "error",
            "error": str(exc),
        }


def build_health_report() -> dict:
    db = check_database()
    cache = check_redis()

    healthy = (
        db["status"] == "ok"
        and cache["status"] == "ok"
    )

    return {
        "status": "ok" if healthy else "error",
        "database": db,
        "redis": cache,
    }