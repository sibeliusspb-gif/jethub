#!/usr/bin/env bash

MOSQUITTO_CONFIG="/etc/mosquitto/mosquitto.conf"
MOSQUITTO_JETHUB_CONFIG="/etc/mosquitto/conf.d/jethub.conf"
MOSQUITTO_PASSWD="/etc/mosquitto/passwd"
MQTT_CONFIG="/etc/jethub-setup/mqtt.json"


mosquitto_setup_credentials() {
    echo
    echo "========== НАСТРОЙКА MQTT-УЧЁТНЫХ ДАННЫХ =========="

    if ! command -v mosquitto_passwd >/dev/null 2>&1; then
        error "mosquitto_passwd не найден. Сначала установи Mosquitto."
        return 1
    fi

    if [[ -e "$MQTT_CONFIG" || -L "$MQTT_CONFIG" || -e "$MOSQUITTO_PASSWD" || -L "$MOSQUITTO_PASSWD" ]]; then
        error "Обнаружены существующие MQTT-файлы."
        warn "Автоматическая перезапись запрещена."
        warn "Для восстановления существующих данных будет отдельная процедура."
        return 1
    fi

    if [[ ! -d /etc/mosquitto ]]; then
        error "Каталог /etc/mosquitto не найден."
        return 1
    fi

    if ! python3 - "$MQTT_CONFIG" "$MOSQUITTO_PASSWD" <<'PYTHON'
import getpass
import json
import os
import pty
import select
import stat
import sys
import tempfile
import time

config_path, passwd_path = sys.argv[1:3]
config_dir = os.path.dirname(config_path)
passwd_dir = os.path.dirname(passwd_path)

with open("/dev/tty", "r", encoding="utf-8") as terminal_in, \
     open("/dev/tty", "w", encoding="utf-8") as terminal_out:
    print("MQTT username: ", end="", flush=True, file=terminal_out)
    username = terminal_in.readline().strip()

    if not username or ":" in username or "\n" in username:
        raise SystemExit("Некорректный MQTT username")

    password = getpass.getpass("MQTT password: ", stream=terminal_out)
    password_confirm = getpass.getpass("Повтори MQTT password: ", stream=terminal_out)

if not password or "\n" in password or "\r" in password:
    raise SystemExit("Пароль пустой или содержит недопустимый перевод строки")

if password != password_confirm:
    raise SystemExit("Пароли не совпадают")

if os.path.lexists(config_path) or os.path.lexists(passwd_path):
    raise SystemExit("MQTT-файлы уже существуют. Изменения отменены.")

passwd_fd = -1
json_fd = -1
staged_passwd = None
staged_json = None
pid = None
master_fd = None
passwd_installed = False

try:
    if os.path.lexists(config_dir):
        if os.path.islink(config_dir) or not os.path.isdir(config_dir):
            raise RuntimeError("Каталог MQTT существует, но не является обычным каталогом")

        directory_stat = os.stat(config_dir, follow_symlinks=False)

        if (
            directory_stat.st_uid != 0
            or directory_stat.st_gid != 0
            or stat.S_IMODE(directory_stat.st_mode) != 0o700
        ):
            raise RuntimeError(
                "У существующего каталога MQTT должны быть владелец root:root и права 700"
            )
    else:
        os.mkdir(config_dir, 0o700)
        os.chown(config_dir, 0, 0)
        os.chmod(config_dir, 0o700)

    passwd_fd, staged_passwd = tempfile.mkstemp(
        prefix=".passwd-", dir=passwd_dir
    )
    os.close(passwd_fd)
    passwd_fd = -1
    os.unlink(staged_passwd)

    json_fd, staged_json = tempfile.mkstemp(
        prefix=".mqtt-", dir=config_dir
    )

    pid, master_fd = pty.fork()

    if pid == 0:
        os.execvp(
            "mosquitto_passwd",
            ["mosquitto_passwd", "-c", staged_passwd, username]
        )

    buffer = b""
    sent_first = False
    sent_second = False
    deadline = time.monotonic() + 30
    child_status = None

    while time.monotonic() < deadline:
        ready, _, _ = select.select([master_fd], [], [], 0.5)

        if ready:
            try:
                chunk = os.read(master_fd, 4096)
            except OSError:
                chunk = b""

            if chunk:
                buffer += chunk
                lower = buffer.lower()

                if not sent_first and b"password:" in lower:
                    os.write(master_fd, password.encode() + b"\n")
                    sent_first = True
                    buffer = b""

                elif sent_first and not sent_second and (
                    b"reenter password:" in lower
                    or b"re-enter password:" in lower
                ):
                    os.write(master_fd, password.encode() + b"\n")
                    sent_second = True
                    buffer = b""

        waited, status = os.waitpid(pid, os.WNOHANG)
        if waited == pid:
            child_status = status
            pid = None
            break

    if pid is not None:
        os.kill(pid, 9)
        os.waitpid(pid, 0)
        pid = None
        raise RuntimeError("Истекло время ожидания mosquitto_passwd")

    if child_status is None or not os.WIFEXITED(child_status) or os.WEXITSTATUS(child_status) != 0:
        raise RuntimeError("mosquitto_passwd завершился с ошибкой")

    if not sent_first or not sent_second:
        raise RuntimeError("Не удалось выполнить интерактивный ввод пароля")

    fd = master_fd
    master_fd = None
    os.close(fd)

    if not os.path.isfile(staged_passwd) or os.path.getsize(staged_passwd) == 0:
        raise RuntimeError("Файл паролей Mosquitto не создан")

    os.chown(staged_passwd, 0, 0)
    os.chmod(staged_passwd, 0o600)

    json_file = os.fdopen(json_fd, "w", encoding="utf-8")
    json_fd = -1

    with json_file as file:
        json.dump(
            {"username": username, "password": password},
            file,
            ensure_ascii=False,
            indent=2
        )
        file.write("\n")
        file.flush()
        os.fsync(file.fileno())
    os.chown(staged_json, 0, 0)
    os.chmod(staged_json, 0o600)

    os.link(staged_passwd, passwd_path)
    passwd_installed = True
    os.unlink(staged_passwd)

    config_installed = False

    try:
        os.link(staged_json, config_path)
        config_installed = True
        os.unlink(staged_json)
    except Exception:
        if config_installed:
            os.unlink(config_path)
        if passwd_installed:
            os.unlink(passwd_path)
            passwd_installed = False
        raise

    print("MQTT-учётные данные успешно созданы.")
    print("Файл конфигурации: " + config_path)
    print("Файл паролей Mosquitto: " + passwd_path)
    print("Права доступа: каталог 700, файлы 600")

except Exception as exc:
    if passwd_installed and os.path.exists(passwd_path):
        os.unlink(passwd_path)
    raise SystemExit("Не удалось создать MQTT credentials: " + str(exc))

finally:
    if pid is not None:
        try:
            os.kill(pid, 9)
            os.waitpid(pid, 0)
        except OSError:
            pass

    for fd_name in ("master_fd", "passwd_fd", "json_fd"):
        fd = locals()[fd_name]
        if fd is not None and fd >= 0:
            try:
                os.close(fd)
            except OSError as cleanup_error:
                print(
                    "Предупреждение: не удалось закрыть дескриптор: "
                    + str(cleanup_error),
                    file=sys.stderr
                )

    for temporary in (staged_passwd, staged_json):
        if temporary is not None:
            try:
                os.unlink(temporary)
            except FileNotFoundError:
                pass
            except OSError as cleanup_error:
                print(
                    "Предупреждение: не удалось удалить временный файл "
                    + temporary + ": " + str(cleanup_error),
                    file=sys.stderr
                )

    password = None
    password_confirm = None
PYTHON
    then
        error "Создание MQTT-учётных данных не завершено."
        return 1
    fi

    info "Первичная настройка MQTT завершена."
    return 0
}

