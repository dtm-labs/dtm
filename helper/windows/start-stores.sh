#!/usr/bin/env bash
# Start the stores needed by the tests on Windows, where CI cannot use service containers.
# The servers are x64 builds: there are no official Windows ARM64 ones, so they run emulated.
# They listen on localhost only, with the same accounts as helper/compose.store.yml.
# usage: bash helper/windows/start-stores.sh <work-dir>
set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
mkdir -p "${1:?usage: start-stores.sh <work-dir>}"
work=$(cd "$1" && pwd)
workw=$(cygpath -m "$work")
mkdir -p "$work"/{downloads,logs,data/mongo}

trap 'rc=$?; [ $rc = 0 ] || tail -n 30 "$work"/logs/*.log; exit $rc' EXIT

# fetch <name> <sha256> <url>: download (unless cached), verify and extract
fetch() {
  local zip="$work/downloads/$1.zip"
  [ -f "$zip" ] || curl -fsSL --retry 3 -o "$zip" "$3"
  echo "$2 *$zip" | sha256sum -c -
  mkdir -p "$work/$1"
  # Windows' own tar reads zip files, and is quicker than unzip
  /c/Windows/System32/tar.exe -xf "$(cygpath -m "$zip")" -C "$workw/$1" --strip-components 1
}

# wait_for <name> <command...>: retry the command for up to 60 seconds
wait_for() {
  local name=$1
  shift
  for _ in $(seq 60); do
    if "$@" > /dev/null 2>&1; then
      echo "$name is up"
      return
    fi
    sleep 1
  done
  echo "$name did not start" >&2
  return 1
}

pids=()
fetch redis 885bbe7c561448d65b7330a74b173a215a9003ef6299eaf765d6e0f9f775c16a \
  https://github.com/redis-windows/redis-windows/releases/download/8.12.2/Redis-8.12.2-Windows-x64-msys2.zip & pids+=($!)
fetch mysql 7c3f1c09ba1b4a82df32a8d889533fceaf2692383e386a04ee708a12de66f129 \
  https://cdn.mysql.com/archives/mysql-8.0/mysql-8.0.40-winx64.zip & pids+=($!)
fetch mongo 59aa714af531e2b68ce01fa1be9999435fb9bc2b2002439f3271470113bdf7fe \
  https://fastdl.mongodb.org/windows/mongodb-windows-x86_64-7.0.14.zip & pids+=($!)
fetch postgres 88d657da19e66f01c15739831732c4e3c8788c732b65e9544fcec1f50de23067 \
  https://get.enterprisedb.com/postgresql/postgresql-13.16-1-windows-x64-binaries.zip & pids+=($!)
for pid in "${pids[@]}"; do wait "$pid"; done

"$work/mysql/bin/mysqld.exe" --no-defaults --initialize-insecure --datadir="$workw/data/mysql" > "$work/logs/mysql-init.log" 2>&1
echo mysecretpassword > "$work/data/pgpass"
"$work/postgres/bin/initdb.exe" -D "$workw/data/postgres" -U postgres -E UTF8 --locale=C \
  -A scram-sha-256 --pwfile="$workw/data/pgpass" > "$work/logs/postgres-init.log" 2>&1

(cd "$work/redis" && exec nohup ./redis-server.exe --port 6379 --bind 127.0.0.1 ::1 --save "" --appendonly no) \
  > "$work/logs/redis.log" 2>&1 < /dev/null &
nohup "$work/mysql/bin/mysqld.exe" --no-defaults --datadir="$workw/data/mysql" --port=3306 \
  --bind-address=127.0.0.1,::1 --mysqlx=OFF --console \
  --character-set-server=utf8mb4 --collation-server=utf8mb4_unicode_ci > "$work/logs/mysql.log" 2>&1 < /dev/null &
nohup "$work/mongo/bin/mongod.exe" --dbpath "$workw/data/mongo" --port 27017 --ipv6 --bind_ip localhost \
  --replSet rs0 > "$work/logs/mongo.log" 2>&1 < /dev/null &
"$work/postgres/bin/pg_ctl.exe" -D "$workw/data/postgres" -l "$workw/logs/postgres.log" -w \
  -o "-c max_prepared_transactions=1000 -c listen_addresses=localhost" start > "$work/logs/pg_ctl.log" 2>&1 < /dev/null

wait_for redis "$work/redis/redis-cli.exe" ping
wait_for mysql "$work/mysql/bin/mysqladmin.exe" --no-defaults -h127.0.0.1 -uroot ping
PGPASSWORD=mysecretpassword "$work/postgres/bin/psql.exe" -h localhost -U postgres -c "create database dtm"
echo "postgres is up"
# mongo transactions need a replica set
(cd "$root" && go run helper/windows/init-mongo-rs.go)
