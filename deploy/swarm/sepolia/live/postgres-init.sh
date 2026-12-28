#!/usr/bin/env bash
# Runs once on the explorer stack's empty PostgreSQL volume.
set -euo pipefail
export L2_PASSWORD="$(< /run/secrets/l2-db-password)"
psql -X -v ON_ERROR_STOP=1 -U postgres -d postgres <<'SQL'
\getenv l2_password L2_PASSWORD
CREATE ROLE eez_l2_explorer LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE PASSWORD :'l2_password';
CREATE DATABASE eez_l2_explorer OWNER eez_l2_explorer;
REVOKE ALL ON DATABASE eez_l2_explorer FROM PUBLIC;
SQL
unset L2_PASSWORD
