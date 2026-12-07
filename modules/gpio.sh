#!/usr/bin/env bash

GPIO_PROJECT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
GPIO_SERVICE="jethub-gpio-mqtt.service"
GPIO_SCRIPT="$GPIO_PROJECT_DIR/services/gpio_mqtt.py"
GPIO_UNIT_SOURCE="$GPIO_PROJECT_DIR/systemd/jethub-gpio-mqtt.service"
GPIO_UNIT_TARGET="/etc/systemd/system/jethub-gpio-mqtt.service"

gpio_check_config() {
    local failed=0

    echo
    echo "========== ПРОВЕРКА GPIO → MQTT =========="

    for gpio in 558 557 556 555 542 541 540; do
        if [[ -r "/sys/class/gpio/gpio${gpio}/value" ]]; then
            info "GPIO${gpio}: доступен"
        else
            error "GPIO${gpio}: файл отсутствует или недоступен"
            failed=1
        fi
    done

    if python3 -c 'import paho.mqtt.client' >/dev/null 2>&1; then
        info "Python paho-mqtt: доступен"
    else
        error "Python paho-mqtt: не установлен"
        failed=1
    fi

    if [[ -f /etc/jethub-setup/mqtt.json ]] &&
       python3 -c '
import json, os, stat
d = "/etc/jethub-setup"
p = d + "/mqtt.json"
ds, fs = os.stat(d), os.stat(p)
assert ds.st_uid == 0 and ds.st_gid == 0
assert stat.S_IMODE(ds.st_mode) == 0o700
assert fs.st_uid == 0 and fs.st_gid == 0
assert stat.S_IMODE(fs.st_mode) == 0o600
with open(p) as f:
    data = json.load(f)
assert isinstance(data.get("username"), str) and data["username"]
assert isinstance(data.get("password"), str) and data["password"]
' >/dev/null 2>&1; then
        info "MQTT credentials: корректны, права безопасны"
    else
        error "MQTT credentials отсутствуют, некорректны или имеют небезопасные права"
        failed=1
    fi

    if systemctl is-active --quiet mosquitto; then
        info "Mosquitto: работает"
    else
        error "Mosquitto: не запущен"
        failed=1
    fi

    if [[ -f "$GPIO_SCRIPT" ]]; then
        info "Python service script: найден"
    else
        error "Python service script: не найден"
        failed=1
    fi

    if [[ -f "$GPIO_UNIT_TARGET" ]]; then
        info "Systemd unit: установлен"
    else
        warn "Systemd unit: не установлен"
    fi

    if (( failed == 0 )); then
        info "Проверка GPIO → MQTT пройдена."
        return 0
    fi

    error "Проверка GPIO → MQTT не пройдена."
    return 1
}

gpio_status() {
    echo
    echo "========== GPIO MQTT SERVICE =========="

    systemctl show "$GPIO_SERVICE" \
        -p LoadState -p ActiveState -p SubState -p UnitFileState \
        --no-pager 2>/dev/null || true

    echo
    echo "===== GPIO STATES ====="

    for entry in "1:558" "2:557" "3:556" "4:555" \
                 "R1:542" "R2:541" "R3:540"; do
        local name="${entry%%:*}"
        local gpio="${entry##*:}"
        local path="/sys/class/gpio/gpio${gpio}/value"

        if [[ -r "$path" ]]; then
            printf '%-4s GPIO%-3s = %s\n' "$name" "$gpio" "$(cat "$path")"
        else
            printf '%-4s GPIO%-3s = недоступен\n' "$name" "$gpio"
        fi
    done

    echo
    echo "===== PYTHON MQTT ====="
    python3 -c 'import importlib.metadata; print("paho-mqtt:", importlib.metadata.version("paho-mqtt"))' 2>&1 || true

    echo
    echo "===== RECENT LOG ====="
    journalctl -u "$GPIO_SERVICE" -n 15 --no-pager
}

