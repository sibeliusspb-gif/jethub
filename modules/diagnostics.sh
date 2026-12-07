#!/usr/bin/env bash

diagnostics_show() {
    echo
    echo "========== ДИАГНОСТИКА СИСТЕМЫ =========="

    echo
    echo "===== СИСТЕМА ====="
    echo "ОС:"
    cat /etc/os-release | grep -E '^(PRETTY_NAME|VERSION)=' || true
    echo
    echo "Ядро: $(uname -r)"
    echo "Архитектура: $(uname -m)"
    uptime
    echo "CPU: $(nproc) логических процессоров"
    echo "Load average: $(cat /proc/loadavg)"

    echo
    echo "===== ПАМЯТЬ ====="
    free -h

    echo
    echo "===== ДИСКИ И ФАЙЛОВЫЕ СИСТЕМЫ ====="
    lsblk -o NAME,SIZE,FSTYPE,TYPE,MOUNTPOINTS || true
    echo
    df -hT -x tmpfs -x devtmpfs

    echo
    echo "===== СЛУЖБЫ ====="
    local unit
    for unit in \
        mosquitto.service \
        docker.service \
        jethub-gpio-mqtt.service \
        jethub-1wire-mqtt.service \
        knxd.service \
        knxd.socket \
        knxd-net.socket
    do
        printf '%-32s' "$unit"
        systemctl is-active "$unit" 2>/dev/null || true
    done

    echo
    echo "===== NODE-RED CONTAINER ====="
    if command -v docker >/dev/null 2>&1; then
        docker ps -a --filter name=node-red \
            --format 'table {{.Names}}\t{{.Status}}' || true
    else
        echo "Docker не установлен."
    fi

    echo
    echo "===== СЕТЬ ====="
    if command -v ip >/dev/null 2>&1; then
        ip -brief address || true
        echo
        ip route || true
    else
        echo "Команда ip не найдена."
    fi

    echo
    echo "===== ОШИБКИ SYSTEMD JOURNAL ====="
    journalctl -b -p err -n 20 --no-pager || true

    echo
    echo "========== КОНЕЦ ДИАГНОСТИКИ =========="
    echo
}
