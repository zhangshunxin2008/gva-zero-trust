#!/bin/bash
set -Eeuo pipefail

umask 077

readonly GVA_DATA=/data/gva
readonly CONFIG_FILE=/data/gva/config.yaml
readonly SOCKET=/run/mysqld/mysqld.sock

MYSQL_SOCKET_USER=""

log() {
    echo "[entrypoint] $*"
}

prepare_directories() {
    log "preparing data directories"
    mkdir -p "${GVA_DATA}/log" "${GVA_DATA}/uploads/file" "${GVA_DATA}/resource" /data/mysql /run/mysqld
    chown -R gva:gva "${GVA_DATA}"
    chown -R mysql:mysql /data/mysql /run/mysqld

    if [[ ! -f "${CONFIG_FILE}" ]]; then
        install -o gva -g gva -m 0600 /opt/gva/config.yaml "${CONFIG_FILE}"
    fi

    cp -a /opt/gva/resource/. "${GVA_DATA}/resource/"
    chown -R gva:gva "${GVA_DATA}/resource"
}

initialize_database() {
    if [[ -d /data/mysql/mysql ]]; then
        log "MariaDB data directory already initialized"
        return 0
    fi
    log "initializing MariaDB data directory"
    mariadb-install-db \
        --user=mysql \
        --datadir=/data/mysql \
        --auth-root-authentication-method=socket \
        --auth-root-socket-user=mysql \
        --skip-test-db >/dev/null
}

mysql_socket() {
    local binary="$1"
    shift
    if [[ "${MYSQL_SOCKET_USER}" == "mysql" ]]; then
        runuser -u mysql -- "${binary}" --protocol=socket --socket="${SOCKET}" -umysql "$@"
    else
        "${binary}" --protocol=socket --socket="${SOCKET}" -uroot "$@"
    fi
}

wait_for_mysql() {
    local attempt
    for attempt in $(seq 1 90); do
        if runuser -u mysql -- mariadb-admin --protocol=socket --socket="${SOCKET}" -umysql ping >/dev/null 2>&1; then
            MYSQL_SOCKET_USER=mysql
            return 0
        fi
        if mariadb-admin --protocol=socket --socket="${SOCKET}" -uroot ping >/dev/null 2>&1; then
            MYSQL_SOCKET_USER=root
            return 0
        fi
        sleep 1
    done
    return 1
}

prepare_directories
initialize_database

if [[ -z "${GVA_DB_PASSWORD:-}" || -z "${GVA_ADMIN_PASSWORD:-}" ]]; then
    log "GVA_DB_PASSWORD and GVA_ADMIN_PASSWORD must be set for first initialization."
    exit 1
fi

log "starting supervisor"
/usr/bin/supervisord -c /etc/supervisor/supervisord.conf &
SUPERVISOR_PID=$!

shutdown() {
    kill -TERM "${SUPERVISOR_PID}" 2>/dev/null || true
    wait "${SUPERVISOR_PID}" 2>/dev/null || true
}
trap shutdown TERM INT

log "waiting for MariaDB"
if ! wait_for_mysql; then
    log "MariaDB did not become ready within 90 seconds"
    exit 1
fi
log "MariaDB is ready (socket user: ${MYSQL_SOCKET_USER})"

mysql_socket mariadb <<SQL
CREATE DATABASE IF NOT EXISTS gva CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS 'gva'@'127.0.0.1' IDENTIFIED BY '${GVA_DB_PASSWORD}';
ALTER USER 'gva'@'127.0.0.1' IDENTIFIED BY '${GVA_DB_PASSWORD}';
GRANT ALL PRIVILEGES ON gva.* TO 'gva'@'127.0.0.1';
FLUSH PRIVILEGES;
SQL

log "waiting for the Gin-Vue-Admin API"
for _ in $(seq 1 90); do
    if curl -fsS -m 3 -X POST http://127.0.0.1:8888/init/checkdb >/dev/null 2>&1; then
        break
    fi
    sleep 1
done

CHECK_RESPONSE="$(curl -fsS -m 5 -X POST http://127.0.0.1:8888/init/checkdb)"

if jq -e '.data.needInit == true' >/dev/null <<<"${CHECK_RESPONSE}"; then
    log "initializing the database schema and administrator"
    INIT_PAYLOAD="$(
        jq -nc \
            --arg adminPassword "${GVA_ADMIN_PASSWORD}" \
            --arg password "${GVA_DB_PASSWORD}" \
            '{adminPassword:$adminPassword,dbType:"mysql",host:"127.0.0.1",port:"3306",userName:"gva",password:$password,dbName:"gva"}'
    )"
    INIT_RESPONSE="$(curl -fsS -m 180 \
        -H 'Content-Type: application/json' \
        --data-binary "${INIT_PAYLOAD}" \
        http://127.0.0.1:8888/init/initdb)"
    if ! jq -e '.code == 0' >/dev/null <<<"${INIT_RESPONSE}"; then
        log "Gin-Vue-Admin initialization failed: ${INIT_RESPONSE}"
        exit 1
    fi

    mysql_socket mariadb gva <<'SQL'
UPDATE sys_users
SET password = '!disabled-seed-account!', enable = 2
WHERE username = 'a303176530';
SQL
    chmod 0600 "${CONFIG_FILE}"
fi

log "waiting for Gin-Vue-Admin to report a ready database"
for _ in $(seq 1 90); do
    if curl -fsS -m 3 -X POST http://127.0.0.1:8888/init/checkdb \
        | jq -e '.data.needInit == false' >/dev/null 2>&1; then
        log "Gin-Vue-Admin is initialized"
        break
    fi
    sleep 1
done

curl -fsS -m 3 -X POST http://127.0.0.1:8888/init/checkdb \
    | jq -e '.data.needInit == false' >/dev/null

log "Gin-Vue-Admin is ready"
wait "${SUPERVISOR_PID}"
