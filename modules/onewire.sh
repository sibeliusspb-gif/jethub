#!/usr/bin/env bash

ONEWIRE_CONFIG="/etc/jethub-setup/onewire.json"
ONEWIRE_SERVICE="jethub-1wire-mqtt.service"
ONEWIRE_PATH="/sys/bus/w1/devices"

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
    journalctl -u "$ONEWIRE_SERVICE" -n 10 --no-pager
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
        return 1
    fi

    echo
    echo "Перезапускаю службу 1-Wire..."
    systemctl restart "$ONEWIRE_SERVICE"
    systemctl --no-pager --full status "$ONEWIRE_SERVICE"
}

onewire_menu() {
    onewire_ensure_config

    while true; do
        echo
        echo "=========================================="
        echo "          Управление 1-Wire"
        echo "=========================================="
        echo "  1. Состояние службы и датчиков"
        echo "  2. Настройки 1-Wire"
        echo "  3. Последние записи журнала"
        echo
        echo "  0. Назад"
        echo

        read -r -p "Выбери пункт: " choice

        case "$choice" in
            1)
                onewire_show_status
                ;;
            2)
                onewire_edit_config
                ;;
            3)
                journalctl -u "$ONEWIRE_SERVICE" -n 50 --no-pager
                ;;
            0)
                return
                ;;
            *)
                echo "Неизвестный пункт меню."
                ;;
        esac

        echo
        read -r -p "Нажми Enter для продолжения..." _
    done
}
