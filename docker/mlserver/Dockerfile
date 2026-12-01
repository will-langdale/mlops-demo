FROM docker.io/library/python:3.12-slim-trixie@sha256:5b5fe805d367f8f5a359ded6ab2652b7f9a206453ee6ee789c0045ba6ec15016 AS base

USER 0
# CPU inference wheels need the OpenMP and C++ runtime libraries
RUN apt-get update && apt-get install -y --no-install-recommends libgomp1 libstdc++6 \
    && rm -rf /var/lib/apt/lists/*

FROM base AS build
COPY --from=ghcr.io/astral-sh/uv:0.13.1@sha256:4a1f3666816dafadd20ceb71eac9a7d56d7ef30279f7d64048519ab901ada336 /uv /usr/local/bin/uv
WORKDIR /build
COPY pyproject.toml uv.lock ./
RUN --mount=type=cache,target=/root/.cache/uv \
    UV_PROJECT_ENVIRONMENT=/opt/deps UV_LINK_MODE=copy \
    uv sync --locked --no-dev --no-build --no-python-downloads

FROM base
# Demo behaviour
# MLflow loads registered model artefacts and the sidecar writes the repository settings
COPY --from=build /opt/deps /opt/deps
RUN install -d -o 65532 -g 65532 /runtime/models
ENV PYTHONDONTWRITEBYTECODE=1
USER 65532:65532
ENTRYPOINT ["/opt/deps/bin/mlserver"]