mosquitto_recover_passwd_from_json() {
    echo
    echo "========== ВОССТАНОВЛЕНИЕ MQTT PASSWD =========="

    if ! command -v mosquitto_passwd >/dev/null 2>&1; then
        error "mosquitto_passwd не найден."
        return 1
    fi

    if ! python3 - "$MQTT_CONFIG" "$MOSQUITTO_PASSWD" <<'PYTHON'
import json
import os
import pty
import select
import shutil
import stat
import sys
import tempfile
import time

config_path, passwd_path = sys.argv[1:3]
config_dir = os.path.dirname(config_path)
passwd_dir = os.path.dirname(passwd_path)

def read_secure_file(path, description):
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
    fd = os.open(path, flags)

    try:
        info = os.fstat(fd)

        if not stat.S_ISREG(info.st_mode):
            raise RuntimeError(description + ": не обычный файл")

        if (info.st_uid, info.st_gid, stat.S_IMODE(info.st_mode)) != (0, 0, 0o600):
            raise RuntimeError(description + ": требуются root:root и права 600")

        with os.fdopen(fd, "rb") as file:
            fd = -1
            return file.read(), info
    finally:
        if fd >= 0:
            os.close(fd)

staged_passwd = None
backup_dir = None
backup_root = None
backup_root_created = False
backup_completed = False
pid = None
master_fd = None

try:
    dir_info = os.lstat(config_dir)

    if not stat.S_ISDIR(dir_info.st_mode):
        raise RuntimeError("Каталог MQTT не является обычным каталогом")

    if (dir_info.st_uid, dir_info.st_gid, stat.S_IMODE(dir_info.st_mode)) != (0, 0, 0o700):
        raise RuntimeError("Для каталога MQTT требуются root:root и права 700")

    config_data, _ = read_secure_file(config_path, "mqtt.json")
    passwd_data, original_info = read_secure_file(passwd_path, "Mosquitto passwd")

    try:
        config = json.loads(config_data)
    except json.JSONDecodeError as exc:
        raise RuntimeError("Некорректный mqtt.json: " + str(exc))

    if not isinstance(config, dict):
        raise RuntimeError("mqtt.json должен содержать JSON-объект")

    username = config.get("username")
    password = config.get("password")

    if not isinstance(username, str) or not username or ":" in username or "\n" in username or "\r" in username:
        raise RuntimeError("Некорректный MQTT username")

    if not isinstance(password, str) or not password or "\n" in password or "\r" in password:
        raise RuntimeError("Некорректный MQTT password")

    users = []
    for line in passwd_data.splitlines():
        if b":" in line:
            users.append(line.split(b":", 1)[0].decode("utf-8"))

    if username in users:
        raise RuntimeError("Пользователь уже присутствует в passwd. Восстановление не требуется")

    print()
    print("В mqtt.json найден пользователь:", username)
    print("В Mosquitto passwd этот пользователь отсутствует.")
    with open("/dev/tty", "r") as terminal:
        print("Восстановить запись? [y/N]: ", end="", flush=True)
        answer = terminal.readline().strip().lower()

    if answer not in ("y", "yes", "д", "да"):
        raise RuntimeError("Операция отменена пользователем")

    fd, staged_passwd = tempfile.mkstemp(prefix=".passwd-recovery-", dir=passwd_dir)

    with os.fdopen(fd, "wb") as file:
        file.write(passwd_data)
        file.flush()
        os.fsync(file.fileno())

    os.chown(staged_passwd, 0, 0)
    os.chmod(staged_passwd, 0o600)

    pid, master_fd = pty.fork()

    if pid == 0:
        os.execvp(
            "mosquitto_passwd",
            ["mosquitto_passwd", staged_passwd, username]
        )

    buffer = b""
    sent_first = False
    sent_second = False
    deadline = time.monotonic() + 30
    child_status = None

    while time.monotonic() < deadline:
        ready, _, _ = select.select([master_fd], [], [], 0.5)

        if ready:
            try:
                chunk = os.read(master_fd, 4096)
            except OSError:
                chunk = b""

            if chunk:
                buffer += chunk
                lower = buffer.lower()

                if not sent_first and b"password:" in lower:
                    os.write(master_fd, password.encode("utf-8") + b"\n")
                    sent_first = True
                    buffer = b""

                elif sent_first and not sent_second and b"password:" in lower:
                    os.write(master_fd, password.encode("utf-8") + b"\n")
                    sent_second = True
                    buffer = b""

        waited, status = os.waitpid(pid, os.WNOHANG)
        if waited == pid:
            child_status = status
            pid = None
            break

    if pid is not None:
        os.kill(pid, 9)
        os.waitpid(pid, 0)
        pid = None
        raise RuntimeError("Истекло время ожидания mosquitto_passwd")

    if child_status is None or not os.WIFEXITED(child_status) or os.WEXITSTATUS(child_status) != 0:
        raise RuntimeError("mosquitto_passwd завершился с ошибкой")

    if not sent_first or not sent_second:
        raise RuntimeError("Не удалось выполнить интерактивный ввод пароля")

    os.close(master_fd)
    master_fd = None

    with open(staged_passwd, "rb+") as file:
        updated_data = file.read()
        os.fsync(file.fileno())

    updated_users = [
        line.split(b":", 1)[0].decode("utf-8")
        for line in updated_data.splitlines()
        if b":" in line
    ]

    if username not in updated_users:
        raise RuntimeError("Временный passwd не содержит восстановленного пользователя")

    if len(updated_users) != len(users) + 1 or not all(user in updated_users for user in users):
        raise RuntimeError("Состав пользователей изменился неожиданным образом")

    os.chown(staged_passwd, 0, 0)
    os.chmod(staged_passwd, 0o600)

    backup_root = os.path.join(config_dir, "backup")

    if os.path.lexists(backup_root):
        backup_info = os.lstat(backup_root)
        if not stat.S_ISDIR(backup_info.st_mode) or stat.S_ISLNK(backup_info.st_mode):
            raise RuntimeError("Каталог резервных копий небезопасен")
        if (backup_info.st_uid, backup_info.st_gid) != (0, 0):
            raise RuntimeError("Каталог резервных копий должен принадлежать root:root")
        os.chmod(backup_root, 0o700)
    else:
        os.mkdir(backup_root, 0o700)
        os.chown(backup_root, 0, 0)
        backup_root_created = True

    backup_dir = tempfile.mkdtemp(
        prefix="mqtt-credentials-",
        dir=backup_root
    )
    os.chown(backup_dir, 0, 0)
    os.chmod(backup_dir, 0o700)

    backup_path = os.path.join(backup_dir, "passwd")

    backup_fd = os.open(
        backup_path,
        os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0),
        0o600
    )

    with os.fdopen(backup_fd, "wb") as file:
        file.write(passwd_data)
        file.flush()
        os.fsync(file.fileno())

    os.chown(backup_path, 0, 0)
    os.chmod(backup_path, 0o600)

    backup_fd = os.open(
        backup_path,
        os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
    )
    try:
        os.fsync(backup_fd)
    finally:
        os.close(backup_fd)

    for directory in (backup_dir, backup_root, config_dir):
        directory_fd = os.open(
            directory,
            os.O_RDONLY
            | getattr(os, "O_DIRECTORY", 0)
            | getattr(os, "O_NOFOLLOW", 0)
        )
        try:
            os.fsync(directory_fd)
        finally:
            os.close(directory_fd)

    backup_completed = True

    current_fd = os.open(
        passwd_path,
        os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
    )
    try:
        current_info = os.fstat(current_fd)

        if (
            not stat.S_ISREG(current_info.st_mode)
            or current_info.st_dev != original_info.st_dev
            or current_info.st_ino != original_info.st_ino
            or current_info.st_size != original_info.st_size
            or current_info.st_mtime_ns != original_info.st_mtime_ns
            or (current_info.st_uid, current_info.st_gid) != (0, 0)
            or stat.S_IMODE(current_info.st_mode) != 0o600
        ):
            raise RuntimeError("Исходный passwd изменился во время операции")

        with os.fdopen(os.dup(current_fd), "rb") as current_file:
            if current_file.read() != passwd_data:
                raise RuntimeError("Содержимое исходного passwd изменилось")
    finally:
        os.close(current_fd)

    directory_fd = os.open(
        passwd_dir,
        os.O_RDONLY | getattr(os, "O_DIRECTORY", 0)
    )
    replaced = False

    try:
        os.fsync(directory_fd)
        os.replace(staged_passwd, passwd_path)
        staged_passwd = None
        replaced = True

        try:
            os.fsync(directory_fd)
        except OSError as exc:
            print(
                "Предупреждение: passwd заменён, но синхронизация каталога "
                "не подтверждена: " + str(exc),
                file=sys.stderr
            )
    finally:
        try:
            os.close(directory_fd)
        except OSError as exc:
            message = (
                "Предупреждение: не удалось закрыть дескриптор каталога: "
                + str(exc)
            )
            if replaced:
                print(message, file=sys.stderr)
            else:
                raise

    print()
    print("Пользователь успешно восстановлен:", username)
    print("Остальные пользователи сохранены.")
    print("Резервная копия:", backup_path)

