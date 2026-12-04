#!/usr/bin/env bash
# PR check: the api test suite against a throwaway Postgres (Phase 7B).
# Runs in python:3.12.15-slim-trixie, the api image's base, from app/api.
# TEST_DATABASE_URL points at the "pg" container started by an earlier step.
set -euo pipefail

pip install --quiet --no-cache-dir --root-user-action=ignore -r requirements-dev.txt

# The database container starts in the background: wait until it accepts connections.
python - <<'PY'
import os, sys, time
import psycopg
url = os.environ["TEST_DATABASE_URL"].replace("postgresql+psycopg://", "postgresql://")
url = url.rsplit("/", 1)[0] + "/postgres"
for attempt in range(60):
    try:
        psycopg.connect(url, connect_timeout=2).close()
        print(f"postgres ready after {attempt} retries")
        sys.exit(0)
    except psycopg.OperationalError:
        time.sleep(1)
sys.exit("postgres not ready after 60 s")
PY

python -m pytest -q
