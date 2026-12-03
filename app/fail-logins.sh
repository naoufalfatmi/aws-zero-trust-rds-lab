#!/usr/bin/env bash
# Runs on zt-app. Simulates password guessing: 5 logins with wrong passwords, TLS still enforced.
cd ~; source ./app.env
for i in 1 2 3 4 5; do
  PGPASSWORD="WrongGuess-$i" psql "host=$DB_ENDPOINT port=5432 dbname=ztapp user=ztadmin sslmode=verify-full sslrootcert=global-bundle.pem" \
    -c "SELECT 1;" 2>&1 | tail -1
  sleep 2
done
echo "Done: 5 failed attempts at $(date -u +%H:%M:%S) UTC"