except Exception as exc:
    raise SystemExit("Восстановление не выполнено: " + str(exc))

finally:
    if pid is not None:
        try:
            os.kill(pid, 9)
            os.waitpid(pid, 0)
        except OSError:
            pass

    if master_fd is not None:
        try:
            os.close(master_fd)
        except OSError:
            pass

    if staged_passwd is not None:
        try:
            os.unlink(staged_passwd)
        except FileNotFoundError:
            pass

    if not backup_completed:
        if backup_dir is not None:
            try:
                shutil.rmtree(backup_dir)
            except OSError:
                pass

        if backup_root_created:
            try:
                os.rmdir(backup_root)
            except OSError:
                pass

PYTHON
    then
        error "Восстановление MQTT passwd не завершено."
        return 1
    fi

    info "Процедура восстановления завершена."
    return 0
}

mosquitto_status() {
    echo
    echo "========== СТАТУС MOSQUITTO =========="

    if command -v mosquitto >/dev/null 2>&1; then
        info "Mosquitto: $(mosquitto -h 2>&1 | head -1)"
    else
        error "Mosquitto не установлен."
    fi

    if command -v mosquitto_passwd >/dev/null 2>&1; then
        info "mosquitto_passwd: доступен"
    else
        error "mosquitto_passwd: не найден"
    fi

    if systemctl is-enabled --quiet mosquitto 2>/dev/null; then
        info "Автозапуск: включён"
    else
        warn "Автозапуск: выключен"
    fi

    if systemctl is-active --quiet mosquitto; then
        info "Служба: работает"
    else
        error "Служба: не работает"
    fi

    if [[ -f "$MQTT_CONFIG" ]]; then
        python3 - "$MQTT_CONFIG" <<'PY'
import json
import sys

try:
    with open(sys.argv[1]) as f:
        data = json.load(f)

    username = data.get("username")
    password = data.get("password")

    print(f"MQTT JSON: пользователь={username or 'не задан'}")
    print(f"MQTT JSON: пароль={'задан' if password else 'не задан'}")
except Exception as exc:
    print(f"MQTT JSON: ошибка чтения ({exc})")
PY
    else
        warn "MQTT JSON: файл отсутствует"
    fi

    if [[ -f "$MOSQUITTO_PASSWD" ]]; then
        local users
        users="$(cut -d: -f1 "$MOSQUITTO_PASSWD")"
        info "Пользователи Mosquitto: ${users//$'\n'/, }"
    else
        warn "Файл паролей Mosquitto отсутствует"
    fi

    if [[ -f "$MOSQUITTO_JETHUB_CONFIG" ]]; then
        info "Конфигурация JetHub: найдена"

        echo
        echo "--- Настройки JetHub ---"
        grep -E '^[[:space:]]*(per_listener_settings|listener|allow_anonymous|password_file)' \
            "$MOSQUITTO_JETHUB_CONFIG" || true
    else
        warn "Конфигурация JetHub не найдена"
    fi

    echo
    echo "--- MQTT listeners ---"
    if command -v ss >/dev/null 2>&1; then
        ss -lntp 2>/dev/null | grep ':1883' || warn "Порт 1883 не прослушивается"
    fi

    echo
    echo "--- Docker network ---"
    if command -v docker >/dev/null 2>&1; then
        docker network inspect node-red_default \
            --format 'Gateway: {{range .IPAM.Config}}{{.Gateway}}{{end}}' \
            2>/dev/null || warn "Сеть node-red_default не найдена"
    else
        warn "Docker не установлен"
    fi

    echo
    echo "--- Зависимость systemd ---"
    if [[ -f /etc/systemd/system/mosquitto.service.d/node-red-compose.conf ]]; then
        cat /etc/systemd/system/mosquitto.service.d/node-red-compose.conf
    else
        warn "Drop-in node-red-compose.conf отсутствует"
    fi
}

