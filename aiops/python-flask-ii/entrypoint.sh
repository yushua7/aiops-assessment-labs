#!/bin/sh
set -e
echo "Applying database migrations..."
flask db upgrade
echo "Starting gunicorn with ${GUNICORN_WORKERS:-2} workers"
exec gunicorn \
  --workers "${GUNICORN_WORKERS:-2}" \
  --bind 0.0.0.0:8000 \
  --access-logfile - \
  --error-logfile - \
  --timeout 30 \
  wsgi:app
