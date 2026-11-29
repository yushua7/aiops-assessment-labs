FROM python:3.10-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    FLASK_APP=wsgi:app \
    APP_ENV=production

WORKDIR /app

RUN useradd --create-home --uid 10001 appuser

# Copy requirements first so the dependency layer is cached between code changes
COPY requirements.txt .
RUN pip install -r requirements.txt

COPY --chown=appuser:appuser . .
RUN chmod +x entrypoint.sh

USER appuser
EXPOSE 8000
ENTRYPOINT ["./entrypoint.sh"]
