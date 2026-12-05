#!/usr/bin/env bash

# Определение платы и безопасная проверка аппаратного профиля.
# Наличие файла DTB само по себе не подтверждает активную ревизию.

DETECTED_MODEL="unknown"
DETECTED_COMPATIBLE=""
DETECTED_FDT=""
DETECTED_PROFILE=""
PROFILE_CONFIRMED=0

read_device_tree_string() {
    local file="$1"

    if [[ -r "$file" ]]; then
        tr '\0' '\n' < "$file" | sed '/^$/d'
    fi
}

detect_hardware() {
    local model_file="/proc/device-tree/model"
    local compatible_file="/proc/device-tree/compatible"
    local env_file="/boot/armbianEnv.txt"

    DETECTED_MODEL="$(read_device_tree_string "$model_file" | head -n1)"
    DETECTED_COMPATIBLE="$(read_device_tree_string "$compatible_file" | paste -sd ',' -)"

    if [[ -r "$env_file" ]]; then
        DETECTED_FDT="$(
            awk -F= '
                /^[[:space:]]*fdtfile[[:space:]]*=/ {
                    gsub(/[[:space:]]/, "", $2)
                    print $2
                    exit
                }
            ' "$env_file"
        )"
    fi

    if [[ -z "$DETECTED_MODEL" ]]; then
        DETECTED_MODEL="Не удалось определить"
    fi

    if [[ -z "$DETECTED_COMPATIBLE" ]]; then
        DETECTED_COMPATIBLE="Не удалось определить"
    fi

    # Профиль разрешается только при совпадении compatible
    # и явном указании ревизии в fdtfile.
    if [[ "$DETECTED_COMPATIBLE" == *"jethome,jethub-j110"* ]] &&
       [[ "$(basename "$DETECTED_FDT")" == "meson-axg-jethome-jethub-j110-rev-2.dtb" ]]; then
        DETECTED_PROFILE="j110/rev2"
        PROFILE_CONFIRMED=1
    fi
}

show_hardware_info() {
    detect_hardware

    echo
    echo "========== ОБНАРУЖЕНИЕ ОБОРУДОВАНИЯ =========="
    echo "Модель:              $DETECTED_MODEL"
    echo "Device Tree:         $DETECTED_COMPATIBLE"
    echo "fdtfile:             ${DETECTED_FDT:-не указан}"
    echo

    if [[ "$PROFILE_CONFIRMED" -eq 1 ]]; then
        echo "Профиль:             $DETECTED_PROFILE"
        echo "Статус:              Профиль подтверждён"
    else
        echo "Профиль:             Не определён"
        echo "Статус:              Автоматическая настройка GPIO запрещена"
        echo
        warn "Не удалось достоверно подтвердить активную ревизию платы."
        warn "Наличие DTB-файла в /boot не является подтверждением."
    fi

    echo "=============================================="
    echo
}

require_confirmed_profile() {
    detect_hardware

    if [[ "$PROFILE_CONFIRMED" -ne 1 ]]; then
        error "Нельзя применять GPIO-профиль: ревизия платы не подтверждена."
        return 1
    fi
}
