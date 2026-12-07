#!/usr/bin/env bash

KNXD_PROFILE=""
KNXD_CONFIGURED=0
KNXD_CONFIG_FILE="${KNXD_CONFIG_FILE:-/etc/knxd.ini}"
KNXD_ENV_FILE="${KNXD_ENV_FILE:-/etc/knxd.conf}"
KNXD_CONFIG_BACKUP="${KNXD_CONFIG_FILE}.pre-apply"
KNXD_CONFIG_ABSENT_MARKER="${KNXD_CONFIG_FILE}.pre-apply.absent"

KNXD_EIB_ADDR="1.1.250"
KNXD_CLIENT_ADDRS="1.1.240:10"

KNXD_DEVICE="/dev/ttyAML2"
KNXD_BAUDRATE="19200"

KNXD_MULTICAST="224.0.23.12"
KNXD_PORT="3671"
KNXD_INTERFACE=""

KNXD_GATEWAY=""
KNXD_GATEWAY_PORT="3671"

# --------------------------------------------------
# Systemd
# --------------------------------------------------

knxd_configure_network_order() {
    local dropin_dir="${KNXD_SYSTEMD_DROPIN_DIR:-/etc/systemd/system/knxd.service.d}"
    local dropin_file="$dropin_dir/network.conf"
    local temp_file

    if ! systemctl cat NetworkManager-wait-online.service >/dev/null 2>&1; then
        error "Не найден NetworkManager-wait-online.service."
        return 1
    fi

    if [[ -f "$dropin_file" ]]; then
        if grep -Fxq '[Unit]' "$dropin_file" \
            && grep -Fxq 'Wants=NetworkManager-wait-online.service' "$dropin_file" \
            && grep -Fxq 'After=NetworkManager-wait-online.service' "$dropin_file"; then
            info "Порядок запуска KNXD уже настроен."
            return 0
        fi

        error "Файл $dropin_file уже существует и содержит другие настройки."
        error "Автоматическая перезапись отменена."
        return 1
    fi

    if ! mkdir -p "$dropin_dir"; then
        error "Не удалось создать каталог $dropin_dir."
        return 1
    fi

    temp_file="$(mktemp "$dropin_dir/.network.conf.XXXXXX")" || {
        error "Не удалось создать временный файл systemd."
        return 1
    }

    if ! printf '[Unit]\nWants=NetworkManager-wait-online.service\nAfter=NetworkManager-wait-online.service\n' > "$temp_file" \
        || ! chmod 0644 "$temp_file" \
        || ! mv -f "$temp_file" "$dropin_file"; then
        rm -f "$temp_file"
        error "Не удалось установить systemd drop-in."
        return 1
    fi

    if ! systemctl daemon-reload; then
        error "Не удалось перечитать конфигурацию systemd."
        return 1
    fi

    info "Порядок запуска KNXD после готовности сети настроен."
}

# --------------------------------------------------
# Validation
# --------------------------------------------------