mosquitto_check_config() {
    echo
    echo "========== ПРОВЕРКА КОНФИГУРАЦИИ MOSQUITTO =========="

    local failed=0

    if [[ -f "$MOSQUITTO_CONFIG" ]]; then
        info "Найден: $MOSQUITTO_CONFIG"
    else
        error "Отсутствует основной конфигурационный файл: $MOSQUITTO_CONFIG"
        failed=1
    fi

    if [[ -f "$MOSQUITTO_JETHUB_CONFIG" ]]; then
        info "Найден: $MOSQUITTO_JETHUB_CONFIG"
    else
        warn "Дополнительная конфигурация JetHub ещё не создана: $MOSQUITTO_JETHUB_CONFIG"
    fi

    if [[ -f "$MQTT_CONFIG" && -f "$MOSQUITTO_PASSWD" ]]; then
        if python3 - "$MQTT_CONFIG" "$MOSQUITTO_PASSWD" <<'PY'
import json
import os
import stat
import sys

config_path, passwd_path = sys.argv[1:3]
directory = os.path.dirname(config_path)

dir_stat = os.lstat(directory)

if not stat.S_ISDIR(dir_stat.st_mode):
    raise SystemExit("Каталог MQTT-конфигурации не является обычным каталогом")

if (dir_stat.st_uid, dir_stat.st_gid, stat.S_IMODE(dir_stat.st_mode)) != (0, 0, 0o700):
    raise SystemExit("Небезопасные права каталога MQTT-конфигурации")

def read_secure_file(path, description):
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
    fd = os.open(path, flags)

    try:
        file_stat = os.fstat(fd)

        if not stat.S_ISREG(file_stat.st_mode):
            raise RuntimeError(description + ": не является обычным файлом")

        if (file_stat.st_uid, file_stat.st_gid, stat.S_IMODE(file_stat.st_mode)) != (0, 0, 0o600):
            raise RuntimeError(description + ": требуются владелец root:root и права 600")

        with os.fdopen(fd, "r", encoding="utf-8") as file:
            fd = -1
            return file.read()
    finally:
        if fd >= 0:
            os.close(fd)

try:
    config_data = read_secure_file(config_path, "mqtt.json")
    passwd_data = read_secure_file(passwd_path, "Mosquitto passwd")
except (OSError, RuntimeError) as exc:
    raise SystemExit(str(exc))

try:
    data = json.loads(config_data)
except json.JSONDecodeError as exc:
    raise SystemExit("Некорректный JSON: " + str(exc))

if not isinstance(data, dict):
    raise SystemExit("MQTT JSON должен содержать объект")

username = data.get("username")
password = data.get("password")

if not isinstance(username, str) or not username or ":" in username:
    raise SystemExit("Некорректный MQTT username")

if not isinstance(password, str) or not password:
    raise SystemExit("MQTT password отсутствует")

users = [
    line.split(":", 1)[0]
    for line in passwd_data.splitlines()
    if ":" in line
]

if username not in users:
    raise SystemExit("Пользователь из mqtt.json отсутствует в Mosquitto passwd")

print("MQTT JSON: корректен")
print("MQTT JSON и passwd: обычные файлы, владелец root:root, права 600")
print("Каталог MQTT: обычный каталог, владелец root:root, права 700")
print("MQTT username: присутствует в Mosquitto passwd")
print("Совпадение паролей: отдельно не проверялось")
PY
        then
            :
        else
            error "Проверка MQTT credentials не пройдена"
            failed=1
        fi
    else
        error "Отсутствует mqtt.json или Mosquitto passwd"
        failed=1
    fi

    if systemctl is-active --quiet mosquitto; then
        info "Mosquitto active"
    else
        error "Mosquitto не active"
        failed=1
    fi

    if (( failed == 0 )); then
        info "Базовая проверка завершена успешно."
        return 0
    fi

    error "Обнаружены проблемы конфигурации."
    return 1
}

