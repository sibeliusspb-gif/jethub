#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

source "$SCRIPT_DIR/modules/common.sh"
source "$SCRIPT_DIR/modules/detect.sh"
source "$SCRIPT_DIR/modules/onewire.sh"
source "$SCRIPT_DIR/modules/node_red.sh"
source "$SCRIPT_DIR/modules/knxd.sh"
source "$SCRIPT_DIR/modules/mosquitto.sh"
source "$SCRIPT_DIR/modules/gpio.sh"
source "$SCRIPT_DIR/modules/system_update.sh"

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
  3. Настройка MQTT-учётных данных
  4. Установка Node-RED (Docker)
  5. Установка службы GPIO → MQTT
  6. Настройка KNXD
  7. Управление Node-RED
  8. Управление 1-Wire (DS18B20)
  9. Информация об оборудовании
 10. Диагностика системы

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
                system_update_menu
                ;;
            2)
                mosquitto_menu
                ;;
            3)
                mosquitto_setup_credentials || true
                pause_menu
                ;;
            4)
                node_red_install || true
                pause_menu
                ;;
            5)
                gpio_menu
                ;;
            6)
                knxd_menu
                ;;
            7)
                node_red_menu
                ;;
            8)
                onewire_menu
                ;;
            9)
                show_hardware_info
                pause_menu
                ;;
            10)
                info "Модуль диагностики пока не реализован."
                show_hardware_info
                pause_menu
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
