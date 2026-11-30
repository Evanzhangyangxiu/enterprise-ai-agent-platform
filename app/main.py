import logging
from contextlib import asynccontextmanager

from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware

from app.api.v1.docker_deploy import router as docker_deploy_router
from app.core.config import get_settings
from app.schemas.response import ApiResponse


@asynccontextmanager
async def lifespan(app: FastAPI):
    """应用生命周期：启动前 / 关闭后各执行一次。"""
    settings = get_settings()

    logging.basicConfig(
        level=settings.log_level.upper(),
        format="%(asctime)s | %(levelname)s | %(name)s | %(message)s",
    )

    yield


def create_app() -> FastAPI:
    settings = get_settings()

    app = FastAPI(
        title=settings.app_name,
        version="0.1.0",
        debug=settings.app_debug,
        lifespan=lifespan,
    )

    app.add_middleware(
        CORSMiddleware,
        allow_origins=["*"],
        allow_credentials=False,
        allow_methods=["*"],
        allow_headers=["*"],
    )

    # 业务路由统一挂到 /api/v1 下
    # docker_deploy 模块内部路径为 /docker-deploy/*，
    # 叠加前缀后即 /api/v1/docker-deploy/*
    app.include_router(
        docker_deploy_router,
        prefix="/api/v1",
        tags=["docker-deploy"],
    )

    @app.get("/health", response_model=ApiResponse[dict], tags=["system"])
    async def health() -> ApiResponse[dict]:
        """进程级探活，不依赖外部中间件。"""
        return ApiResponse[dict](data={"status": "ok"})

    return app


app = create_app()
