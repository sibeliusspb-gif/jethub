#!/usr/bin/env python3

import json
import os
import sys
import uuid
from pathlib import Path


MQTT_CONFIG = Path("/etc/jethub-setup/mqtt.json")


def make_id():
    return uuid.uuid4().hex[:16]


def node(node_type, tab, x, y, **kwargs):
    return {
        "id": make_id(),
        "type": node_type,
        "z": tab,
        "x": x,
        "y": y,
        "wires": [],
        **kwargs,
    }


def main():
    with MQTT_CONFIG.open("r", encoding="utf-8") as file:
        mqtt = json.load(file)

    username = mqtt.get("username")
    password = mqtt.get("password")

    if not isinstance(username, str) or not username:
        raise ValueError("MQTT username is missing")

    if not isinstance(password, str) or not password:
        raise ValueError("MQTT password is missing")

    broker_id = make_id()
    devices_tab = make_id()
    diagnostics_tab = make_id()

    flows = [
        {
            "id": devices_tab,
            "type": "tab",
            "label": "JetHub — Устройства",
            "disabled": False,
            "info": "Физические входы, реле и датчики JetHub.",
            "env": [],
        },
        {
            "id": diagnostics_tab,
            "type": "tab",
            "label": "JetHub — Диагностика",
            "disabled": False,
            "info": "Доступность служб и оборудования JetHub.",
            "env": [],
        },
        {
            "id": broker_id,
            "type": "mqtt-broker",
            "name": "JetHub MQTT",
            "broker": os.environ.get("NODE_RED_MQTT_HOST", "host.docker.internal"),
            "port": "1883",
            "clientid": "",
            "autoConnect": True,
            "usetls": False,
            "protocolVersion": "4",
            "keepalive": "60",
            "cleansession": True,
            "autoUnsubscribe": True,
            "birthTopic": "",
            "birthQos": "0",
            "birthPayload": "",
            "birthMsg": {},
            "closeTopic": "",
            "closeQos": "0",
            "closePayload": "",
            "closeMsg": {},
            "willTopic": "",
            "willQos": "0",
            "willPayload": "",
            "willMsg": {},
        },
    ]

    x0 = 180
    y0 = 100
    step = 65

    # Physical inputs
    for number in range(1, 5):
        flows.append(node(
            "mqtt in", devices_tab, x0, y0 + (number - 1) * step,
            name=f"Вход {number}",
            topic=f"jethome/inputs/{number}/state",
            qos="1",
            datatype="auto-detect",
            broker=broker_id,
            nl=False,
            rap=True,
            rh=0,
        ))

    # Relay states and commands
    for number in range(1, 4):
        flows.append(node(
            "mqtt in", devices_tab, x0 + 300, y0 + (number - 1) * step,
            name=f"Реле {number} — состояние",
            topic=f"jethome/relays/{number}/state",
            qos="1",
            datatype="auto-detect",
            broker=broker_id,
            nl=False,
            rap=True,
            rh=0,
        ))

        flows.append(node(
            "mqtt out", devices_tab, x0 + 600, y0 + (number - 1) * step,
            name=f"Реле {number} — команда",
            topic=f"jethome/relays/{number}/set",
            qos="1",
            retain="false",
            broker=broker_id,
        ))

    # Universal 1-Wire topics
    for offset, topic, name in [
        (0, "jethome/1wire/+/temperature", "Температура DS18B20 (°C)"),
        (step, "jethome/1wire/+/online", "Доступность датчиков 1-Wire"),
    ]:
        flows.append(node(
            "mqtt in", devices_tab, x0 + 900, y0 + offset,
            name=name,
            topic=topic,
            qos="1",
            datatype="auto-detect",
            broker=broker_id,
            nl=False,
            rap=True,
            rh=0,
        ))

    # Diagnostics
    diagnostics = [
        ("jethome/system/online", "JetHub — доступность"),
        ("jethome/1wire/system/online", "Служба 1-Wire"),
    ]

    for index, (topic, name) in enumerate(diagnostics):
        flows.append(node(
            "mqtt in", diagnostics_tab, x0, y0 + index * step,
            name=name,
            topic=topic,
            qos="1",
            datatype="auto-detect",
            broker=broker_id,
            nl=False,
            rap=True,
            rh=0,
        ))

    result = {
        "flows": flows,
        "credentials": {
            broker_id: {
                "user": username,
                "password": password,
            }
        },
    }

    json.dump(result, sys.stdout, ensure_ascii=False, indent=2)
    sys.stdout.write("\n")


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"Ошибка генерации Node-RED Flow: {exc}", file=sys.stderr)
        sys.exit(1)
