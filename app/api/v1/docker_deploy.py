from fastapi import APIRouter,HTTPException

from app.core.config import get_settings
from app.core.health import build_health_report
from app.schemas.response import ApiResponse


router = APIRouter()


@router.get(
    "/docker-deploy/health",
    response_model=ApiResponse[dict],
)
async def health() -> ApiResponse[dict]:
    raise HTTPException(status_code=500, detail="故意故障：验证回滚")
    return ApiResponse[dict](
        data=build_health_report()
    )


@router.get(
    "/docker-deploy/config",
    response_model=ApiResponse[dict],
)
async def config() -> ApiResponse[dict]:
    settings = get_settings()

    return ApiResponse[dict](
        data={
            "app_name": settings.app_name,
            "app_env": settings.app_env,
            "app_debug": settings.app_debug,
            "postgres_host": settings.postgres_host,
            "postgres_port": settings.postgres_port,
            "postgres_db": settings.postgres_db,
            "redis_host": settings.redis_host,
            "redis_port": settings.redis_port,
            "default_llm_provider": settings.default_llm_provider,
            "default_llm_model": settings.default_llm_model,
        }
    )
