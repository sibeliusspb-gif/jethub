#!/usr/bin/env bash

set -Eeuo pipefail

REPO_OWNER="sibeliusspb-gif"
REPO_NAME="jethub"
REPO_BRANCH="main"

PROJECT_DIR="/root/projects/jethub"
PROJECT_PARENT="/root/projects"
ARCHIVE_URL="https://github.com/${REPO_OWNER}/${REPO_NAME}/archive/refs/heads/${REPO_BRANCH}.tar.gz"

echo
echo "========== JETHOME SETUP BOOTSTRAP =========="

if [[ "${EUID}" -ne 0 ]]; then
    echo "ОШИБКА: запусти скрипт от root."
    echo "Пример:"
    echo "curl -fsSL https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/${REPO_BRANCH}/bootstrap.sh | sudo bash"
    exit 1
fi

for cmd in curl tar mktemp; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "ОШИБКА: необходимая команда не найдена: $cmd"
        exit 1
    fi
done

if [[ -e "$PROJECT_DIR" ]]; then
    echo "ОШИБКА: каталог проекта уже существует:"
    echo "$PROJECT_DIR"
    echo "Существующие файлы не изменены."
    exit 1
fi

mkdir -p "$PROJECT_PARENT"

TEMP_DIR="$(mktemp -d "$PROJECT_PARENT/.jethub-bootstrap.XXXXXX")"
trap 'rm -rf "$TEMP_DIR"' EXIT

echo
echo "[1/4] Загрузка проекта с GitHub..."

curl -fL --retry 3 --retry-delay 2 \
    "$ARCHIVE_URL" \
    -o "$TEMP_DIR/project.tar.gz"

echo
echo "[2/4] Распаковка проекта..."

mkdir "$TEMP_DIR/source"

tar -xzf "$TEMP_DIR/project.tar.gz" \
    -C "$TEMP_DIR/source" \
    --strip-components=1

if [[ ! -f "$TEMP_DIR/source/install.sh" ||
      ! -f "$TEMP_DIR/source/modules/common.sh" ]]; then
    echo "ОШИБКА: архив не содержит необходимые файлы установщика."
    exit 1
fi

echo
echo "[3/4] Установка файлов..."

mv "$TEMP_DIR/source" "$PROJECT_DIR"
chmod +x "$PROJECT_DIR/install.sh"

echo
echo "[4/4] Запуск установщика..."

if [[ ! -r /dev/tty ]]; then
    echo "ОШИБКА: интерактивный терминал недоступен."
    echo "Запусти Bootstrap из интерактивной консоли."
    exit 1
fi

cd "$PROJECT_DIR"
bash ./install.sh </dev/tty
