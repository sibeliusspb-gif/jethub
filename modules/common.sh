#!/usr/bin/env bash

PROJECT_NAME="jethub-setup"
PROJECT_VERSION="0.2.0"
LOG_FILE="/var/log/jethub-setup.log"

log() {
    local level="$1"
    shift
    printf '[%s] [%-5s] %s\n' \
        "$(date '+%Y-%m-%d %H:%M:%S')" "$level" "$*"
}

info()    { log INFO "$@"; }
warn()    { log WARN "$@"; }
error()   { log ERROR "$@"; }

die() {
    error "$@"
    return 1
}

require_root() {
    if [[ "${EUID}" -ne 0 ]]; then
        echo "Запусти установщик от root: sudo ./install.sh"
        exit 1
    fi
}

require_command() {
    command -v "$1" >/dev/null 2>&1 || {
        error "Не найдена необходимая команда: $1"
        return 1
    }
}

init_logging() {
    touch "$LOG_FILE" || {
        echo "Не удалось создать журнал $LOG_FILE"
        exit 1
    }

    chmod 600 "$LOG_FILE"
    exec > >(tee -a "$LOG_FILE") 2>&1

    info "$PROJECT_NAME v$PROJECT_VERSION запущен"
}

pause_menu() {
    echo
    read -r -p "Нажми Enter для продолжения..."
}

confirm_action() {
    local answer
    read -r -p "${1:-Продолжить?} [y/N]: " answer
    [[ "$answer" =~ ^([yY]|[yY][eE][sS]|[дД]|[дД][аА])$ ]]
}
