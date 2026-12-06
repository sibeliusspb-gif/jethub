#!/usr/bin/env python3

import json
import os
import socket
import sys
import time
import urllib.error
import urllib.parse
import urllib.request


BASE_URL = f"http://127.0.0.1:{os.environ.get('NODE_RED_PORT', '1880')}"
FLOW_GENERATOR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "node_red_flow.py")


def request(url, data=None, headers=None):
    req = urllib.request.Request(
        url,
        data=data,
        headers=headers or {},
        method="POST" if data is not None else "GET",
    )
    with urllib.request.urlopen(req, timeout=10) as response:
        return response.read()


def wait_for_node_red():
    print("Ожидание запуска Node-RED...")

    port = int(os.environ.get("NODE_RED_PORT", "1880"))

    for _ in range(60):
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=2):
                print("Node-RED доступен.")
                return
        except OSError:
            time.sleep(2)

    raise RuntimeError("Node-RED не запустился за 120 секунд")


def get_token(password):
    data = urllib.parse.urlencode({
        "client_id": "node-red-admin",
        "grant_type": "password",
        "scope": "*",
        "username": "admin",
        "password": password,
    }).encode()

    try:
        result = json.loads(request(
            BASE_URL + "/auth/token",
            data,
            {"Content-Type": "application/x-www-form-urlencoded"},
        ))
    except urllib.error.HTTPError as exc:
        if exc.code in (400, 401, 403):
            raise RuntimeError(
                "Node-RED отклонил авторизацию. Проверь пароль администратора."
            ) from None
        raise RuntimeError(
            f"Ошибка авторизации Node-RED: HTTP {exc.code}"
        ) from None

    token = result.get("access_token")
    if not token:
        raise RuntimeError("Node-RED не выдал токен авторизации")

    return token


def main():
    print("========== ПЕРВОНАЧАЛЬНАЯ НАСТРОЙКА NODE-RED ==========")

    password_line = sys.stdin.readline()

    if not password_line:
        raise ValueError("Пароль администратора не передан установщиком")

    password = password_line.removesuffix("\n")

    if not password:
        raise ValueError("Пароль не может быть пустым")

    wait_for_node_red()
    token = get_token(password)
    del password

    headers = {
        "Authorization": "Bearer " + token,
        "Node-RED-API-Version": "v2",
    }

    current = json.loads(request(
        BASE_URL + "/flows",
        headers=headers,
    ))

    if current.get("flows"):
        print("Flow уже содержит узлы. Автоматическая загрузка пропущена.")
        return

    import subprocess

    env = os.environ.copy()
    env["NODE_RED_MQTT_HOST"] = "127.0.0.1"

    generated = subprocess.run(
        [sys.executable, FLOW_GENERATOR],
        env=env,
        check=True,
        capture_output=True,
        text=True,
    )

    payload = json.loads(generated.stdout)
    payload["rev"] = current.get("rev")

    body = json.dumps(payload).encode()

    request(
        BASE_URL + "/flows",
        body,
        {
            **headers,
            "Content-Type": "application/json",
        },
    )

    print("Начальные Flow успешно загружены.")


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"Ошибка настройки Node-RED: {exc}", file=sys.stderr)
        sys.exit(1)
