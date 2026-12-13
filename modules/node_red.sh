#!/usr/bin/env bash

NODE_RED_DIR="/docker/node-red"
NODE_RED_DATA="$NODE_RED_DIR/data"
NODE_RED_COMPOSE="$NODE_RED_DIR/compose.yaml"
NODE_RED_BACKUP="$NODE_RED_DIR/backup"
NODE_RED_IMAGE="nodered/node-red:latest"
NODE_RED_CLI="/usr/src/node-red/node_modules/.bin/node-red"
NODE_RED_PROJECT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"



node_red_create_admin_auth() {
    local admin_password
    local admin_password_confirm
    local password_hash
    local auth_file="$NODE_RED_DATA/admin-auth.json"

    echo
    echo "========== НАСТРОЙКА АДМИНИСТРАТОРА NODE-RED =========="

    unset NODE_RED_ADMIN_PASSWORD

    read -r -s -p "Пароль администратора (минимум 12 символов): " admin_password
    echo
    read -r -s -p "Повтори пароль: " admin_password_confirm
    echo

    if [[ "$admin_password" != "$admin_password_confirm" ]]; then
        unset admin_password admin_password_confirm
        error "Пароли не совпадают."
        return 1
    fi

    if (( ${#admin_password} < 12 )); then
        unset admin_password admin_password_confirm
        error "Пароль должен содержать минимум 12 символов."
        return 1
    fi

    if ! password_hash="$(
        printf '%s\n' "$admin_password" |
        docker run --rm -i \
            --entrypoint "$NODE_RED_CLI" \
            "$NODE_RED_IMAGE" admin hash-pw
    )"; then
        unset admin_password admin_password_confirm
        error "Не удалось создать bcrypt-хеш."
        return 1
    fi

    password_hash="${password_hash#Password: }"

    if [[ ! "$password_hash" =~ ^\$2[aby]\$[0-9]{2}\$[./A-Za-z0-9]{53}$ ]]; then
        unset admin_password admin_password_confirm
        error "Получен некорректный bcrypt-хеш."
        return 1
    fi

    install -d -o 1000 -g 1000 -m 700 "$NODE_RED_DATA"

    NODE_RED_ADMIN_PASSWORD="$admin_password"
    unset admin_password admin_password_confirm

    if ! python3 - "$auth_file" "$password_hash" <<'PYAUTH'
import json
import os
import sys
import tempfile

path, password_hash = sys.argv[1:3]
data = {
    "type": "credentials",
    "users": [{
        "username": "admin",
        "password": password_hash,
        "permissions": "*"
    }]
}

directory = os.path.dirname(path)
fd, temporary = tempfile.mkstemp(prefix=".admin-auth-", dir=directory)

try:
    with os.fdopen(fd, "w") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
        f.flush()
        os.fsync(f.fileno())

    os.chmod(temporary, 0o600)
    os.chown(temporary, 1000, 1000)
    os.replace(temporary, path)
except Exception:
    try:
        os.unlink(temporary)
    except FileNotFoundError:
        pass
    raise
PYAUTH
    then
        unset NODE_RED_ADMIN_PASSWORD
        error "Не удалось записать admin-auth.json."
        return 1
    fi

    info "Файл авторизации создан: $auth_file"
    return 0
}


node_red_create_config() {
    local node_red_port
    local temp_dir

    echo
    echo "========== КОНФИГУРАЦИЯ NODE-RED =========="

    if [[ -e "$NODE_RED_DIR" ]]; then
        error "Каталог $NODE_RED_DIR уже существует."
        return 1
    fi

    read -r -p "Порт Node-RED [1880]: " node_red_port
    node_red_port="${node_red_port:-1880}"

    if [[ ! "$node_red_port" =~ ^[0-9]+$ ]] ||
       (( node_red_port < 1 || node_red_port > 65535 )); then
        error "Некорректный номер порта."
        return 1
    fi

    if ! python3 - "$node_red_port" <<'PYPORT'
import socket
import sys

port = int(sys.argv[1])
sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
try:
    sock.bind(("0.0.0.0", port))
except OSError:
    sys.exit(1)
finally:
    sock.close()
PYPORT
    then
        error "Порт $node_red_port уже занят или недоступен."
        return 1
    fi

    install -d -o root -g root -m 755 "$(dirname "$NODE_RED_DIR")"

    temp_dir="$(mktemp -d "$(dirname "$NODE_RED_DIR")/.node-red-install.XXXXXX")" || {
        error "Не удалось создать временный каталог."
        return 1
    }

    if ! mkdir -m 700 "$temp_dir/data"; then
        rm -rf -- "$temp_dir"
        error "Не удалось подготовить временный каталог данных."
        return 1
    fi

    if ! python3 - "$temp_dir" "$node_red_port" <<'PYCONFIG'
import os
import secrets
import sys
from pathlib import Path

root = Path(sys.argv[1])
port = sys.argv[2]
secret = secrets.token_hex(32)

files = {
    "package.json": """{
  "name": "node-red-project",
  "version": "0.0.1",
  "private": true,
  "dependencies": {}
}
""",
    ".env": f"""TZ=Europe/Moscow
NODE_RED_PORT={port}
NODE_RED_CREDENTIAL_SECRET={secret}
""",
    "compose.yaml": """services:
  node-red:
    image: nodered/node-red:latest
    container_name: node-red
    restart: unless-stopped
    init: true
    network_mode: host
    environment:
      TZ: ${TZ:-Europe/Moscow}
      PORT: ${NODE_RED_PORT:-1880}
      NODE_RED_CREDENTIAL_SECRET: ${NODE_RED_CREDENTIAL_SECRET:?Credential secret is required}
    group_add:
      - "20"
    devices:
      - /dev/serial/rs485/ttyRS485-00:/dev/ttyRS485-00
      - /dev/serial/rs485/ttyRS485-01:/dev/ttyRS485-01
    volumes:
      - /docker/node-red/data:/data
""",
}

for name, content in files.items():
    path = root / name
    path.write_text(content)
    os.chmod(path, 0o600 if name == ".env" else 0o644)

settings = root / "data" / "settings.js"
settings.write_text("""module.exports = {
    flowFile: 'flows.json',
    credentialSecret: process.env.NODE_RED_CREDENTIAL_SECRET,
    adminAuth: require('/data/admin-auth.json'),
    flowFilePretty: true,
    uiPort: Number(process.env.PORT) || 1880
};
""")
os.chmod(settings, 0o644)
os.chown(settings, 0, 0)
PYCONFIG
    then
        rm -rf -- "$temp_dir"
        error "Не удалось создать конфигурацию Node-RED."
        return 1
    fi

    if ! install -d -o root -g root -m 755 "$temp_dir/backup"; then
        rm -rf -- "$temp_dir"
        error "Не удалось создать каталог резервных копий."
        return 1
    fi

    if ! chown -R 1000:1000 "$temp_dir/data"; then
        rm -rf -- "$temp_dir"
        error "Не удалось настроить права каталога данных."
        return 1
    fi

    if [[ -e "$NODE_RED_DIR" ]]; then
        rm -rf -- "$temp_dir"
        error "Каталог $NODE_RED_DIR появился во время установки."
        return 1
    fi

    if ! mv -T -- "$temp_dir" "$NODE_RED_DIR"; then
        rm -rf -- "$temp_dir"
        error "Не удалось перенести конфигурацию в $NODE_RED_DIR."
        return 1
    fi

    info "Конфигурация Node-RED создана."
    info "Порт: $node_red_port"
    return 0
}

docker_install() {
    echo
    echo "========== ПРОВЕРКА DOCKER =========="

    . /etc/os-release

    if [[ "${VERSION_CODENAME:-}" != "trixie" ]]; then
        error "Поддерживается Debian Trixie. Обнаружено: ${VERSION_CODENAME:-unknown}"
        return 1
    fi

    if command -v docker >/dev/null 2>&1; then
        if ! docker compose version >/dev/null 2>&1; then
            error "Docker установлен, но Docker Compose недоступен."
            warn "Автоматическая замена существующей установки запрещена."
            return 1
        fi

        info "Docker и Docker Compose уже установлены."

        if ! systemctl enable --now docker; then
            error "Не удалось включить или запустить службу Docker."
            return 1
        fi

        if ! docker info >/dev/null 2>&1; then
            error "Docker Engine не отвечает."
            return 1
        fi

        return 0
    fi

    local package
    local conflicts=0

    for package in \
        docker.io docker-doc docker-compose podman-docker \
        containerd runc docker-ce docker-ce-cli \
        docker-buildx-plugin docker-compose-plugin; do

        if dpkg-query -W -f='${db:Status-Abbrev}' "$package" 2>/dev/null |
            grep -q '^ii'; then
            error "Обнаружен конфликтующий пакет: $package"
            conflicts=1
        fi
    done

    if (( conflicts != 0 )); then
        error "Автоматическая установка Docker остановлена."
        warn "Конфликтующие пакеты автоматически удаляться не будут."
        return 1
    fi

    info "Установка Docker Engine из официального репозитория..."

    if ! apt-get update; then
        error "Не удалось обновить список пакетов."
        return 1
    fi

    if ! apt-get install -y ca-certificates curl; then
        error "Не удалось установить зависимости Docker."
        return 1
    fi

    if ! install -m 0755 -d /etc/apt/keyrings; then
        error "Не удалось создать каталог /etc/apt/keyrings."
        return 1
    fi

    if ! curl -fsSL https://download.docker.com/linux/debian/gpg \
        -o /etc/apt/keyrings/docker.asc; then
        error "Не удалось загрузить ключ репозитория Docker."
        return 1
    fi

    if ! chmod a+r /etc/apt/keyrings/docker.asc; then
        error "Не удалось установить права на ключ Docker."
        return 1
    fi

    local architecture
    if ! architecture=$(dpkg --print-architecture); then
        error "Не удалось определить архитектуру системы."
        return 1
    fi

    if ! cat > /etc/apt/sources.list.d/docker.sources <<EOF
Types: deb
URIs: https://download.docker.com/linux/debian
Suites: ${VERSION_CODENAME}
Components: stable
Architectures: ${architecture}
Signed-By: /etc/apt/keyrings/docker.asc
EOF
    then
        error "Не удалось создать файл репозитория Docker."
        return 1
    fi

    if ! apt-get update; then
        error "Не удалось обновить список пакетов Docker."
        return 1
    fi

    if ! apt-get install -y \
        docker-ce \
        docker-ce-cli \
        containerd.io \
        docker-buildx-plugin \
        docker-compose-plugin; then
        error "Не удалось установить Docker Engine."
        return 1
    fi

    if ! systemctl enable --now docker; then
        error "Не удалось включить или запустить службу Docker."
        return 1
    fi

    if ! docker info >/dev/null 2>&1; then
        error "Docker Engine не отвечает."
        return 1
    fi

    if ! docker compose version; then
        error "Docker Compose после установки недоступен."
        return 1
    fi

    info "Docker Engine и Docker Compose успешно установлены."
    return 0
}

node_red_install_check() {
    local missing=0

    echo
    echo "========== ПРОВЕРКА УСТАНОВКИ NODE-RED =========="

    for command in docker openssl python3 curl; do
        if command -v "$command" >/dev/null 2>&1; then
            info "$command: найден"
        else
            error "$command: не найден"
            missing=1
        fi
    done

    if ! docker compose version >/dev/null 2>&1; then
        error "Docker Compose недоступен."
        missing=1
    else
        info "Docker Compose: доступен"
    fi

    if ! systemctl is-active --quiet mosquitto; then
        error "Mosquitto не запущен."
        missing=1
    else
        info "Mosquitto: работает"
    fi

    if [[ ! -f /etc/jethub-setup/mqtt.json ]]; then
        error "MQTT-конфигурация не найдена."
        missing=1

    elif ! python3 -c '
import json
import os
import stat

directory = "/etc/jethub-setup"
path = directory + "/mqtt.json"

dir_stat = os.stat(directory)
file_stat = os.stat(path)

assert dir_stat.st_uid == 0 and dir_stat.st_gid == 0
assert stat.S_IMODE(dir_stat.st_mode) == 0o700

assert file_stat.st_uid == 0 and file_stat.st_gid == 0
assert stat.S_IMODE(file_stat.st_mode) == 0o600

with open(path) as f:
    d = json.load(f)

assert isinstance(d.get("username"), str) and d["username"]
assert isinstance(d.get("password"), str) and d["password"]
'; then
        error "MQTT-конфигурация некорректна или имеет небезопасные права."
        missing=1
    else
        info "MQTT-конфигурация: корректна"
    fi

    if [[ -e "$NODE_RED_DIR" ]]; then
        error "Каталог $NODE_RED_DIR уже существует."
        warn "Автоматическая установка поверх существующих данных запрещена."
        missing=1
    fi

    if docker inspect node-red >/dev/null 2>&1; then
        error "Контейнер node-red уже существует."
        missing=1
    fi

    if (( missing != 0 )); then
        error "Предварительная проверка не пройдена."
        return 1
    fi

    info "Предварительная проверка пройдена."
    return 0
}

node_red_detect() {
    if ! command -v docker >/dev/null 2>&1; then
        NODE_RED_STATUS="docker_missing"
    elif ! docker compose version >/dev/null 2>&1; then
        NODE_RED_STATUS="compose_missing"
    elif [[ ! -f "$NODE_RED_COMPOSE" ]]; then
        NODE_RED_STATUS="not_installed"
    elif ! docker inspect node-red >/dev/null 2>&1; then
        NODE_RED_STATUS="not_running"
    else
        local state
        state="$(docker inspect node-red \
            --format '{{.State.Status}}' 2>/dev/null || true)"

        case "$state" in
            running) NODE_RED_STATUS="running" ;;
            *)       NODE_RED_STATUS="stopped" ;;
        esac
    fi
}