mosquitto_install_packages() {
    echo
    echo "========== УСТАНОВКА MOSQUITTO =========="

    local missing=0
    local package

    for package in mosquitto mosquitto-clients; do
        if dpkg-query -W -f='${Status}' "$package" 2>/dev/null |
            grep -q 'install ok installed'; then
            info "$package: уже установлен"
        else
            warn "$package: требуется установка"
            missing=1
        fi
    done

    if (( missing != 0 )); then
        if ! confirm_action "Установить необходимые пакеты Mosquitto?"; then
            info "Установка отменена."
            return 0
        fi

        require_command apt-get || return 1

        if ! apt-get update; then
            error "Не удалось обновить список пакетов."
            return 1
        fi

        if ! apt-get install -y mosquitto mosquitto-clients; then
            error "Не удалось установить пакеты Mosquitto."
            return 1
        fi
    else
        info "Все необходимые пакеты уже установлены."
    fi

    if ! systemctl enable mosquitto; then
        error "Не удалось включить автозапуск Mosquitto."
        return 1
    fi

    if ! systemctl is-active --quiet mosquitto; then
        if ! systemctl start mosquitto; then
            error "Не удалось запустить Mosquitto."
            return 1
        fi
    fi

    info "Пакеты установлены, служба включена и работает."
    return 0
}

