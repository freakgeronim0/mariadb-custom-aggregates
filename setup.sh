#!/usr/bin/env bash
# One-step setup:
#   1. checks that a MariaDB server is reachable,
#   2. downloads the OpenFlights data (a pinned commit of mariadb/openflights),
#   3. loads it into the database flightdb2 (dropped and recreated!),
#   4. installs the custom aggregates and runs the correctness checks.
#
# Usage:  ./setup.sh
# Env:    MARIADB  client command, default "mariadb"
#                  e.g. MARIADB="sudo mariadb"  or  MARIADB="mariadb -u root -p"

set -euo pipefail
cd "$(dirname "$0")"

MARIADB=${MARIADB:-mariadb}
OPENFLIGHTS_REPO=https://github.com/mariadb/openflights.git
OPENFLIGHTS_COMMIT=1608b8d24f30d153175dcc16bfe50e56dcc9256e

client() { $MARIADB "$@"; }  # unquoted on purpose: MARIADB may hold options

echo "[1/4] Connecting to MariaDB ($MARIADB)..."
if ! client -N -e "SELECT CONCAT('      MariaDB ', VERSION())"; then
  echo "Cannot connect. Is the server running? Set MARIADB to a working client" >&2
  echo "command, e.g.  MARIADB=\"sudo mariadb\" ./setup.sh" >&2
  exit 1
fi

echo "[2/4] Getting OpenFlights data (mariadb/openflights @ ${OPENFLIGHTS_COMMIT:0:7})..."
if [ ! -d data/openflights/.git ]; then
  git -c core.autocrlf=false clone -q "$OPENFLIGHTS_REPO" data/openflights
fi
git -C data/openflights -c advice.detachedHead=false checkout -q "$OPENFLIGHTS_COMMIT"

echo "[3/4] Loading data into database flightdb2..."
(
  cd data/openflights
  client < sql/create.sql > /dev/null
  client --local-infile=1 < sql/load-data.sql > /dev/null
)
client -N flightdb2 -e "SELECT CONCAT('      ', (SELECT COUNT(*) FROM airports), ' airports, ',
                                       (SELECT COUNT(*) FROM airlines), ' airlines, ',
                                       (SELECT COUNT(*) FROM routes),   ' routes')"

echo "[4/4] Installing custom aggregates and running checks..."
client < sql/10_aggregates.sql
client < sql/50_oracle_mode.sql > /dev/null
result=$(client -N < sql/30_check.sql)
echo "$result" | grep -v '^PASS' | sed 's/^/      /'
if echo "$result" | grep -q '^FAIL'; then
  exit 1
fi

cat <<'EOF'

Done. Try it:
  mariadb flightdb2 -e "SELECT country, median_of(elevation) FROM airports GROUP BY country LIMIT 5"
More examples:  mariadb flightdb2 < sql/20_examples.sql
Benchmarks:     bench/run.sh
EOF
