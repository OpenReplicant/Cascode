# The harness as a container (plan §7c): `cascode serve` for Substrate's stack, and the same image for Morphogen's
# sandboxed runs. No models inside: System 1 is a decision server reached over HTTP (through the gateway in the
# stack), System 2 is NIM through the gateway. No secrets inside: keys come from the environment at run time.
# The default command binds 0.0.0.0, so it needs CASCODE_SERVE_TOKEN at run time (callers send
# `Authorization: Bearer <token>`); without it `cascode serve` refuses to start (2026-12-12).
FROM docker.io/library/python:3.12.12-slim-bookworm

ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 PIP_NO_CACHE_DIR=1 PIP_DISABLE_PIP_VERSION_CHECK=1
WORKDIR /app
COPY pyproject.toml README.md ./
COPY cascode ./cascode
RUN pip install ".[serve,mcp]"
COPY skills ./skills
COPY sealed ./sealed
COPY schemas ./schemas
COPY scripts ./scripts

RUN useradd --create-home --uid 10001 cascode && mkdir -p /data && chown cascode /data
USER cascode
VOLUME ["/data"]
EXPOSE 8095
ENTRYPOINT ["cascode"]
CMD ["serve", "--skill", "skills/doclabel", "--host", "0.0.0.0", "--port", "8095", "--out", "/data/serve"]
