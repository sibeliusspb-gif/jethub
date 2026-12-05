#!/usr/bin/env bash

NODE_RED_DIR="/docker/node-red"
NODE_RED_DATA="$NODE_RED_DIR/data"
NODE_RED_COMPOSE="$NODE_RED_DIR/compose.yaml"
NODE_RED_BACKUP="$NODE_RED_DIR/backup"

node_red_detect() {
    if ! command -v docker >/dev/null 2>&1; then
        NODE_RED_STATUS="docker_missing"
    elif ! docker compose version >/dev/null 2>&1; then
        NODE_RED_STATUS="compose_missing"
    elif [[ ! -f "$NODE_RED_COMPOSE" ]]; then
        NODE_RED_STATUS="not_installed"
    elif ! docker inspect node-red >/dev/null 2>&1; then
        NODE_RED_STATUS="not_running"
    else
        local state
        state="$(docker inspect node-red \
            --format '{{.State.Status}}' 2>/dev/null || true)"

        case "$state" in
            running) NODE_RED_STATUS="running" ;;
            *)       NODE_RED_STATUS="stopped" ;;
        esac
    fi
}

node_red_status() {
    node_red_detect

    echo
    echo "========== NODE-RED =========="

    case "$NODE_RED_STATUS" in
        docker_missing)
            warn "Docker не установлен."
            ;;
        compose_missing)
            warn "Docker Compose недоступен."
            ;;
        not_installed)
            info "Node-RED ещё не установлен."
            ;;
        not_running)
            warn "Конфигурация найдена, контейнер не создан."
            ;;
        stopped)
            warn "Контейнер Node-RED остановлен."
            ;;
        running)
            info "Контейнер Node-RED работает."
            docker inspect node-red --format \
                'Состояние: {{.State.Status}}
Запущен: {{.State.StartedAt}}
Перезапуски: {{.RestartCount}}'
            ;;
    esac

    if [[ -f "$NODE_RED_COMPOSE" ]]; then
        echo "Compose: $NODE_RED_COMPOSE"
    fi

    if [[ -d "$NODE_RED_DATA" ]]; then
        echo "Данные:  $NODE_RED_DATA"
    fi

    echo "=============================="
    echo
}

node_red_backup() {
    if [[ ! -d "$NODE_RED_DIR" ]]; then
        warn "Каталог Node-RED отсутствует. Резервная копия не создана."
        return 1
    fi

    mkdir -p "$NODE_RED_BACKUP"

    local archive
    archive="$NODE_RED_BACKUP/node-red-$(date +%Y%m%d-%H%M%S).tar.gz"

    info "Создание резервной копии Node-RED..."

    tar -czf "$archive" \
        --exclude='./backup' \
        -C "$NODE_RED_DIR" .

    chmod 600 "$archive"

    info "Резервная копия создана: $archive"
}

node_red_start() {
    if [[ ! -f "$NODE_RED_COMPOSE" ]]; then
        error "Compose-файл не найден."
        return 1
    fi

    info "Запуск Node-RED..."
    docker compose -f "$NODE_RED_COMPOSE" up -d
}

node_red_stop() {
    if [[ ! -f "$NODE_RED_COMPOSE" ]]; then
        error "Compose-файл не найден."
        return 1
    fi

    if ! confirm_action "Остановить Node-RED?"; then
        return 0
    fi

    docker compose -f "$NODE_RED_COMPOSE" stop
}

node_red_restart() {
    if [[ ! -f "$NODE_RED_COMPOSE" ]]; then
        error "Compose-файл не найден."
        return 1
    fi

    if ! confirm_action "Перезапустить Node-RED?"; then
        return 0
    fi

    docker compose -f "$NODE_RED_COMPOSE" restart
}

node_red_logs() {
    if ! docker inspect node-red >/dev/null 2>&1; then
        warn "Контейнер Node-RED не найден."
        return 1
    fi

    docker logs --tail 80 node-red 2>&1
}

node_red_menu() {
    local choice

    while true; do
        clear 2>/dev/null || true
        echo "=========================================="
        echo "          NODE-RED MANAGEMENT"
        echo "=========================================="

        node_red_status

        cat <<'MENU'
  1. Статус Node-RED
  2. Запуск
  3. Остановка
  4. Перезапуск
  5. Резервная копия
  6. Просмотр журнала

  0. Назад

MENU

        read -r -p "Выбери пункт: " choice

        case "$choice" in
            1) node_red_status; pause_menu ;;
            2) node_red_start; pause_menu ;;
            3) node_red_stop; pause_menu ;;
            4) node_red_restart; pause_menu ;;
            5) node_red_backup; pause_menu ;;
            6) node_red_logs; pause_menu ;;
            0) return 0 ;;
            *) warn "Неизвестный пункт меню."; pause_menu ;;
        esac
    done
}
