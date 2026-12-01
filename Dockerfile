# 基础镜像可通过构建参数替换（国内网络访问 docker.io 受限时用加速源）：
#   docker compose build --build-arg PYTHON_IMAGE=docker.m.daocloud.io/library/python:3.12-slim
ARG PYTHON_IMAGE=python:3.12-slim
FROM ${PYTHON_IMAGE} AS base

ENV PYTHONDONTWRITEBYTECODE=1
ENV PYTHONUNBUFFERED=1
ENV PIP_NO_CACHE_DIR=1

WORKDIR /app

# ---- 系统层补丁 ----
# 之前为了避开 Debian 源不可达，这里完全不跑 apt。但 trivy 会扫 debian 包的 CVE，
# 基础镜像里的 libzstd1 等系统库会随上游发布修复版本，不升级就一直带着 HIGH。
# 所以改成"换国内源 → 只做 upgrade（不装新包）→ 清缓存"，保持不额外引入包的原则。
ARG DEBIAN_MIRROR=mirrors.tuna.tsinghua.edu.cn
RUN set -eux; \
    for f in /etc/apt/sources.list /etc/apt/sources.list.d/debian.sources; do \
        if [ -f "$f" ]; then \
            sed -i -e "s|deb.debian.org|${DEBIAN_MIRROR}|g" \
                   -e "s|security.debian.org|${DEBIAN_MIRROR}|g" "$f" || true; \
        fi; \
    done; \
    apt-get update; \
    apt-get upgrade -y --no-install-recommends; \
    rm -rf /var/lib/apt/lists/*

COPY requirements.txt .

# PyPI 源可替换（国内网络访问 pypi.org 极慢时用镜像源）：
#   docker compose build --build-arg PIP_INDEX_URL=https://pypi.tuna.tsinghua.edu.cn/simple
# 生产/CI 环境保持默认官方源即可，无需改代码。
ARG PIP_INDEX_URL=https://pypi.org/simple

# setuptools 也要升：基础镜像自带 70.3.0，带 CVE-2025-47273（PackageIndex 路径穿越）。
# 运行时其实用不到它（只装 wheel，不现场构建包），但 trivy 扫到就会算 HIGH。
RUN pip install --upgrade pip setuptools -i ${PIP_INDEX_URL} \
    && pip install -r requirements.txt -i ${PIP_INDEX_URL}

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