#!/usr/bin/env bash

MOSQUITTO_CONFIG="/etc/mosquitto/mosquitto.conf"
MOSQUITTO_JETHUB_CONFIG="/etc/mosquitto/conf.d/jethub.conf"
MOSQUITTO_PASSWD="/etc/mosquitto/passwd"
MQTT_CONFIG="/etc/jethub-setup/mqtt.json"

mosquitto_status() {
    echo
    echo "========== СТАТУС MOSQUITTO =========="

    if command -v mosquitto >/dev/null 2>&1; then
        info "Mosquitto: $(mosquitto -h 2>&1 | head -1)"
    else
        error "Mosquitto не установлен."
    fi

    if command -v mosquitto_passwd >/dev/null 2>&1; then
        info "mosquitto_passwd: доступен"
    else
        error "mosquitto_passwd: не найден"
    fi

    if systemctl is-enabled --quiet mosquitto 2>/dev/null; then
        info "Автозапуск: включён"
    else
        warn "Автозапуск: выключен"
    fi

    if systemctl is-active --quiet mosquitto; then
        info "Служба: работает"
    else
        error "Служба: не работает"
    fi

    if [[ -f "$MQTT_CONFIG" ]]; then
        python3 - "$MQTT_CONFIG" <<'PY'
import json
import sys

try:
    with open(sys.argv[1]) as f:
        data = json.load(f)

    username = data.get("username")
    password = data.get("password")

    print(f"MQTT JSON: пользователь={username or 'не задан'}")
    print(f"MQTT JSON: пароль={'задан' if password else 'не задан'}")
except Exception as exc:
    print(f"MQTT JSON: ошибка чтения ({exc})")
PY
    else
        warn "MQTT JSON: файл отсутствует"
    fi

    if [[ -f "$MOSQUITTO_PASSWD" ]]; then
        local users
        users="$(cut -d: -f1 "$MOSQUITTO_PASSWD")"
        info "Пользователи Mosquitto: ${users//$'\n'/, }"
    else
        warn "Файл паролей Mosquitto отсутствует"
    fi

    if [[ -f "$MOSQUITTO_JETHUB_CONFIG" ]]; then
        info "Конфигурация JetHub: найдена"

        echo
        echo "--- Настройки JetHub ---"
        grep -E '^[[:space:]]*(per_listener_settings|listener|allow_anonymous|password_file)' \
            "$MOSQUITTO_JETHUB_CONFIG" || true
    else
        warn "Конфигурация JetHub не найдена"
    fi

    echo
    echo "--- MQTT listeners ---"
    if command -v ss >/dev/null 2>&1; then
        ss -lntp 2>/dev/null | grep ':1883' || warn "Порт 1883 не прослушивается"
    fi

    echo
    echo "--- Docker network ---"
    if command -v docker >/dev/null 2>&1; then
        docker network inspect node-red_default \
            --format 'Gateway: {{range .IPAM.Config}}{{.Gateway}}{{end}}' \
            2>/dev/null || warn "Сеть node-red_default не найдена"
    else
        warn "Docker не установлен"
    fi

    echo
    echo "--- Зависимость systemd ---"
    if [[ -f /etc/systemd/system/mosquitto.service.d/node-red-compose.conf ]]; then
        cat /etc/systemd/system/mosquitto.service.d/node-red-compose.conf
    else
        warn "Drop-in node-red-compose.conf отсутствует"
    fi
}

mosquitto_check_config() {
    echo
    echo "========== ПРОВЕРКА КОНФИГУРАЦИИ MOSQUITTO =========="

    local failed=0

    for file in "$MOSQUITTO_CONFIG" "$MOSQUITTO_JETHUB_CONFIG"; do
        if [[ -f "$file" ]]; then
            info "Найден: $file"
        else
            error "Отсутствует: $file"
            failed=1
        fi
    done

    if [[ -f "$MQTT_CONFIG" && -f "$MOSQUITTO_PASSWD" ]]; then
        if python3 - "$MQTT_CONFIG" "$MOSQUITTO_PASSWD" <<'PY'
import json
import sys

import os
import stat

config_path, passwd_path = sys.argv[1:3]
directory = os.path.dirname(config_path)

dir_stat = os.stat(directory)
file_stat = os.stat(config_path)

if (dir_stat.st_uid, dir_stat.st_gid, stat.S_IMODE(dir_stat.st_mode)) != (0, 0, 0o700):
    raise SystemExit("Небезопасные права каталога MQTT-конфигурации")

if (file_stat.st_uid, file_stat.st_gid, stat.S_IMODE(file_stat.st_mode)) != (0, 0, 0o600):
    raise SystemExit("Небезопасные права mqtt.json")

with open(config_path) as f:
    data = json.load(f)

username = data.get("username")
password = data.get("password")

if not isinstance(username, str) or not username:
    raise SystemExit("Некорректный MQTT username")

if not isinstance(password, str) or not password:
    raise SystemExit("MQTT password отсутствует")

with open(passwd_path) as f:
    users = [line.split(":", 1)[0] for line in f if ":" in line]

if username not in users:
    raise SystemExit("Пользователь из mqtt.json отсутствует в Mosquitto passwd")

print("MQTT JSON: корректен, права доступа безопасны")
print("MQTT username: присутствует в Mosquitto passwd")
print("Совпадение паролей: отдельно не проверялось")
PY
        then
            :
        else
            error "Проверка MQTT credentials не пройдена"
            failed=1
        fi
    else
        error "Отсутствует mqtt.json или Mosquitto passwd"
        failed=1
    fi

    if systemctl is-active --quiet mosquitto; then
        info "Mosquitto active"
    else
        error "Mosquitto не active"
        failed=1
    fi

    if (( failed == 0 )); then
        info "Базовая проверка завершена успешно."
        return 0
    fi

    error "Обнаружены проблемы конфигурации."
    return 1
}

