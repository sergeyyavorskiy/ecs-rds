#!/usr/bin/env bash
set -euo pipefail

# Run this script from a controlled host inside the VPC (for example, a short-
# lived SSM-managed runner in an application subnet). The runner's security
# group must temporarily be allowed to connect to the DB on TCP/5432.
: "${AWS_REGION:?Set AWS_REGION}"
: "${DB_ENDPOINT:?Set DB_ENDPOINT to the RDS endpoint hostname}"
: "${DB_NAME:=appdb}"
: "${MASTER_SECRET_ARN:?Set MASTER_SECRET_ARN to the RDS-managed master secret ARN}"
: "${APP_SECRET_ARN:?Set APP_SECRET_ARN to the application DB secret ARN}"
: "${RDS_CA_BUNDLE:?Set RDS_CA_BUNDLE to the downloaded global-bundle.pem path}"

command -v aws >/dev/null || { echo 'aws CLI is required' >&2; exit 1; }
command -v psql >/dev/null || { echo 'psql is required' >&2; exit 1; }
command -v python3 >/dev/null || { echo 'python3 is required' >&2; exit 1; }
[[ -r "$RDS_CA_BUNDLE" ]] || { echo 'RDS CA bundle is not readable' >&2; exit 1; }

# Secret values stay in process environment / memory; never echo them.
master_json="$(aws secretsmanager get-secret-value \
  --region "$AWS_REGION" --secret-id "$MASTER_SECRET_ARN" \
  --query SecretString --output text)"
app_json="$(aws secretsmanager get-secret-value \
  --region "$AWS_REGION" --secret-id "$APP_SECRET_ARN" \
  --query SecretString --output text)"

export MASTER_DB_USERNAME
export PGPASSWORD
export APP_DB_PASSWORD
MASTER_DB_USERNAME="$(printf '%s' "$master_json" | python3 -c 'import json,sys; print(json.load(sys.stdin)["username"])')"
PGPASSWORD="$(printf '%s' "$master_json" | python3 -c 'import json,sys; print(json.load(sys.stdin)["password"])')"
APP_DB_USERNAME="$(printf '%s' "$app_json" | python3 -c 'import json,sys; print(json.load(sys.stdin)["username"])')"
APP_DB_PASSWORD="$(printf '%s' "$app_json" | python3 -c 'import json,sys; print(json.load(sys.stdin)["password"])')"

if [[ "$APP_DB_USERNAME" != "api_app" ]]; then
  echo "Expected application secret username 'api_app'; got '$APP_DB_USERNAME'." >&2
  exit 1
fi

export PGSSLMODE=verify-full
export PGSSLROOTCERT="$RDS_CA_BUNDLE"

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
psql "host=${DB_ENDPOINT} port=5432 dbname=${DB_NAME} user=${MASTER_DB_USERNAME} sslmode=verify-full sslrootcert=${RDS_CA_BUNDLE}" \
  --set ON_ERROR_STOP=1 \
  --file "${script_dir}/../db/bootstrap.sql"

unset PGPASSWORD APP_DB_PASSWORD master_json app_json
printf 'Database role api_app and api.items table are ready.\n'
