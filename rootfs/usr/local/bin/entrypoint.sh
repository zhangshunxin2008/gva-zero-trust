#!/bin/bash
set -Eeuo pipefail

umask 077

readonly GVA_DATA=/data/gva
readonly CONFIG_FILE=/data/gva/config.yaml
readonly SOCKET=/run/mysqld/mysqld.sock
readonly ROOT_PASSWORD_FILE=/data/mysql/.root-password

FRESH_INIT=0
MYSQL_ROOT_PASSWORD=""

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

    if [[ -n "$(ls -A /data/mysql 2>/dev/null)" ]]; then
        log "removing an incomplete previous MariaDB initialization"
        find /data/mysql -mindepth 1 -maxdepth 1 -exec rm -rf -- {} +
    fi

    log "initializing MariaDB data directory"
    mariadb-install-db \
        --user=mysql \
        --datadir=/data/mysql \
        --auth-root-authentication-method=normal \
        --skip-test-db >/dev/null

    FRESH_INIT=1
}

load_root_password() {
    if [[ -s "${ROOT_PASSWORD_FILE}" ]]; then
        MYSQL_ROOT_PASSWORD="$(cat "${ROOT_PASSWORD_FILE}")"
        return 0
    fi

    MYSQL_ROOT_PASSWORD="$(head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n')"
    printf '%s' "${MYSQL_ROOT_PASSWORD}" > "${ROOT_PASSWORD_FILE}"
    chown root:root "${ROOT_PASSWORD_FILE}"
    chmod 0600 "${ROOT_PASSWORD_FILE}"
}

mysql_root() {
    local binary="$1"
    shift
    MYSQL_PWD="${MYSQL_ROOT_PASSWORD}" "${binary}" --protocol=socket --socket="${SOCKET}" -uroot "$@"
}

wait_for_mysql() {
    local attempt
    for attempt in $(seq 1 90); do
        if mariadb-admin --protocol=socket --socket="${SOCKET}" ping >/dev/null 2>&1; then
            return 0
        fi
        sleep 1
    done
    return 1
}

secure_fresh_root_account() {
    log "setting the MariaDB root password"
    MYSQL_PWD="" mariadb --protocol=socket --socket="${SOCKET}" -uroot \
        -e "ALTER USER 'root'@'localhost' IDENTIFIED BY '${MYSQL_ROOT_PASSWORD}'"

    log "removing the other default MariaDB root accounts"
    local host
    while IFS= read -r host; do
        [[ -z "${host}" ]] && continue
        log "dropping root@${host}"
        mysql_root mariadb -e "DROP USER 'root'@'${host}'"
    done < <(mysql_root mariadb -N -B -e "SELECT Host FROM mysql.user WHERE User = 'root' AND Host <> 'localhost'")
}

prepare_directories
initialize_database
load_root_password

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

if [[ "${FRESH_INIT}" == "1" ]]; then
    secure_fresh_root_account
fi

for _ in $(seq 1 30); do
    if mysql_root mariadb -e 'SELECT 1' >/dev/null 2>&1; then
        break
    fi
    sleep 1
done
log "MariaDB is ready"

mysql_root mariadb <<SQL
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

    mysql_root mariadb gva <<'SQL'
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