mosquitto_install_packages() {
    echo
    echo "========== УСТАНОВКА MOSQUITTO =========="

    local missing=0
    local package

    for package in mosquitto mosquitto-clients; do
        if dpkg-query -W -f='${Status}' "$package" 2>/dev/null |
            grep -q 'install ok installed'; then
            info "$package: уже установлен"
        else
            warn "$package: требуется установка"
            missing=1
        fi
    done

    if (( missing != 0 )); then
        if ! confirm_action "Установить необходимые пакеты Mosquitto?"; then
            info "Установка отменена."
            return 0
        fi

        require_command apt-get || return 1

        if ! apt-get update; then
            error "Не удалось обновить список пакетов."
            return 1
        fi

        if ! apt-get install -y mosquitto mosquitto-clients; then
            error "Не удалось установить пакеты Mosquitto."
            return 1
        fi
    else
        info "Все необходимые пакеты уже установлены."
    fi

    if ! systemctl enable mosquitto; then
        error "Не удалось включить автозапуск Mosquitto."
        return 1
    fi

    if ! systemctl is-active --quiet mosquitto; then
        if ! systemctl start mosquitto; then
            error "Не удалось запустить Mosquitto."
            return 1
        fi
    fi

    info "Пакеты установлены, служба включена и работает."
    return 0
}

mosquitto_apply_config() {
    echo
    echo "========== НАСТРОЙКА MOSQUITTO ДЛЯ JETHUB =========="

    local network_gateway
    local backup_dir
    local work_dir
    local config_changed=0
    local had_jethub=0
    local had_dropin=0

    local dropin_dir="/etc/systemd/system/mosquitto.service.d"
    local dropin_file="$dropin_dir/node-red-compose.conf"
    local compose_unit="/etc/systemd/system/node-red-compose.service"

    if [[ ! -f "$MOSQUITTO_CONFIG" ]] ||
       ! grep -Eq '^[[:space:]]*include_dir[[:space:]]+/etc/mosquitto/conf.d[[:space:]]*$' "$MOSQUITTO_CONFIG"; then
        error "Основная конфигурация не подключает /etc/mosquitto/conf.d."
        return 1
    fi

    if ! command -v docker >/dev/null 2>&1; then
        error "Docker не установлен."
        return 1
    fi

    network_gateway="$(
        docker network inspect node-red_default \
            --format '{{range .IPAM.Config}}{{.Gateway}}{{end}}' 2>/dev/null
    )" || {
        error "Docker-сеть node-red_default не найдена."
        return 1
    }

    if [[ "$network_gateway" != "172.18.0.1" ]]; then
        error "Неожиданный gateway Docker-сети: $network_gateway"
        warn "Ожидается 172.18.0.1. Конфигурация не изменена."
        return 1
    fi

    if [[ ! -f "$compose_unit" ]]; then
        error "Не найден $compose_unit"
        return 1
    fi

    if ! systemctl is-enabled --quiet node-red-compose.service; then
        error "node-red-compose.service не включён в автозагрузку."
        return 1
    fi

    if ! systemctl is-active --quiet node-red-compose.service; then
        error "node-red-compose.service не активен."
        return 1
    fi

    work_dir="$(mktemp -d)" || return 1

    cat > "$work_dir/jethub.conf" <<'EOF'
per_listener_settings false

listener 1883 127.0.0.1

allow_anonymous false
password_file /etc/mosquitto/passwd

