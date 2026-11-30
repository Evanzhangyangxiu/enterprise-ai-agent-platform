from functools import lru_cache

from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    app_name: str = "Enterprise AI Agent Platform"
    app_env: str = "development"
    app_debug: bool = True
    app_host: str = "0.0.0.0"
    app_port: int = 8000

    log_level: str = "INFO"

    postgres_host: str = "postgres"
    postgres_port: int = 5432
    postgres_db: str = "agent_db"
    postgres_user: str = "agent_user"
    postgres_password: str = "agent_password"

    database_url: str = (
        "postgresql+asyncpg://agent_user:agent_password@postgres:5432/agent_db"
    )
    sync_database_url: str = (
        "postgresql+psycopg://agent_user:agent_password@postgres:5432/agent_db"
    )

    redis_host: str = "redis"
    redis_port: int = 6379
    redis_db: int = 0
    redis_url: str = "redis://redis:6379/0"

    storage_dir: str = "/app/storage"
    log_dir: str = "/app/logs"

    openai_api_key: str = ""
    anthropic_api_key: str = ""
    deepseek_api_key: str = ""

    default_llm_provider: str = "demo"
    default_llm_model: str = "demo-fast-model"

    model_config = SettingsConfigDict(
        env_file=".env",
        env_file_encoding="utf-8",
        extra="ignore",
    )


@lru_cache
def get_settings() -> Settings:
    return Settings()