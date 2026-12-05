#!/usr/bin/env bash

KNXD_PROFILE=""

knxd_show_profile() {
    echo
    echo "========== ПРОФИЛЬ KNX =========="

    case "$KNXD_PROFILE" in
        ncn5121)
            echo "Режим:       Встроенный KNX NCN5121"
            echo "Интерфейс:   /dev/ttyAML2"
            echo "Драйвер:     ncn5120"
            echo "Скорость:    19200 бод"
            warn "Выбирай только при наличии KNX-трансивера на плате."
            ;;
        routing)
            echo "Режим:       KNXnet/IP Routing"
            echo "Драйвер:     ip"
            echo "Подключение: Multicast"
            ;;
        tunneling)
            echo "Режим:       KNXnet/IP Tunneling"
            echo "Драйвер:     ipt"
            echo "Подключение: Удалённый IP-шлюз"
            ;;
        *)
            echo "Профиль не выбран."
            ;;
    esac

    echo "================================="
    echo
}

knxd_menu() {
    local choice

    while true; do
        clear 2>/dev/null || true

        echo "=========================================="
        echo "             KNXD MANAGEMENT"
        echo "=========================================="
        echo "Выбранный профиль: ${KNXD_PROFILE:-не выбран}"
        echo

        cat <<'MENU'
  1. Встроенный KNX (NCN5121)
  2. KNXnet/IP Routing
  3. KNXnet/IP Tunneling

  4. Показать параметры выбранного профиля

  0. Назад

MENU

        read -r -p "Выбери пункт: " choice

        case "$choice" in
            1)
                KNXD_PROFILE="ncn5121"
                knxd_show_profile
                pause_menu
                ;;
            2)
                KNXD_PROFILE="routing"
                knxd_show_profile
                pause_menu
                ;;
            3)
                KNXD_PROFILE="tunneling"
                knxd_show_profile
                pause_menu
                ;;
            4)
                knxd_show_profile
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