knxd_valid_eib_addr() {
    local value="$1"
    local area line device

    [[ "$value" =~ ^([0-9]{1,2})\.([0-9]{1,2})\.([0-9]{1,3})$ ]] || return 1

    area=$((10#${BASH_REMATCH[1]}))
    line=$((10#${BASH_REMATCH[2]}))
    device=$((10#${BASH_REMATCH[3]}))

    (( area <= 15 && line <= 15 && device <= 255 ))
}

knxd_valid_client_addrs() {
    local value="$1"
    local address count
    local area line device start end
    local own_area own_line own_device own_addr

    [[ "$value" =~ ^([0-9]{1,2}\.[0-9]{1,2}\.[0-9]{1,3}):([0-9]{1,3})$ ]] || return 1

    address="${BASH_REMATCH[1]}"
    count="${BASH_REMATCH[2]}"

    knxd_valid_eib_addr "$address" || return 1
    knxd_valid_eib_addr "$KNXD_EIB_ADDR" || return 1

    (( 10#$count >= 1 && 10#$count <= 255 )) || return 1

    IFS='.' read -r area line device <<< "$address"
    IFS='.' read -r own_area own_line own_device <<< "$KNXD_EIB_ADDR"

    start=$((10#$area * 4096 + 10#$line * 256 + 10#$device))
    end=$((start + 10#$count - 1))
    own_addr=$((10#$own_area * 4096 + 10#$own_line * 256 + 10#$own_device))

    (( end <= 65535 )) || return 1
    (( 10#$device + 10#$count - 1 <= 255 )) || return 1
    (( own_addr < start || own_addr > end ))
}

knxd_valid_ipv4() {
    local value="$1"
    local a b c d

    [[ "$value" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1

    a=$((10#${BASH_REMATCH[1]}))
    b=$((10#${BASH_REMATCH[2]}))
    c=$((10#${BASH_REMATCH[3]}))
    d=$((10#${BASH_REMATCH[4]}))

    (( a <= 255 && b <= 255 && c <= 255 && d <= 255 ))
}

knxd_valid_multicast() {
    local value="$1"
    local first

    knxd_valid_ipv4 "$value" || return 1

    first="${value%%.*}"
    (( 10#$first >= 224 && 10#$first <= 239 ))
}

knxd_valid_port() {
    local value="$1"

    [[ "$value" =~ ^[0-9]{1,5}$ ]] || return 1
    (( 10#$value >= 1 && 10#$value <= 65535 ))
}

knxd_valid_interface() {
    local value="$1"

    [[ -z "$value" || "$value" =~ ^[A-Za-z0-9_.-]{1,15}$ ]]
}

knxd_valid_gateway() {
    local value="$1"

    [[ -n "$value" ]] || return 1
    [[ "$value" != *[[:space:]]* ]] || return 1

    if [[ "$value" =~ ^[0-9.]+$ ]]; then
        knxd_valid_ipv4 "$value"
        return $?
    fi

    [[ "$value" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]]
}

# --------------------------------------------------
# Input helpers
# --------------------------------------------------

knxd_ask_value() {
    local prompt="$1"
    local default="$2"

    read -r -p "$prompt [$default]: " REPLY
    REPLY="${REPLY:-$default}"
}

knxd_ask_eib_addr() {
    local value

    while true; do
        knxd_ask_value "Физический адрес KNXD" "$KNXD_EIB_ADDR"
        value="$REPLY"

        if knxd_valid_eib_addr "$value"; then
            KNXD_EIB_ADDR="$value"
            return 0
        fi

        warn "Некорректный KNX-адрес. Формат: 1.1.250"
    done
}

knxd_ask_client_addrs() {
    local value

    while true; do
        knxd_ask_value "Диапазон адресов клиентов" "$KNXD_CLIENT_ADDRS"
        value="$REPLY"

        if knxd_valid_client_addrs "$value"; then
            KNXD_CLIENT_ADDRS="$value"
            return 0
        fi

        warn "Некорректный диапазон. Пример: 1.1.240:10"
    done
}

knxd_ask_port() {
    local prompt="$1"
    local default="$2"

    while true; do
        knxd_ask_value "$prompt" "$default"

        if knxd_valid_port "$REPLY"; then
            KNXD_PORT="$REPLY"
            return 0
        fi

        warn "Порт должен быть от 1 до 65535."
    done
}

# --------------------------------------------------
# Profile configuration
# --------------------------------------------------

knxd_configure_common() {
    echo
    echo "========== АДРЕСА KNX =========="

    knxd_ask_eib_addr
    knxd_ask_client_addrs
}

knxd_configure_ncn5121() {
    KNXD_PROFILE="ncn5121"

    echo
    echo "Профиль: встроенный KNX NCN5121"
    warn "Выбирай только на плате с установленным KNX-трансивером."

    knxd_configure_common
    KNXD_CONFIGURED=1
}

knxd_configure_routing() {
    local default_interface=""

    KNXD_PROFILE="routing"

    echo
    echo "Профиль: KNXnet/IP Routing"

    if command -v ip >/dev/null 2>&1; then
        default_interface="$(ip -o route show default 2>/dev/null |
            awk 'NR==1 {for(i=1;i<=NF;i++) if($i=="dev") print $(i+1)}')"
    fi

    knxd_configure_common

    while true; do
        knxd_ask_value "Multicast-адрес" "$KNXD_MULTICAST"

        if knxd_valid_multicast "$REPLY"; then
            KNXD_MULTICAST="$REPLY"
            break
        fi

        warn "Нужен multicast IPv4-адрес из диапазона 224.0.0.0–239.255.255.255."
    done

    while true; do
        knxd_ask_value "UDP-порт" "$KNXD_PORT"

        if knxd_valid_port "$REPLY"; then
            KNXD_PORT="$REPLY"
            break
        fi

        warn "Некорректный порт."
    done

    while true; do
        knxd_ask_value "Сетевой интерфейс (пусто — автоматически)" "$default_interface"

        if knxd_valid_interface "$REPLY"; then
            KNXD_INTERFACE="$REPLY"
            break
        fi

        warn "Некорректное имя интерфейса. Допустимо до 15 символов: A-Z, a-z, 0-9, _, - и точка."
    done

    KNXD_CONFIGURED=1
}

knxd_configure_tunneling() {
    KNXD_PROFILE="tunneling"

    echo
    echo "Профиль: KNXnet/IP Tunneling"

    knxd_configure_common

    while true; do
        knxd_ask_value "IP-адрес или имя KNX IP-шлюза" "$KNXD_GATEWAY"

        if knxd_valid_gateway "$REPLY"; then
            KNXD_GATEWAY="$REPLY"
            break
        fi

        warn "Укажи корректный IP-адрес или имя узла."
    done

    while true; do
        knxd_ask_value "Порт KNX IP-шлюза" "$KNXD_GATEWAY_PORT"

        if knxd_valid_port "$REPLY"; then
            KNXD_GATEWAY_PORT="$REPLY"
            break
        fi

        warn "Некорректный порт."
    done

    KNXD_CONFIGURED=1
}

# --------------------------------------------------
# Display and generation
# --------------------------------------------------

knxd_show_profile() {
    echo
    echo "========== ПРОФИЛЬ KNX =========="
    echo "Профиль:              $KNXD_PROFILE"
    echo "Адрес KNXD:           $KNXD_EIB_ADDR"
    echo "Адреса клиентов:      $KNXD_CLIENT_ADDRS"

    case "$KNXD_PROFILE" in
        ncn5121)
            echo "Драйвер:              ncn5120"
            echo "Устройство:           $KNXD_DEVICE"
            echo "Скорость:             $KNXD_BAUDRATE"
            ;;
        routing)
            echo "Драйвер:              ip"
            echo "Multicast:            $KNXD_MULTICAST"
            echo "UDP-порт:             $KNXD_PORT"
            echo "Интерфейс:            ${KNXD_INTERFACE:-автоматически}"
            ;;
        tunneling)
            echo "Драйвер:              ipt"
            echo "Шлюз:                 $KNXD_GATEWAY"
            echo "Порт:                 $KNXD_GATEWAY_PORT"
            ;;
    esac

    echo "Файл конфигурации:    $KNXD_CONFIG_FILE"
    echo "================================="
    echo
}

knxd_generate_config() {
    local config_dir temp_file validation_file
    local connections="A.unix,B.knx"

    if ! dpkg-query -W -f='${db:Status-Abbrev}' knxd 2>/dev/null | grep -q '^ii'; then
        error "KNXD не установлен. Сначала выбери пункт 1."
        return 1
    fi

    if ! getent passwd knxd >/dev/null || ! getent group knxd >/dev/null; then
        error "Не найдены системные пользователь или группа knxd."
        return 1
    fi

    if ! command -v knxd >/dev/null 2>&1; then
        error "Исполняемый файл knxd не найден."
        return 1
    fi

    if [[ "$KNXD_PROFILE" == "ncn5121" ]]; then
        connections="A.unix,server,B.knx"
    fi

    config_dir="$(dirname "$KNXD_CONFIG_FILE")"

    mkdir -p "$config_dir" || {
        error "Не удалось создать каталог $config_dir"
        return 1
    }

    temp_file="$(mktemp "${KNXD_CONFIG_FILE}.XXXXXX")" || return 1

    {
        cat <<CONFIG
[main]
addr = $KNXD_EIB_ADDR
client-addrs = $KNXD_CLIENT_ADDRS
connections = $connections
systemd = systemd

[A.unix]
path = /tmp/eib
server = knxd_unix
systemd-ignore = false

CONFIG

        case "$KNXD_PROFILE" in
            ncn5121)
                cat <<CONFIG
[server]
server = ets_router
discover = true
router = router
tunnel = tunnel

[router]

[tunnel]

[B.knx]
driver = ncn5120
device = $KNXD_DEVICE
baudrate = $KNXD_BAUDRATE
CONFIG
                ;;
            routing)
                cat <<CONFIG
[B.knx]
driver = ip
multicast-address = $KNXD_MULTICAST
port = $KNXD_PORT
CONFIG
                if [[ -n "$KNXD_INTERFACE" ]]; then
                    printf 'interface = %s\n' "$KNXD_INTERFACE"
                fi
                ;;
            tunneling)
                cat <<CONFIG
[B.knx]
driver = ipt
ip-address = $KNXD_GATEWAY
dest-port = $KNXD_GATEWAY_PORT
CONFIG
                ;;
            *)
                rm -f "$temp_file"
                error "Неизвестный профиль KNXD."
                return 1
                ;;
        esac

        echo
        echo "[systemd]"
    } > "$temp_file"

    if ! chmod 0640 "$temp_file" || ! chown root:knxd "$temp_file"; then
        rm -f "$temp_file"
        error "Не удалось установить владельца root:knxd и права 0640."
        return 1
    fi

    if ! runuser -u knxd -- test -r "$temp_file"; then
        rm -f "$temp_file"
        error "Пользователь knxd не может прочитать конфигурацию."
        return 1
    fi

    # Validate generated configuration without starting the KNX driver.
    if ! command -v knxd >/dev/null 2>&1; then
        rm -f "$temp_file"
        error "KNXD не установлен. Проверка конфигурации невозможна."
        return 1
    fi

    validation_file="$(mktemp "${KNXD_CONFIG_FILE}.validate.XXXXXX")" || {
        rm -f "$temp_file"
        error "Не удалось создать временный файл проверки."
        return 1
    }

    if ! sed \
        -e '/^\[main\]/a stop-after-setup = true' \
        -e '/^\[B\.knx\]/a ignore = true' \
        -e 's/^connections = A.unix,server,B.knx$/connections = A.unix,B.knx/' \
        -e "s|^path = /tmp/eib$|path = ${validation_file}.sock|" \
        "$temp_file" > "$validation_file"; then
        rm -f "$temp_file" "$validation_file"
        error "Не удалось подготовить файл проверки."
        return 1
    fi

    if ! knxd "$validation_file"; then
        rm -f "$temp_file" "$validation_file" "${validation_file}.sock"
        error "Проверка KNXD не пройдена. Исходная конфигурация не изменена."
        return 1
    fi

    rm -f "$validation_file" "${validation_file}.sock"
    info "Проверка конфигурации KNXD пройдена."

    if [[ -e "$KNXD_CONFIG_BACKUP" && -e "$KNXD_CONFIG_ABSENT_MARKER" ]]; then
        rm -f "$temp_file"
        error "Обнаружено противоречивое состояние резервной копии KNXD."
        error "Проверь файлы $KNXD_CONFIG_BACKUP и $KNXD_CONFIG_ABSENT_MARKER."
        return 1
    fi

    if [[ ! -e "$KNXD_CONFIG_BACKUP" && ! -e "$KNXD_CONFIG_ABSENT_MARKER" ]]; then
        if [[ -e "$KNXD_CONFIG_FILE" || -L "$KNXD_CONFIG_FILE" ]]; then
            if ! cp -a "$KNXD_CONFIG_FILE" "$KNXD_CONFIG_BACKUP"; then
                rm -f "$temp_file"
                error "Не удалось сохранить исходную конфигурацию KNXD."
                return 1
            fi
            info "Исходная конфигурация сохранена: $KNXD_CONFIG_BACKUP"
        else
            if ! install -m 0600 /dev/null "$KNXD_CONFIG_ABSENT_MARKER"; then
                rm -f "$temp_file"
                error "Не удалось создать маркер отсутствовавшей конфигурации."
                return 1
            fi
            info "Зафиксировано отсутствие исходной конфигурации."
        fi
    else
        info "Исходная резервная копия уже существует и будет сохранена."
    fi

    mv -f "$temp_file" "$KNXD_CONFIG_FILE" || {
        rm -f "$temp_file"
        error "Не удалось сохранить конфигурацию."
        return 1
    }

    info "Конфигурация создана: $KNXD_CONFIG_FILE"
    info "Работающая служба KNXD не изменялась."
}

knxd_apply_config() {
    local validation_file backup_file env_file restore_file
    local config_restore_file
    local env_file_existed=0
    local config_restore_failed=0

    if [[ ! -f "$KNXD_CONFIG_FILE" ]]; then
        error "Файл конфигурации не найден: $KNXD_CONFIG_FILE"
        pause_menu
        return 1
    fi

    if ! runuser -u knxd -- test -r "$KNXD_CONFIG_FILE"; then
        error "Пользователь knxd не может прочитать $KNXD_CONFIG_FILE."
        error "Ожидаемый владелец: root:knxd, права: 0640."
        pause_menu
        return 1
    fi

    if ! command -v knxd >/dev/null 2>&1; then
        error "KNXD не установлен. Проверка невозможна."
        pause_menu
        return 1
    fi

    validation_file="$(mktemp "${KNXD_CONFIG_FILE}.apply-check.XXXXXX")" || {
        error "Не удалось создать временный файл проверки."
        pause_menu
        return 1
    }

    if ! sed \
        -e '/^\[main\]/a stop-after-setup = true' \
        -e '/^\[B\.knx\]/a ignore = true' \
        -e 's/^connections = A.unix,server,B.knx$/connections = A.unix,B.knx/' \
        -e "s|^path = /tmp/eib$|path = ${validation_file}.sock|" \
        "$KNXD_CONFIG_FILE" > "$validation_file"; then
        rm -f "$validation_file" "${validation_file}.sock"
        error "Не удалось подготовить файл проверки."
        pause_menu
        return 1
    fi

    if ! knxd "$validation_file"; then
        rm -f "$validation_file" "${validation_file}.sock"
        error "Проверка конфигурации не пройдена. Работающая служба не изменена."
        pause_menu
        return 1
    fi

    rm -f "$validation_file" "${validation_file}.sock"
    info "Проверка конфигурации пройдена."

    echo
    echo "Будет выполнено:"
    echo "  - резервное копирование $KNXD_ENV_FILE"
    echo "  - переключение KNXD на $KNXD_CONFIG_FILE"
    echo "  - перезапуск knxd.service"
    echo "  - проверка службы и systemd-сокетов"
    echo
    warn "Перезапуск KNXD временно прервёт KNX-соединения."

    if ! confirm_action "Применить конфигурацию и перезапустить KNXD?"; then
        info "Применение отменено. Работающая служба не изменена."
        pause_menu
        return 0
    fi

    if ! knxd_configure_network_order; then
        error "Не удалось настроить порядок запуска KNXD."
        pause_menu
        return 1
    fi

    if [[ -e "$KNXD_ENV_FILE" ]]; then
        env_file_existed=1
        backup_file="${KNXD_ENV_FILE}.backup.$(date +%Y%m%d-%H%M%S).$$"

        if ! cp -a "$KNXD_ENV_FILE" "$backup_file"; then
            error "Не удалось сохранить резервную копию $KNXD_ENV_FILE."
            pause_menu
            return 1
        fi

        info "Резервная копия: $backup_file"
    else
        info "Исходный файл $KNXD_ENV_FILE отсутствует."
    fi

    env_file="$(mktemp "${KNXD_ENV_FILE}.XXXXXX")" || {
        error "Не удалось создать временный файл настроек."
        pause_menu
        return 1
    }

    if ! printf 'KNXD_OPTS="%s"\n' "$KNXD_CONFIG_FILE" > "$env_file"; then
        rm -f "$env_file"
        error "Не удалось записать настройки KNXD."
        pause_menu
        return 1
    fi

    if ! chmod 0644 "$env_file"; then
        rm -f "$env_file"
        error "Не удалось установить права на временный файл настроек."
        pause_menu
        return 1
    fi

    if ! mv -f "$env_file" "$KNXD_ENV_FILE"; then
        rm -f "$env_file"
        error "Не удалось установить новые настройки."
        pause_menu
        return 1
    fi

    if systemctl restart knxd.service \
        && systemctl is-active --quiet knxd.service \
        && systemctl is-active --quiet knxd.socket \
        && systemctl is-active --quiet knxd-net.socket; then
        info "KNXD успешно запущен с новой конфигурацией."
        info "Служба и оба systemd-сокета активны."

        if rm -f "$KNXD_CONFIG_BACKUP" "$KNXD_CONFIG_ABSENT_MARKER"; then
            info "Резервная копия исходной конфигурации удалена."
        else
            warn "KNXD запущен, но не удалось удалить резервную копию."
            warn "Проверь: $KNXD_CONFIG_BACKUP и $KNXD_CONFIG_ABSENT_MARKER"
        fi

        pause_menu
        return 0
    fi

    error "Новая конфигурация не прошла проверку после перезапуска."
    warn "Восстанавливаем исходные файлы KNXD."

    if [[ -e "$KNXD_CONFIG_BACKUP" ]]; then
        config_restore_file="$(mktemp "${KNXD_CONFIG_FILE}.restore.XXXXXX")" || {
            error "Не удалось создать временный файл восстановления конфигурации."
            error "Резервная копия: $KNXD_CONFIG_BACKUP"
            config_restore_failed=1
            config_restore_file=""
        }

        if [[ -n "$config_restore_file" ]]; then
            if cp -a "$KNXD_CONFIG_BACKUP" "$config_restore_file" \
                && mv -f "$config_restore_file" "$KNXD_CONFIG_FILE"; then
                if rm -f "$KNXD_CONFIG_BACKUP" "$KNXD_CONFIG_ABSENT_MARKER"; then
                    warn "Исходная конфигурация KNXD восстановлена."
                else
                    warn "Конфигурация восстановлена, но резервные файлы не удалось удалить."
                fi
            else
                rm -f "$config_restore_file"
                error "Не удалось восстановить исходную конфигурацию KNXD."
                error "Резервная копия сохранена: $KNXD_CONFIG_BACKUP"
                config_restore_failed=1
            fi
        fi
    elif [[ -e "$KNXD_CONFIG_ABSENT_MARKER" ]]; then
        if rm -f "$KNXD_CONFIG_FILE"; then
            if rm -f "$KNXD_CONFIG_ABSENT_MARKER"; then
                warn "Созданная конфигурация удалена: исходного файла не было."
            else
                error "Конфигурация удалена, но не удалось удалить маркер."
                config_restore_failed=1
            fi
        else
            error "Не удалось удалить созданную конфигурацию KNXD."
            config_restore_failed=1
        fi
    else
        warn "Резервная копия исходной конфигурации не найдена."
        warn "Невозможно гарантировать восстановление исходной конфигурации."
        config_restore_failed=1
    fi

    if (( env_file_existed )); then
        restore_file="$(mktemp "${KNXD_ENV_FILE}.restore.XXXXXX")" || {
            error "Не удалось создать временный файл восстановления."
            error "Резервная копия: $backup_file"
            pause_menu
            return 1
        }

        if ! cp -a "$backup_file" "$restore_file" \
            || ! mv -f "$restore_file" "$KNXD_ENV_FILE"; then
            rm -f "$restore_file"
            error "Не удалось восстановить резервную копию!"
            error "Резервная копия находится здесь: $backup_file"
            pause_menu
            return 1
        fi

        warn "Исходный файл настроек восстановлен."
    else
        if ! rm -f "$KNXD_ENV_FILE"; then
            error "Не удалось удалить созданный файл $KNXD_ENV_FILE."
            pause_menu
            return 1
        fi

        info "Созданный файл настроек удалён."
    fi

    if (( config_restore_failed )); then
        error "Файл настроек запуска восстановлен, но конфигурация KNXD — нет."
        error "Автоматический запуск KNXD отменён во избежание запуска с повреждённой конфигурацией."
        pause_menu
        return 1
    fi

    if (( env_file_existed )); then
        systemctl reset-failed knxd.service >/dev/null 2>&1 || true

        if systemctl restart knxd.service \
            && systemctl is-active --quiet knxd.service \
            && systemctl is-active --quiet knxd.socket \
            && systemctl is-active --quiet knxd-net.socket; then
            warn "Исходные настройки восстановлены, KNXD успешно запущен."
        else
            error "Настройки восстановлены, но KNXD не запустился."
            error "Проверь: journalctl -u knxd -n 80 --no-pager"
        fi
    else
        systemctl reset-failed knxd.service >/dev/null 2>&1 || true
        warn "Исходный файл настроек отсутствовал. Созданный файл удалён."
        warn "KNXD оставлен без повторного запуска."
    fi

    pause_menu
    return 1
}

knxd_install_package() {
    local installed=0
    local reinstall=0
    local unit

    if ! command -v apt-get >/dev/null 2>&1; then
        error "Не найдена команда apt-get."
        pause_menu
        return 1
    fi

    if dpkg-query -W -f='${db:Status-Abbrev}' knxd 2>/dev/null \
        | grep -q '^ii'; then
        installed=1
    fi

    echo
    echo "========== УСТАНОВКА KNXD =========="

    if (( installed )); then
        info "Пакет KNXD уже установлен."
        if ! confirm_action "Переустановить пакет KNXD?"; then
            info "Переустановка отменена."
            pause_menu
            return 0
        fi
        reinstall=1
    else
        info "Пакет KNXD не установлен."
        if ! confirm_action "Установить пакет KNXD?"; then
            info "Установка отменена."
            pause_menu
            return 0
        fi
    fi

    if (( reinstall )); then
        if ! apt-get install --reinstall -y knxd; then
            error "Не удалось переустановить KNXD."
            pause_menu
            return 1
        fi
    else
        if ! apt-get install -y knxd; then
            error "Не удалось установить KNXD."
            pause_menu
            return 1
        fi
    fi

    if ! dpkg-query -W -f='${db:Status-Abbrev}' knxd 2>/dev/null \
        | grep -q '^ii'; then
        error "Пакет KNXD не зарегистрирован как установленный."
        pause_menu
        return 1
    fi

    if ! command -v knxd >/dev/null 2>&1; then
        error "Пакет установлен, но исполняемый файл knxd не найден."
        pause_menu
        return 1
    fi

    for unit in knxd.service knxd.socket knxd-net.socket; do
        if ! systemctl cat "$unit" >/dev/null 2>&1; then
            error "Не найден systemd-юнит: $unit"
            pause_menu
            return 1
        fi
    done

    if ! knxd_configure_network_order; then
        pause_menu
        return 1
    fi

    info "Пакет KNXD установлен."
    info "Бинарник: $(command -v knxd)"
    info "Systemd-юниты найдены."
    info "Используется пакетная конфигурация KNXD. Для перехода на профиль выбери настройку."

    pause_menu
}

knxd_configure_selected_profile() {
    KNXD_CONFIGURED=0

    case "$KNXD_PROFILE" in
        ncn5121)
            knxd_configure_ncn5121
            ;;
        routing)
            knxd_configure_routing
            ;;
        tunneling)
            knxd_configure_tunneling
            ;;
        *)
            warn "Сначала выбери профиль."
            return 1
            ;;
    esac

    knxd_show_profile
    info "Параметры профиля сохранены в текущем сеансе."
    pause_menu
}

knxd_create_profile() {
    if [[ "$KNXD_CONFIGURED" != "1" ]]; then
        warn "Сначала выбери профиль и настрой его параметры."
        pause_menu
        return 0
    fi

    knxd_show_profile

    if confirm_action "Создать конфигурацию KNXD?"; then
        knxd_generate_config
    else
        info "Создание конфигурации отменено. Параметры сохранены."
    fi

    pause_menu
}

knxd_show_status() {
    local unit load_state active_state sub_state enabled_state main_pid

    echo
    echo "========== СТАТУС KNXD =========="
    printf '\n%-20s %-12s %-12s %-12s %s\n' \
        "ЮНИТ" "СОСТОЯНИЕ" "ПОДСОСТОЯНИЕ" "АВТОЗАПУСК" "PID"
    printf '%s\n' "----------------------------------------------------------------------------"

    for unit in knxd.service knxd.socket knxd-net.socket; do
        load_state="$(systemctl show "$unit" -p LoadState --value 2>/dev/null || true)"
        active_state="$(systemctl show "$unit" -p ActiveState --value 2>/dev/null || true)"
        sub_state="$(systemctl show "$unit" -p SubState --value 2>/dev/null || true)"
        enabled_state="$(systemctl is-enabled "$unit" 2>/dev/null || true)"
        main_pid="$(systemctl show "$unit" -p MainPID --value 2>/dev/null || true)"

        [[ -n "$load_state" ]] || load_state="unknown"
        [[ -n "$active_state" ]] || active_state="unknown"
        [[ -n "$sub_state" ]] || sub_state="-"
        [[ -n "$enabled_state" ]] || enabled_state="unknown"
        [[ "$main_pid" =~ ^[0-9]+$ ]] || main_pid="0"
        (( main_pid > 0 )) || main_pid="—"

        printf '%-20s %-12s %-12s %-12s %s\n' \
            "$unit" "$active_state" "$sub_state" "$enabled_state" "$main_pid"

        if [[ "$load_state" != "loaded" || "$active_state" != "active" ]]; then
            warn "Юнит $unit: load=$load_state, active=$active_state."
        fi
    done

    echo
    if confirm_action "Показать подробный вывод systemctl status?"; then
        for unit in knxd.service knxd.socket knxd-net.socket; do
            echo
            echo "----- $unit -----"
            systemctl status --no-pager --full "$unit" || true
        done
    fi

    pause_menu
}

# --------------------------------------------------
# Main menu
# --------------------------------------------------

knxd_menu() {
    local choice

    while true; do
        clear 2>/dev/null || true

        echo "=========================================="
        echo "             KNXD MANAGEMENT"
        echo "=========================================="
        echo "Выбранный профиль: ${KNXD_PROFILE:-не выбран}"
        echo "Файл: $KNXD_CONFIG_FILE"
        echo

        cat <<'MENU'
  1. Установить / переустановить KNXD

  ──────────────────────────────────────────
  НАСТРОЙКА ПРОФИЛЯ
  ──────────────────────────────────────────

  2. Встроенный KNX (NCN5121)
  3. KNXnet/IP Routing
  4. KNXnet/IP Tunneling

  ──────────────────────────────────────────

  5. Создать конфигурацию выбранного профиля
  6. Применить конфигурацию KNXD
  7. Статус службы KNXD

  0. Назад

MENU

        read -r -p "Выбери пункт: " choice

        case "$choice" in
            1)
                knxd_install_package || true
                ;;
            2)
                KNXD_PROFILE="ncn5121"
                knxd_configure_selected_profile
                ;;
            3)
                KNXD_PROFILE="routing"
                knxd_configure_selected_profile
                ;;
            4)
                KNXD_PROFILE="tunneling"
                knxd_configure_selected_profile
                ;;
            5)
                knxd_create_profile
                ;;
            6)
                knxd_apply_config || true
                ;;
            7)
                knxd_show_status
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
