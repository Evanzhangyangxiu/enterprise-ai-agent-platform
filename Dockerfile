# 基础镜像可通过构建参数替换（国内网络访问 docker.io 受限时用加速源）：
#   docker compose build --build-arg PYTHON_IMAGE=docker.m.daocloud.io/library/python:3.12-slim
ARG PYTHON_IMAGE=python:3.12-slim
FROM ${PYTHON_IMAGE} AS base

ENV PYTHONDONTWRITEBYTECODE=1
ENV PYTHONUNBUFFERED=1
ENV PIP_NO_CACHE_DIR=1

WORKDIR /app

# 说明：容器健康检查由 deploy/scripts/docker-healthcheck.py 用 Python 标准库实现，
# 不依赖 curl / netcat，因此这里不再 apt-get，可避开 Debian 源不可达导致的构建失败，
# 同时缩小镜像、减少攻击面。若确需在镜像内使用 curl，请先把 sources 换成国内镜像源。

COPY requirements.txt .

RUN pip install --upgrade pip \
    && pip install -r requirements.txt

COPY app ./app
COPY deploy ./deploy

RUN mkdir -p /app/logs /app/storage

RUN adduser --disabled-password --gecos "" appuser \
    && chown -R appuser:appuser /app

USER appuser

EXPOSE 8000

HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
  CMD python /app/deploy/scripts/docker-healthcheck.py || exit 1

CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000"]