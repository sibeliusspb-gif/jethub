#!/usr/bin/env bash

ONEWIRE_PROJECT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
ONEWIRE_SERVICE="jethub-1wire-mqtt.service"
ONEWIRE_PATH="/sys/bus/w1/devices"
ONEWIRE_SCRIPT="$ONEWIRE_PROJECT_DIR/services/onewire_mqtt.py"
ONEWIRE_UNIT_SOURCE="$ONEWIRE_PROJECT_DIR/systemd/jethub-1wire-mqtt.service"
ONEWIRE_UNIT_TARGET="/etc/systemd/system/jethub-1wire-mqtt.service"
ONEWIRE_CONFIG="/etc/jethub-setup/onewire.json"

onewire_ensure_config() {
    mkdir -p /etc/jethub-setup

    if [[ ! -f "$ONEWIRE_CONFIG" ]]; then
        cat > "$ONEWIRE_CONFIG" <<'EOF'
{
  "poll_interval": 5,
  "temperature_delta": 0.1,
  "heartbeat_interval": 60,
  "sensor_timeout": 30
}
EOF
        chmod 600 "$ONEWIRE_CONFIG"
        echo "Создана конфигурация 1-Wire."
    fi
}

onewire_check_config() {
    echo
    echo "========== ПРОВЕРКА 1-Wire =========="

    if [[ -f "$ONEWIRE_SCRIPT" ]]; then
        info "Python-сервис: найден"
    else
        error "Python-сервис не найден: $ONEWIRE_SCRIPT"
        return 1
    fi

    if [[ -f "$ONEWIRE_UNIT_SOURCE" ]]; then
        info "Systemd-шаблон: найден"
    else
        error "Systemd-шаблон не найден: $ONEWIRE_UNIT_SOURCE"
        return 1
    fi

    if python3 -c 'import paho.mqtt.client' >/dev/null 2>&1; then
        info "Python paho-mqtt: доступен"
    else
        error "Python paho-mqtt: не установлен"
        return 1
    fi

    if [[ -f /etc/jethub-setup/mqtt.json ]]; then
        info "Конфигурация MQTT: найдена"
    else
        error "Конфигурация MQTT отсутствует."
        return 1
    fi

    return 0
}

onewire_install() {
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

    if ! onewire_check_config; then
        error "Установка отменена: сначала исправь ошибки проверки."
        return 0
    fi

    if [[ -e "$ONEWIRE_UNIT_TARGET" ]]; then
        info "Systemd unit уже существует. Перезаписывать его не будем."
    else
        if ! confirm_action "Установить systemd unit 1-Wire MQTT?"; then
            return 0
        fi

        local unit_tmp
        unit_tmp="$(mktemp)" || return 1

        if ! python3 -c '
from pathlib import Path
import sys

source, target, project_dir = sys.argv[1:]
content = Path(source).read_text()
content = content.replace("@ONEWIRE_PROJECT_DIR@", project_dir)

if "@ONEWIRE_PROJECT_DIR@" in content:
    raise SystemExit("Не удалось подставить путь проекта")

Path(target).write_text(content)
' "$ONEWIRE_UNIT_SOURCE" "$unit_tmp" "$ONEWIRE_PROJECT_DIR"; then
            rm -f "$unit_tmp"
            error "Не удалось подготовить systemd unit."
            return 1
        fi

        if ! install -o root -g root -m 644 \
            "$unit_tmp" "$ONEWIRE_UNIT_TARGET"; then
            rm -f "$unit_tmp"
            error "Не удалось установить systemd unit."
            return 1
        fi

        rm -f "$unit_tmp"

        if ! systemctl daemon-reload; then
            error "Не удалось обновить конфигурацию systemd."
            return 1
        fi

        info "Systemd unit установлен."
    fi

    if ! systemctl is-enabled --quiet "$ONEWIRE_SERVICE"; then
        if confirm_action "Включить автозапуск 1-Wire MQTT?"; then
            systemctl enable "$ONEWIRE_SERVICE" || return 1
        fi
    else
        info "Автозапуск уже включён."
    fi

    if systemctl is-active --quiet "$ONEWIRE_SERVICE"; then
        info "1-Wire MQTT уже работает."
    elif confirm_action "Запустить 1-Wire MQTT сейчас?"; then
        systemctl start "$ONEWIRE_SERVICE" || return 1
    fi

    systemctl --no-pager --full status "$ONEWIRE_SERVICE" || true
}

