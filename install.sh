#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

source "$SCRIPT_DIR/modules/common.sh"
source "$SCRIPT_DIR/modules/detect.sh"
source "$SCRIPT_DIR/modules/onewire.sh"

handle_error() {
    local exit_code=$?
    error "Ошибка выполнения. Код: $exit_code, строка: ${BASH_LINENO[0]:-unknown}"
    exit "$exit_code"
}

trap handle_error ERR

show_header() {
    clear 2>/dev/null || true
    echo "=========================================="
    echo "       JetHome Setup"
    echo "       Версия $PROJECT_VERSION"
    echo "=========================================="
    echo
}

show_menu() {
    show_header

    cat <<'MENU'
  1. Обновление системы
  2. Установка и настройка Mosquitto
  3. Установка службы GPIO → MQTT
  4. Установка Node-RED (Docker)
  5. Настройка KNXD
  6. Информация об оборудовании
  7. Диагностика системы
  8. Управление 1-Wire (DS18B20)

  0. Выход

MENU
}

main() {
    require_root
    init_logging

    while true; do
        show_menu

        read -r -p "Выбери пункт меню: " choice

        case "$choice" in
            1)
                info "Модуль обновления системы пока не реализован."
                warn "Никаких изменений в системе не выполнено."
                pause_menu
                ;;
            2)
                info "Модуль Mosquitto пока не реализован."
                pause_menu
                ;;
            3)
                info "Модуль GPIO → MQTT пока не реализован."
                pause_menu
                ;;
            4)
                info "Модуль Node-RED пока не реализован."
                pause_menu
                ;;
            5)
                info "Модуль KNXD пока не реализован."
                pause_menu
                ;;
            6)
                show_hardware_info
                pause_menu
                ;;
            7)
                info "Модуль диагностики пока не реализован."
                show_hardware_info
                pause_menu
                ;;
            8)
                onewire_menu
                ;;
            0)
                info "Завершение работы."
                exit 0
                ;;
            *)
                warn "Неизвестный пункт меню."
                pause_menu
                ;;
        esac
    done
}

main "$@"