mosquitto_apply_config() {
    echo
    echo "========== НАСТРОЙКА MOSQUITTO ДЛЯ JETHUB =========="

    local network_gateway
    local backup_dir
    local work_dir
    local config_changed=0
    local had_jethub=0
    local had_dropin=0

    local dropin_dir="/etc/systemd/system/mosquitto.service.d"
    local dropin_file="$dropin_dir/node-red-compose.conf"
    local compose_unit="/etc/systemd/system/node-red-compose.service"

    if [[ ! -f "$MOSQUITTO_CONFIG" ]] ||
       ! grep -Eq '^[[:space:]]*include_dir[[:space:]]+/etc/mosquitto/conf.d[[:space:]]*$' "$MOSQUITTO_CONFIG"; then
        error "Основная конфигурация не подключает /etc/mosquitto/conf.d."
        return 1
    fi

    if ! command -v docker >/dev/null 2>&1; then
        error "Docker не установлен."
        return 1
    fi

    network_gateway="$(
        docker network inspect node-red_default \
            --format '{{range .IPAM.Config}}{{.Gateway}}{{end}}' 2>/dev/null
    )" || {
        error "Docker-сеть node-red_default не найдена."
        return 1
    }

    if [[ "$network_gateway" != "172.18.0.1" ]]; then
        error "Неожиданный gateway Docker-сети: $network_gateway"
        warn "Ожидается 172.18.0.1. Конфигурация не изменена."
        return 1
    fi

    if [[ ! -f "$compose_unit" ]]; then
        error "Не найден $compose_unit"
        return 1
    fi

    if ! systemctl is-enabled --quiet node-red-compose.service; then
        error "node-red-compose.service не включён в автозагрузку."
        return 1
    fi

    if ! systemctl is-active --quiet node-red-compose.service; then
        error "node-red-compose.service не активен."
        return 1
    fi

    work_dir="$(mktemp -d)" || return 1

    cat > "$work_dir/jethub.conf" <<'EOF'