node_red_status() {
    node_red_detect

    echo
    echo "========== NODE-RED =========="

    case "$NODE_RED_STATUS" in
        docker_missing)
            warn "Docker не установлен."
            ;;
        compose_missing)
            warn "Docker Compose недоступен."
            ;;
        not_installed)
            info "Node-RED ещё не установлен."
            ;;
        not_running)
            warn "Конфигурация найдена, контейнер не создан."
            ;;
        stopped)
            warn "Контейнер Node-RED остановлен."
            ;;
        running)
            info "Контейнер Node-RED работает."
            docker inspect node-red --format \
                'Состояние: {{.State.Status}}
Запущен: {{.State.StartedAt}}
Перезапуски: {{.RestartCount}}'
            ;;
    esac

    if [[ -f "$NODE_RED_COMPOSE" ]]; then
        echo "Compose: $NODE_RED_COMPOSE"
    fi

    if [[ -d "$NODE_RED_DATA" ]]; then
        echo "Данные:  $NODE_RED_DATA"
    fi

    echo "=============================="
    echo
}

node_red_backup() {
    if [[ ! -d "$NODE_RED_DIR" ]]; then
        warn "Каталог Node-RED отсутствует. Резервная копия не создана."
        return 0
    fi

    mkdir -p "$NODE_RED_BACKUP"

    local archive
    archive="$NODE_RED_BACKUP/node-red-$(date +%Y%m%d-%H%M%S).tar.gz"

    info "Создание резервной копии Node-RED..."

    tar -czf "$archive" \
        --exclude='./backup' \
        -C "$NODE_RED_DIR" .

    chmod 600 "$archive"

    info "Резервная копия создана: $archive"
}

