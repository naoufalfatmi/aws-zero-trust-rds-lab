#!/usr/bin/env bash
# Runs on zt-app. Fetches the DB password from Secrets Manager and connects with verified TLS.
set -euo pipefail
cd ~
source ./app.env
if ! command -v psql >/dev/null; then
  sudo dnf install -y -q postgresql17 || sudo dnf install -y -q postgresql16 || sudo dnf install -y -q postgresql15
fi
aws s3 cp "s3://$BUCKET/certs/global-bundle.pem" ./global-bundle.pem --region "$AWS_REGION" >/dev/null
SECRET="$(aws secretsmanager get-secret-value --secret-id "$DB_SECRET_ARN" --region "$AWS_REGION" --query SecretString --output text)"
DB_USER="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["username"])' "$SECRET")"
export PGPASSWORD="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["password"])' "$SECRET")"

echo "== 1) Verified TLS connection (sslmode=verify-full)"
psql "host=$DB_ENDPOINT port=5432 dbname=ztapp user=$DB_USER sslmode=verify-full sslrootcert=global-bundle.pem" \
  -c "SELECT current_user, inet_server_addr() AS db_private_ip, s.ssl, s.version AS tls_version, s.cipher FROM pg_stat_ssl s WHERE s.pid = pg_backend_pid();"

echo "== 2) Plain-text connection attempt (sslmode=disable) - should be rejected by rds.force_ssl"
psql "host=$DB_ENDPOINT port=5432 dbname=ztapp user=$DB_USER sslmode=disable" -c "SELECT 1;" 2>&1 | tail -2 || true
unset PGPASSWORD