onewire_start() {
    if [[ ! -f "$ONEWIRE_UNIT_TARGET" ]]; then
        warn "Служба 1-Wire MQTT не установлена. Сначала используй пункт 3."
        return 0
    fi

    if systemctl is-active --quiet "$ONEWIRE_SERVICE"; then
        info "1-Wire MQTT уже работает."
        return 0
    fi

    if confirm_action "Запустить 1-Wire MQTT?"; then
        systemctl start "$ONEWIRE_SERVICE" || return 1
    fi
}

onewire_stop() {
    if [[ ! -f "$ONEWIRE_UNIT_TARGET" ]]; then
        warn "Служба 1-Wire MQTT не установлена."
        return 0
    fi

    if ! systemctl is-active --quiet "$ONEWIRE_SERVICE"; then
        info "1-Wire MQTT уже остановлена."
        return 0
    fi

    if confirm_action "Остановить 1-Wire MQTT?"; then
        systemctl stop "$ONEWIRE_SERVICE" || return 1
    fi
}

onewire_restart() {
    if [[ ! -f "$ONEWIRE_UNIT_TARGET" ]]; then
        warn "Служба 1-Wire MQTT не установлена."
        return 0
    fi

    if confirm_action "Перезапустить 1-Wire MQTT?"; then
        systemctl restart "$ONEWIRE_SERVICE" || return 1
    fi
}

onewire_logs() {
    journalctl -u "$ONEWIRE_SERVICE" -n 50 --no-pager
}

onewire_show_status() {
    echo
    echo "===== 1-Wire SERVICE ====="

    if systemctl is-active --quiet "$ONEWIRE_SERVICE"; then
        echo "Служба: работает"
    else
        echo "Служба: не запущена"
    fi

    echo
    echo "===== DS18B20 SENSORS ====="

    python3 - "$ONEWIRE_PATH" <<'PY'
import sys
from pathlib import Path

root = Path(sys.argv[1])
sensors = sorted(root.glob("28-*")) if root.exists() else []

if not sensors:
    print("Датчики не обнаружены.")
else:
    for sensor in sensors:
        slave = sensor / "w1_slave"
        try:
            lines = slave.read_text().splitlines()
            if len(lines) >= 2 and lines[0].strip().endswith("YES"):
                raw = int(lines[1].split("t=", 1)[1])
                print(f"{sensor.name}: {raw / 1000:.3f} °C")
            else:
                print(f"{sensor.name}: ошибка CRC или чтения")
        except Exception as exc:
            print(f"{sensor.name}: ошибка — {exc}")
PY

    echo
    echo "===== CONFIGURATION ====="

    if [[ -f "$ONEWIRE_CONFIG" ]]; then
        python3 -m json.tool "$ONEWIRE_CONFIG" || true
    else
        echo "Файл конфигурации отсутствует."
    fi

    echo
    echo "===== RECENT LOG ====="

    if [[ -f "$ONEWIRE_UNIT_TARGET" ]]; then
        journalctl -u "$ONEWIRE_SERVICE" -n 10 --no-pager
    else
        echo "Служба ещё не установлена."
    fi
}

