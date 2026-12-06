#!/usr/bin/env bash

# JetHub system update module

system_update_status() {
    echo
    echo "========== СОСТОЯНИЕ СИСТЕМЫ =========="

    echo
    echo "===== OS ====="
    grep -E '^(PRETTY_NAME|VERSION_CODENAME)=' /etc/os-release

    echo
    echo "===== KERNEL ====="
    uname -r

    echo
    echo "===== DPKG AUDIT ====="
    if dpkg --audit; then
        echo "Проблем незавершённой установки не обнаружено."
    fi

    echo
    echo "===== REBOOT REQUIRED ====="
    if [[ -f /var/run/reboot-required ]]; then
        warn "Система сообщает о необходимости перезагрузки."
        cat /var/run/reboot-required
    else
        info "Маркер необходимости перезагрузки отсутствует."
    fi

    echo
    echo "===== LAST APT OPERATIONS ====="
    tail -30 /var/log/apt/history.log 2>/dev/null || true
}

system_update_install() {
    require_command apt || return 1

    echo
    echo "========== ОБНОВЛЕНИЕ СИСТЕМЫ =========="
    echo
    warn "Не выключай питание JetHub во время обновления."
    echo

    if ! apt update || ! apt upgrade -y; then
        error "Во время обновления возникла ошибка."
        return 1
    fi

    info "Обновление системы завершено."
}

system_update_menu() {
    local choice

    while true; do
        echo
        echo "=========================================="
        echo "          ОБНОВЛЕНИЕ СИСТЕМЫ"
        echo "=========================================="
        echo
        echo "  1. Обновить систему (apt update && apt upgrade -y)"
        echo "  2. Состояние системы"
        echo
        echo "  0. Назад"
        echo

        read -r -p "Выбери пункт меню: " choice

        case "$choice" in
            1)
                system_update_install || true
                pause_menu
                ;;
            2)
                system_update_status || true
                pause_menu
                ;;
            0)
                return 0
                ;;
            *)
                warn "Неизвестный пункт меню."
                pause_menu
                ;;
        esac
    done
}
