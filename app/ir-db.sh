#!/usr/bin/env bash
# Runs on zt-app. Incident response helper for the database.
# Usage: bash ir-db.sh seed     -> create customers table with 5 rows (the "good" state)
#        bash ir-db.sh damage   -> delete every row (the simulated attacker action)
#        bash ir-db.sh count [app-restored.env] -> count rows (default: original zt-db)
set -euo pipefail
cd ~
ENV_FILE="${2:-app.env}"; source "./$ENV_FILE"
SECRET="$(aws secretsmanager get-secret-value --secret-id "$DB_SECRET_ARN" --region "$AWS_REGION" --query SecretString --output text)"
DB_USER="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["username"])' "$SECRET")"
export PGPASSWORD="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["password"])' "$SECRET")"
q () { psql "host=$DB_ENDPOINT port=5432 dbname=ztapp user=$DB_USER sslmode=verify-full sslrootcert=global-bundle.pem" -v ON_ERROR_STOP=1 -c "$1"; }
case "${1:-}" in
  seed)
    q "CREATE TABLE IF NOT EXISTS customers (id serial PRIMARY KEY, name text, email text, created_at timestamptz DEFAULT now());"
    q "INSERT INTO customers (name,email) VALUES ('Alice Martin','alice@example.com'),('Bilal Haddad','bilal@example.com'),('Chloe Tremblay','chloe@example.com'),('David Okafor','david@example.com'),('Emma Roy','emma@example.com');"
    q "SELECT count(*) AS rows_present, now() AS db_time_utc FROM customers;" ;;
  damage)
    q "DELETE FROM customers;"
    q "SELECT count(*) AS rows_present, now() AS db_time_utc FROM customers;" ;;
  count)
    echo "Database: $DB_ENDPOINT"
    q "SELECT count(*) AS rows_present, now() AS db_time_utc FROM customers;"
    q "SELECT id, name, email FROM customers ORDER BY id;" ;;
  *) echo "usage: $0 seed|damage|count [env-file]"; exit 1 ;;
esac
unset PGPASSWORD
