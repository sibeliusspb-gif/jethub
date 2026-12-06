#!/usr/bin/env bash

# JetHub system update module

SYSTEM_UPDATE_PROTECTED_RE='^(linux-image-|linux-dtb-|linux-u-boot-|armbian-bsp-|armbian-firmware$|linux-firmware$)'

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

system_update_simulate() {
    local simulation
    local package
    local blocked=0

    echo
    echo "========== СИМУЛЯЦИЯ ОБНОВЛЕНИЯ =========="

    if ! simulation="$(apt-get -s --no-new-pkgs upgrade 2>&1)"; then
        error "Не удалось выполнить симуляцию обновления."
        echo "$simulation"
        return 1
    fi

    echo "$simulation"

    echo
    echo "===== ПРОВЕРКА ЗАЩИЩЁННЫХ ПАКЕТОВ ====="

    while read -r package; do
        [[ -n "$package" ]] || continue

        package="${package%%:*}"

        if [[ "$package" =~ $SYSTEM_UPDATE_PROTECTED_RE ]]; then
            warn "Обнаружен защищённый пакет: $package"
            blocked=1
        fi
    done < <(awk '$1 == "Inst" { print $2 }' <<< "$simulation")

    if grep -qE '^Remv ' <<< "$simulation"; then
        warn "План обновления содержит удаление пакетов."
        blocked=1
    fi

    if (( blocked )); then
        error "Обычное обновление заблокировано."
        warn "Обнаружены изменения ядра, загрузчика, BSP или удаление пакетов."
        return 2
    fi

    info "Защищённые пакеты не обнаружены."
    return 0
}

system_update_check() {
    require_command apt-get || return 1

    echo
    echo "========== ПРОВЕРКА ОБНОВЛЕНИЙ =========="

    if ! confirm_action "Обновить списки пакетов APT?"; then
        info "Проверка отменена."
        return 0
    fi

    echo
    info "Обновление списков пакетов..."
    if ! apt-get update; then
        error "Ошибка обновления списков APT."
        return 1
    fi

    echo
    echo "========== ДОСТУПНЫЕ ОБНОВЛЕНИЯ =========="
    apt list --upgradable 2>/dev/null || true

    local result=0
    system_update_simulate || result=$?

    if (( result == 2 )); then
        warn "Установка обычных обновлений недоступна до отдельной проверки защищённых пакетов."
        return 0
    elif (( result != 0 )); then
        return "$result"
    fi

    info "Проверка завершена."
}

system_update_install() {
    require_command apt-get || return 1

    echo
    echo "========== УСТАНОВКА ОБНОВЛЕНИЙ =========="

    echo "Будет использоваться apt-get --no-new-pkgs upgrade."
    echo "Удаление пакетов и автоматическая перезагрузка не выполняются."
    echo

    if ! system_update_simulate; then
        warn "Установка отменена из-за небезопасного плана обновления."
        return 1
    fi

    if ! confirm_action "Установить показанные обновления?"; then
        info "Установка отменена."
        return 0
    fi

    echo
    warn "Начинается установка обновлений."
    warn "Не выключай питание JetHub во время операции."

    if apt-get --no-new-pkgs upgrade; then
        info "Установка обновлений завершена."
    else
        error "Во время обновления возникла ошибка."
        return 1
    fi

    echo
    system_update_status
}

system_update_menu() {
    local choice

    while true; do
        echo
        echo "=========================================="
        echo "          ОБНОВЛЕНИЕ СИСТЕМЫ"
        echo "=========================================="
        echo
        echo "  1. Проверить обновления"
        echo "  2. Установить обычные обновления"
        echo "  3. Состояние системы и история APT"
        echo
        echo "  0. Назад"
        echo

        read -r -p "Выбери пункт меню: " choice

        case "$choice" in
            1)
                system_update_check || true
                pause_menu
                ;;
            2)
                system_update_install || true
                pause_menu
                ;;
            3)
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