gpio_install() {
    if ! dpkg-query -W -f='${Status}' python3-paho-mqtt 2>/dev/null |
         grep -q '^install ok installed$'; then
        info "Установка зависимости Python paho-mqtt..."

        if ! apt-get update; then
            error "Не удалось обновить список пакетов."
            return 1
        fi

        if ! apt-get install -y python3-paho-mqtt; then
            error "Не удалось установить python3-paho-mqtt."
            return 1
        fi
    else
        info "Python paho-mqtt уже установлен."
    fi

    if ! gpio_check_config; then
        error "Установка отменена: сначала исправь ошибки проверки."
        return 0
    fi

    if [[ ! -f "$GPIO_UNIT_SOURCE" || ! -f "$GPIO_SCRIPT" ]]; then
        error "Файлы службы в проекте не найдены."
        return 1
    fi

    if [[ -e "$GPIO_UNIT_TARGET" ]]; then
        info "Systemd unit уже существует. Перезаписывать его не будем."
    else
        if ! confirm_action "Установить systemd unit GPIO MQTT?"; then
            return 0
        fi

        local unit_tmp
        unit_tmp="$(mktemp)" || return 1

        if ! python3 -c '
from pathlib import Path
import sys

source, target, project_dir = sys.argv[1:]
content = Path(source).read_text()
content = content.replace("@GPIO_PROJECT_DIR@", project_dir)

if "@GPIO_PROJECT_DIR@" in content:
    raise SystemExit("Не удалось подставить путь проекта")

Path(target).write_text(content)
' "$GPIO_UNIT_SOURCE" "$unit_tmp" "$GPIO_PROJECT_DIR"; then
            rm -f "$unit_tmp"
            error "Не удалось подготовить systemd unit."
            return 1
        fi

        if ! install -o root -g root -m 644 \
            "$unit_tmp" "$GPIO_UNIT_TARGET"; then
            rm -f "$unit_tmp"
            error "Не удалось установить systemd unit."
            return 1
        fi

        rm -f "$unit_tmp"
        systemctl daemon-reload
        info "Systemd unit установлен."
    fi

    if ! systemctl is-enabled --quiet "$GPIO_SERVICE"; then
        if confirm_action "Включить автозапуск GPIO MQTT?"; then
            systemctl enable "$GPIO_SERVICE" || return 1
        fi
    else
        info "Автозапуск уже включён."
    fi

    if systemctl is-active --quiet "$GPIO_SERVICE"; then
        info "GPIO MQTT уже работает. Перезапуск не требуется."
    elif confirm_action "Запустить GPIO MQTT сейчас?"; then
        systemctl start "$GPIO_SERVICE" || return 1
    fi

    systemctl --no-pager --full status "$GPIO_SERVICE" || true
}

gpio_start() {
    if [[ ! -f "$GPIO_UNIT_TARGET" ]]; then
        warn "Служба GPIO MQTT не установлена. Сначала используй пункт 3."
        return 0
    fi

    if systemctl is-active --quiet "$GPIO_SERVICE"; then
        info "GPIO MQTT уже работает."
        return 0
    fi

    if confirm_action "Запустить GPIO MQTT?"; then
        systemctl start "$GPIO_SERVICE"
    fi
}

gpio_stop() {
    if ! systemctl is-active --quiet "$GPIO_SERVICE"; then
        info "GPIO MQTT уже остановлен."
        return 0
    fi

    if confirm_action "Остановить GPIO MQTT?"; then
        systemctl stop "$GPIO_SERVICE"
    fi
}

gpio_restart() {
    if ! systemctl is-active --quiet "$GPIO_SERVICE"; then
        warn "Служба не запущена. Используй пункт запуска."
        return 0
    fi

    if confirm_action "Перезапустить GPIO MQTT?"; then
        systemctl restart "$GPIO_SERVICE"
    fi
}

gpio_logs() {
    journalctl -u "$GPIO_SERVICE" -n 80 --no-pager
}

gpio_menu() {
    local choice

    while true; do
        echo
        echo "=========================================="
        echo "          Управление GPIO → MQTT"
        echo "=========================================="
        echo "  1. Статус службы и GPIO"
        echo "  2. Проверка конфигурации"
        echo "  3. Установка службы"
        echo "  4. Запуск службы"
        echo "  5. Остановка службы"
        echo "  6. Перезапуск службы"
        echo "  7. Журнал службы"
        echo
        echo "  0. Назад"
        echo

        read -r -p "Выбери пункт: " choice

        case "$choice" in
            1) gpio_status ;;
            2) gpio_check_config || true ;;
            3) gpio_install ;;
            4) gpio_start ;;
            5) gpio_stop ;;
            6) gpio_restart ;;
            7) gpio_logs ;;
            0) return 0 ;;
            *) warn "Неизвестный пункт меню." ;;
        esac

        echo
        read -r -p "Нажми Enter для продолжения..." _
    done
}