onewire_edit_config() {
    onewire_ensure_config

    local poll delta heartbeat timeout

    poll=$(python3 -c 'import json; print(json.load(open("'"$ONEWIRE_CONFIG"'")).get("poll_interval", 5))')
    delta=$(python3 -c 'import json; print(json.load(open("'"$ONEWIRE_CONFIG"'")).get("temperature_delta", 0.1))')
    heartbeat=$(python3 -c 'import json; print(json.load(open("'"$ONEWIRE_CONFIG"'")).get("heartbeat_interval", 60))')
    timeout=$(python3 -c 'import json; print(json.load(open("'"$ONEWIRE_CONFIG"'")).get("sensor_timeout", 30))')

    echo
    echo "Настройка 1-Wire. Enter — оставить текущее значение."
    echo

    read -r -p "Интервал опроса, сек [$poll]: " value
    poll=${value:-$poll}

    read -r -p "Порог изменения температуры, °C [$delta]: " value
    delta=${value:-$delta}

    read -r -p "Heartbeat, сек [$heartbeat]: " value
    heartbeat=${value:-$heartbeat}

    read -r -p "Таймаут датчика, сек [$timeout]: " value
    timeout=${value:-$timeout}

    if ! python3 - "$ONEWIRE_CONFIG" "$poll" "$delta" "$heartbeat" "$timeout" <<'PY'
import json
import os
import sys
from pathlib import Path

path = Path(sys.argv[1])

try:
    poll = float(sys.argv[2])
    delta = float(sys.argv[3])
    heartbeat = float(sys.argv[4])
    timeout = float(sys.argv[5])
except ValueError:
    print("Ошибка: все значения должны быть числами.")
    sys.exit(1)

limits = {
    "poll_interval": (1, 3600, poll),
    "temperature_delta": (0.001, 10, delta),
    "heartbeat_interval": (10, 86400, heartbeat),
    "sensor_timeout": (5, 3600, timeout),
}

for name, (minimum, maximum, value) in limits.items():
    if not minimum <= value <= maximum:
        print(f"Ошибка: {name} должен быть в диапазоне {minimum}..{maximum}.")
        sys.exit(1)

if timeout < poll:
    print("Ошибка: sensor_timeout не может быть меньше poll_interval.")
    sys.exit(1)

config = {
    "poll_interval": poll,
    "temperature_delta": delta,
    "heartbeat_interval": heartbeat,
    "sensor_timeout": timeout,
}

tmp = path.with_suffix(".json.tmp")
tmp.write_text(json.dumps(config, indent=2) + "\n")
os.chmod(tmp, 0o600)
os.replace(tmp, path)

print("Конфигурация сохранена.")
PY
    then
        echo "Настройки не изменены."
        return 0
    fi

    echo

    if [[ ! -f "$ONEWIRE_UNIT_TARGET" ]]; then
        warn "Служба 1-Wire MQTT ещё не установлена. Настройки сохранены."
        return 0
    fi

    if systemctl is-active --quiet "$ONEWIRE_SERVICE"; then
        echo "Перезапускаю службу 1-Wire..."
        if ! systemctl restart "$ONEWIRE_SERVICE"; then
            error "Не удалось перезапустить службу 1-Wire."
            return 0
        fi
        systemctl --no-pager --full status "$ONEWIRE_SERVICE" || true
    else
        info "Служба 1-Wire не запущена. Настройки сохранены."
    fi
}

onewire_menu() {
    onewire_ensure_config

    while true; do
        echo
        echo "=========================================="
        echo "          Управление 1-Wire"
        echo "=========================================="
        echo "  1. Состояние службы и датчиков"
        echo "  2. Проверка конфигурации"
        echo "  3. Установка службы"
        echo "  4. Запуск службы"
        echo "  5. Остановка службы"
        echo "  6. Перезапуск службы"
        echo "  7. Последние записи журнала"
        echo "  8. Настройки 1-Wire"
        echo
        echo "  0. Назад"
        echo

        read -r -p "Выбери пункт: " choice

        case "$choice" in
            1) onewire_show_status ;;
            2) onewire_check_config || true ;;
            3) onewire_install ;;
            4) onewire_start ;;
            5) onewire_stop ;;
            6) onewire_restart ;;
            7) onewire_logs ;;
            8) onewire_edit_config ;;
            0) return 0 ;;
            *) warn "Неизвестный пункт меню." ;;
        esac

        echo
        read -r -p "Нажми Enter для продолжения..." _
    done
}
