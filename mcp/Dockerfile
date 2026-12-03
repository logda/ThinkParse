# ThinkParse MCP server image: streamable-http transport, non-root.
# Build from the mcp/ directory: docker build -t thinkparse-mcp:0.1.0 .
# The three ARGs below are overridable for hosts that cannot reach Docker Hub /
# PyPI at speed, e.g. the CNB build nodes:
#   --build-arg BUILD_BASE=docker.m.daocloud.io/library/python:3.12-slim
#   --build-arg RUNTIME_BASE=docker.m.daocloud.io/library/python:3.12-slim
#   --build-arg PIP_INDEX_URL=https://mirrors.aliyun.com/pypi/simple
# Global ARGs must precede the first FROM to be usable in any FROM line.
ARG BUILD_BASE=python:3.12-slim
ARG RUNTIME_BASE=python:3.12-slim
ARG PIP_INDEX_URL=https://pypi.org/simple

FROM ${BUILD_BASE} AS builder
# A global ARG only reaches FROM lines; re-declare it to use it in a RUN.
ARG PIP_INDEX_URL
# uv from PyPI rather than the ghcr.io image: one less foreign registry to
# reach, and the same index the control image uses.
RUN pip install --no-cache-dir "uv>=0.5" -i "${PIP_INDEX_URL}"
WORKDIR /app
COPY pyproject.toml uv.lock ./
COPY src ./src
# Runtime deps only (uvicorn/starlette arrive as mcp's transitive deps).
# uv.lock pins every wheel to its own mirror URL; PIP_INDEX_URL does not apply here.
RUN uv sync --frozen --no-dev --no-editable

FROM ${RUNTIME_BASE}
RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin app
WORKDIR /app
COPY --from=builder /app/.venv /app/.venv
ENV PATH="/app/.venv/bin:$PATH" \
    PYTHONUNBUFFERED=1 \
    MCP_TRANSPORT=streamable-http
USER app
EXPOSE 8765
ENTRYPOINT ["python", "-m", "thinkparse_mcp"]