per_listener_settings false

listener 1883 127.0.0.1

allow_anonymous false
password_file /etc/mosquitto/passwd

# Dedicated listener for Node-RED Docker network
listener 1883 172.18.0.1
EOF

    cat > "$work_dir/node-red-compose.conf" <<'EOF'
[Unit]
Requires=node-red-compose.service
After=node-red-compose.service
EOF

    if [[ -f "$MOSQUITTO_JETHUB_CONFIG" ]] &&
       cmp -s "$work_dir/jethub.conf" "$MOSQUITTO_JETHUB_CONFIG"; then
        info "Конфигурация JetHub уже актуальна."
    else
        config_changed=1
        echo
        echo "--- Изменения jethub.conf ---"
        diff -u "$MOSQUITTO_JETHUB_CONFIG" "$work_dir/jethub.conf" || true
    fi

    if [[ -f "$dropin_file" ]] &&
       cmp -s "$work_dir/node-red-compose.conf" "$dropin_file"; then
        info "Systemd drop-in уже актуален."
    else
        config_changed=1
        echo
        echo "--- Изменения systemd drop-in ---"
        diff -u "$dropin_file" "$work_dir/node-red-compose.conf" || true
    fi

    if (( config_changed == 0 )); then
        info "Конфигурация уже соответствует схеме JetHub."
        rm -rf "$work_dir"
        return 0
    fi

    echo
    warn "Будут изменены настройки Mosquitto и его systemd-зависимость."
    warn "Служба Mosquitto будет перезапущена."

    if ! confirm_action "Применить показанные изменения?"; then
        info "Изменения отменены."
        rm -rf "$work_dir"
        return 0
    fi

    backup_dir="/etc/jethub-setup/backup/mosquitto-$(date '+%Y%m%d-%H%M%S')"
    mkdir -p "$backup_dir" || {
        rm -rf "$work_dir"
        return 1
    }
    chmod 700 "$backup_dir"

    if [[ -f "$MOSQUITTO_JETHUB_CONFIG" ]]; then
        cp -a "$MOSQUITTO_JETHUB_CONFIG" "$backup_dir/jethub.conf"
        had_jethub=1
    fi

    if [[ -f "$dropin_file" ]]; then
        cp -a "$dropin_file" "$backup_dir/node-red-compose.conf"
        had_dropin=1
    fi

    mkdir -p "$dropin_dir"

    if ! install -o root -g root -m 0644 \
        "$work_dir/jethub.conf" "$MOSQUITTO_JETHUB_CONFIG" ||
       ! install -o root -g root -m 0644 \
        "$work_dir/node-red-compose.conf" "$dropin_file"; then
        error "Не удалось записать конфигурацию."
        rm -rf "$work_dir"
        return 1
    fi

    systemctl daemon-reload

    if systemctl restart mosquitto &&
       systemctl is-active --quiet mosquitto; then
        info "Конфигурация применена, Mosquitto работает."
        info "Резервная копия: $backup_dir"
        rm -rf "$work_dir"
        return 0
    fi

    error "Mosquitto не запустился после изменения конфигурации."
    warn "Восстанавливаем предыдущие файлы."

    if (( had_jethub == 1 )); then
        cp -a "$backup_dir/jethub.conf" "$MOSQUITTO_JETHUB_CONFIG"
    else
        rm -f "$MOSQUITTO_JETHUB_CONFIG"
    fi

    if (( had_dropin == 1 )); then
        cp -a "$backup_dir/node-red-compose.conf" "$dropin_file"
    else
        rm -f "$dropin_file"
    fi

    systemctl daemon-reload

    if systemctl restart mosquitto &&
       systemctl is-active --quiet mosquitto; then
        warn "Предыдущая конфигурация восстановлена."
    else
        error "Не удалось восстановить работоспособность Mosquitto."
        error "Проверь журнал: journalctl -u mosquitto -n 80"
    fi

    warn "Резервная копия: $backup_dir"
    rm -rf "$work_dir"
    return 1
}

mosquitto_menu() {
    local choice

    while true; do
        clear 2>/dev/null || true

        echo "=========================================="
        echo "        MOSQUITTO MANAGEMENT"
        echo "=========================================="

        cat <<'MENU'
  1. Статус Mosquitto
  2. Проверка конфигурации
  3. Установка пакетов и включение службы
  4. Настройка MQTT-учётных данных
  5. Восстановление пользователя из mqtt.json
  6. Настройка конфигурации JetHub

  0. Назад

MENU

        read -r -p "Выбери пункт: " choice

        case "$choice" in
            1) mosquitto_status; pause_menu ;;
            2) mosquitto_check_config || true; pause_menu ;;
            3) mosquitto_install_packages; pause_menu ;;
            4) mosquitto_setup_credentials || true; pause_menu ;;
            5) mosquitto_recover_passwd_from_json || true; pause_menu ;;
            6) mosquitto_apply_config || true; pause_menu ;;
            0) return 0 ;;
            *) warn "Неизвестный пункт меню."; pause_menu ;;
        esac
    done
}