# Dedicated listener for Node-RED Docker network
listener 1883 172.18.0.1
EOF

    cat > "$work_dir/node-red-compose.conf" <<'EOF'
[Unit]
Requires=node-red-compose.service
After=node-red-compose.service
EOF

    if [[ -f "$MOSQUITTO_JETHUB_CONFIG" ]] &&
       cmp -s "$work_dir/jethub.conf" "$MOSQUITTO_JETHUB_CONFIG"; then
        info "Конфигурация JetHub уже актуальна."
    else
        config_changed=1
        echo
        echo "--- Изменения jethub.conf ---"
        diff -u "$MOSQUITTO_JETHUB_CONFIG" "$work_dir/jethub.conf" || true
    fi

    if [[ -f "$dropin_file" ]] &&
       cmp -s "$work_dir/node-red-compose.conf" "$dropin_file"; then
        info "Systemd drop-in уже актуален."
    else
        config_changed=1
        echo
        echo "--- Изменения systemd drop-in ---"
        diff -u "$dropin_file" "$work_dir/node-red-compose.conf" || true
    fi

    if (( config_changed == 0 )); then
        info "Конфигурация уже соответствует схеме JetHub."
        rm -rf "$work_dir"
        return 0
    fi

    echo
    warn "Будут изменены настройки Mosquitto и его systemd-зависимость."
    warn "Служба Mosquitto будет перезапущена."

    if ! confirm_action "Применить показанные изменения?"; then
        info "Изменения отменены."
        rm -rf "$work_dir"
        return 0
    fi

    backup_dir="/etc/jethub-setup/backup/mosquitto-$(date '+%Y%m%d-%H%M%S')"
    mkdir -p "$backup_dir" || {
        rm -rf "$work_dir"
        return 1
    }
    chmod 700 "$backup_dir"

    if [[ -f "$MOSQUITTO_JETHUB_CONFIG" ]]; then
        cp -a "$MOSQUITTO_JETHUB_CONFIG" "$backup_dir/jethub.conf"
        had_jethub=1
    fi

    if [[ -f "$dropin_file" ]]; then
        cp -a "$dropin_file" "$backup_dir/node-red-compose.conf"
        had_dropin=1
    fi

    mkdir -p "$dropin_dir"

    if ! install -o root -g root -m 0644 \
        "$work_dir/jethub.conf" "$MOSQUITTO_JETHUB_CONFIG" ||
       ! install -o root -g root -m 0644 \
        "$work_dir/node-red-compose.conf" "$dropin_file"; then
        error "Не удалось записать конфигурацию."
        rm -rf "$work_dir"
        return 1
    fi

    systemctl daemon-reload

    if systemctl restart mosquitto &&
       systemctl is-active --quiet mosquitto; then
        info "Конфигурация применена, Mosquitto работает."
        info "Резервная копия: $backup_dir"
        rm -rf "$work_dir"
        return 0
    fi

    error "Mosquitto не запустился после изменения конфигурации."
    warn "Восстанавливаем предыдущие файлы."

    if (( had_jethub == 1 )); then
        cp -a "$backup_dir/jethub.conf" "$MOSQUITTO_JETHUB_CONFIG"
    else
        rm -f "$MOSQUITTO_JETHUB_CONFIG"
    fi

    if (( had_dropin == 1 )); then
        cp -a "$backup_dir/node-red-compose.conf" "$dropin_file"
    else
        rm -f "$dropin_file"
    fi

    systemctl daemon-reload

    if systemctl restart mosquitto &&
       systemctl is-active --quiet mosquitto; then
        warn "Предыдущая конфигурация восстановлена."
    else
        error "Не удалось восстановить работоспособность Mosquitto."
        error "Проверь журнал: journalctl -u mosquitto -n 80"
    fi

    warn "Резервная копия: $backup_dir"
    rm -rf "$work_dir"
    return 1
}

mosquitto_menu() {
    local choice

    while true; do
        clear 2>/dev/null || true

        echo "=========================================="
        echo "        MOSQUITTO MANAGEMENT"
        echo "=========================================="

        cat <<'MENU'
  1. Статус Mosquitto
  2. Проверка конфигурации
  3. Установка пакетов и включение службы
  4. Настройка конфигурации JetHub

  0. Назад

MENU

        read -r -p "Выбери пункт: " choice

        case "$choice" in
            1) mosquitto_status; pause_menu ;;
            2) mosquitto_check_config || true; pause_menu ;;
            3) mosquitto_install_packages; pause_menu ;;
            4) mosquitto_apply_config || true; pause_menu ;;
            0) return 0 ;;
            *) warn "Неизвестный пункт меню."; pause_menu ;;
        esac
    done
}
