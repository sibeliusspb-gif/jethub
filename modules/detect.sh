#!/usr/bin/env bash

# Безопасное определение аппаратной платформы.
# Используем реально загруженное Device Tree, а не наличие DTB-файлов.

DETECTED_MODEL="unknown"
DETECTED_COMPATIBLE=""
DETECTED_FDT=""
DETECTED_BOARD=""
DETECTED_PROFILE=""
PROFILE_CONFIRMED=0

detect_hardware() {
    local model_file="/proc/device-tree/model"
    local compatible_file="/proc/device-tree/compatible"
    local fdt_file="/sys/firmware/fdt"

    PROFILE_CONFIRMED=0
    DETECTED_PROFILE=""
    DETECTED_FDT=""

    if [[ -r "$model_file" ]]; then
        DETECTED_MODEL="$(tr -d '\0' < "$model_file")"
    else
        DETECTED_MODEL="Не удалось определить"
    fi

    if [[ -r "$compatible_file" ]]; then
        DETECTED_COMPATIBLE="$(
            tr '\0' '\n' < "$compatible_file"
        )"
    else
        DETECTED_COMPATIBLE=""
    fi

    DETECTED_BOARD="$(
        sed -n 's/.*[[:space:]]board=\([^[:space:]]*\).*/\1/p' \
            /proc/cmdline
    )"

    # Наличие активного FDT обязательно.
    if [[ -r "$fdt_file" && -s "$fdt_file" ]]; then
        DETECTED_FDT="Загруженное дерево доступно"
    else
        DETECTED_FDT="Не найдено"
        return 0
    fi

    # Профиль J110 HW rev.2:
    # одновременно проверяем точную модель и совместимость.
    if [[ "$DETECTED_MODEL" == \
        "JetHome JetHub D1p (J110) HW rev.2" ]] &&
       grep -Fxq "jethome,jethub-j110" <<< "$DETECTED_COMPATIBLE"; then

        DETECTED_PROFILE="j110/rev2"
        PROFILE_CONFIRMED=1
    fi
}

show_hardware_info() {
    detect_hardware

    echo
    echo "========== ОБНАРУЖЕНИЕ ОБОРУДОВАНИЯ =========="
    echo "Модель:              $DETECTED_MODEL"
    echo "Device Tree:"
    if [[ -n "$DETECTED_COMPATIBLE" ]]; then
        while IFS= read -r item; do
            echo "  $item"
        done <<< "$DETECTED_COMPATIBLE"
    else
        echo "  Не удалось определить"
    fi

    echo "Активный FDT:        $DETECTED_FDT"
    echo "Board (cmdline):     ${DETECTED_BOARD:-не указан}"
    echo

    if [[ "$PROFILE_CONFIRMED" -eq 1 ]]; then
        echo "Профиль:             $DETECTED_PROFILE"
        echo "Статус:              Профиль подтверждён"
        if [[ "$DETECTED_BOARD" == "jethub-j100" ]]; then
            info "board=jethub-j100 принят как параметр загрузчика Armbian."
        fi
    else
        echo "Профиль:             Не определён"
        echo "Статус:              Автоматическая настройка GPIO запрещена"
        warn "Не удалось подтвердить модель и ревизию по активному Device Tree."
    fi

    echo "=============================================="
    echo
}

require_confirmed_profile() {
    detect_hardware

    if [[ "$PROFILE_CONFIRMED" -ne 1 ]]; then
        error "GPIO-профиль не подтверждён. Настройка запрещена."
        return 1
    fi
}