node_red_start() {
    if [[ ! -f "$NODE_RED_COMPOSE" ]]; then
        warn "Compose-файл не найден. Node-RED ещё не установлен."
        return 0
    fi

    info "Запуск Node-RED..."
    docker compose -f "$NODE_RED_COMPOSE" up -d
}

node_red_stop() {
    if [[ ! -f "$NODE_RED_COMPOSE" ]]; then
        warn "Compose-файл не найден. Node-RED ещё не установлен."
        return 0
    fi

    if ! confirm_action "Остановить Node-RED?"; then
        return 0
    fi

    docker compose -f "$NODE_RED_COMPOSE" stop
}

node_red_restart() {
    if [[ ! -f "$NODE_RED_COMPOSE" ]]; then
        warn "Compose-файл не найден. Node-RED ещё не установлен."
        return 0
    fi

    if ! confirm_action "Перезапустить Node-RED?"; then
        return 0
    fi

    docker compose -f "$NODE_RED_COMPOSE" restart
}

node_red_logs() {
    if ! docker inspect node-red >/dev/null 2>&1; then
        warn "Контейнер Node-RED не найден."
        return 0
    fi

    docker logs --tail 80 node-red 2>&1
}


node_red_install() {
    echo
    echo "========== УСТАНОВКА NODE-RED =========="

    if ! docker_install; then
        error "Подготовка Docker не выполнена. Установка Node-RED отменена."
        return 1
    fi

    if ! node_red_install_check; then
        warn "Установка Node-RED отменена: исправь предварительные проверки."
        return 0
    fi

    if ! confirm_action "Установить Node-RED?"; then
        return 0
    fi

    if ! node_red_create_config; then
        error "Не удалось создать конфигурацию."
        return 1
    fi

    if ! node_red_create_admin_auth; then
        rm -rf -- "$NODE_RED_DIR"
        error "Не удалось настроить администратора. Конфигурация удалена."
        return 1
    fi

    if ! docker compose -f "$NODE_RED_COMPOSE" config -q; then
        unset NODE_RED_ADMIN_PASSWORD
        rm -rf -- "$NODE_RED_DIR"
        error "Конфигурация Docker Compose некорректна. Каталог установки удалён."
        return 1
    fi

    if ! docker compose -f "$NODE_RED_COMPOSE" up -d; then
        unset NODE_RED_ADMIN_PASSWORD
        if ! docker inspect node-red >/dev/null 2>&1; then
            rm -rf -- "$NODE_RED_DIR"
        fi
        error "Не удалось запустить Node-RED."
        return 1
    fi

    info "Установка последних версий Modbus и KNX Ultimate..."

    if ! docker exec --user 1000:1000 node-red \
        npm install --prefix /data --save-exact \
        node-red-contrib-modbus@latest \
        node-red-contrib-knx-ultimate@latest; then
        unset NODE_RED_ADMIN_PASSWORD
        error "Не удалось установить Node-RED пакеты."
        warn "Контейнер и данные оставлены для диагностики."
        return 1
    fi

    if ! docker compose -f "$NODE_RED_COMPOSE" restart; then
        unset NODE_RED_ADMIN_PASSWORD
        error "Не удалось перезапустить Node-RED после установки пакетов."
        return 1
    fi

    local node_red_port
    node_red_port="$(sed -n 's/^NODE_RED_PORT=//p' "$NODE_RED_DIR/.env")"

    if ! printf '%s\n' "$NODE_RED_ADMIN_PASSWORD" |
        NODE_RED_PORT="$node_red_port" \
        python3 "$NODE_RED_PROJECT_DIR/services/node_red_install.py"; then
        unset NODE_RED_ADMIN_PASSWORD
        error "Первоначальная настройка Node-RED не завершена."
        warn "Контейнер и данные оставлены для диагностики."
        return 1
    fi

    unset NODE_RED_ADMIN_PASSWORD

    info "Установка Node-RED завершена."
    node_red_status
    return 0
}

node_red_menu() {
    local choice

    while true; do
        clear 2>/dev/null || true
        echo "=========================================="
        echo "          NODE-RED MANAGEMENT"
        echo "=========================================="

        node_red_status

        cat <<'MENU'
  1. Статус Node-RED
  2. Запуск
  3. Остановка
  4. Перезапуск
  5. Резервная копия
  6. Просмотр журнала

  0. Назад

MENU

        read -r -p "Выбери пункт: " choice

        case "$choice" in
            1) node_red_status; pause_menu ;;
            2) node_red_start; pause_menu ;;
            3) node_red_stop; pause_menu ;;
            4) node_red_restart; pause_menu ;;
            5) node_red_backup; pause_menu ;;
            6) node_red_logs; pause_menu ;;
            0) return 0 ;;
            *) warn "Неизвестный пункт меню."; pause_menu ;;
        esac
    done
}
