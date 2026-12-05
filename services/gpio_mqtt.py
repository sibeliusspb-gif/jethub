
#!/usr/bin/env python3

import json
import logging
import signal
import sys
import time
from pathlib import Path

import paho.mqtt.client as mqtt


# ============================================================
# JetHome JetHub D1p J110 HW rev.2
# GPIO backend: existing sysfs GPIO
# IMPORTANT: no export, unexport or direction changes.
# ============================================================

GPIO_PATH = Path("/sys/class/gpio")

INPUTS = {
    1: 558,
    2: 557,
    3: 556,
    4: 555,
}

RELAYS = {
    1: 542,
    2: 541,
    3: 540,
}

MQTT_HOST = "127.0.0.1"
MQTT_PORT = 1883
MQTT_CLIENT_ID = "jethub-gpio-mqtt"

TOPIC_INPUT = "jethome/inputs/{}/state"
TOPIC_RELAY_SET = "jethome/relays/{}/set"
TOPIC_RELAY_STATE = "jethome/relays/{}/state"
TOPIC_ONLINE = "jethome/system/online"

POLL_INTERVAL = 0.02
DEBOUNCE_TIME = 0.04

LOG_FORMAT = "%(asctime)s [%(levelname)s] %(message)s"

logging.basicConfig(
    level=logging.INFO,
    format=LOG_FORMAT,
    handlers=[logging.StreamHandler(sys.stdout)],
)

log = logging.getLogger("jethub-gpio")

running = True


def gpio_read(number):
    path = GPIO_PATH / f"gpio{number}" / "value"

    try:
        value = path.read_text().strip()
        if value not in ("0", "1"):
            raise ValueError(f"Unexpected GPIO value: {value}")
        return int(value)
    except Exception:
        log.exception("Cannot read GPIO%d", number)
        return None


def gpio_write(number, value):
    path = GPIO_PATH / f"gpio{number}" / "value"

    try:
        with path.open("w") as gpio:
            gpio.write(str(value))

        return True

    except Exception:
        log.exception("Cannot write GPIO%d", number)
        return False


def publish(client, topic, value):
    if not client.is_connected():
        return

    result = client.publish(
        topic,
        payload=str(value),
        qos=1,
        retain=True,
    )

    if result.rc != mqtt.MQTT_ERR_SUCCESS:
        log.error("MQTT publish failed: %s", topic)


def publish_current_states(client):
    """
    Read current GPIO states and publish them.
    This function NEVER writes to GPIO.
    """

    log.info("Publishing current GPIO states")

    for number, gpio in INPUTS.items():
        value = gpio_read(gpio)

        if value is not None:
            publish(
                client,
                TOPIC_INPUT.format(number),
                value,
            )

    for number, gpio in RELAYS.items():
        value = gpio_read(gpio)

        if value is not None:
            publish(
                client,
                TOPIC_RELAY_STATE.format(number),
                value,
            )


def parse_payload(payload):
    value = payload.decode("utf-8", errors="ignore").strip().lower()

    if value in ("1", "on", "true"):
        return 1

    if value in ("0", "off", "false"):
        return 0

    return None


def on_connect(client, userdata, flags, reason_code, properties):
    if getattr(reason_code, "is_failure", False):
        log.error("MQTT connection failed: %s", reason_code)
        return

    log.info("Connected to MQTT broker")

    client.subscribe(
        [
            (TOPIC_RELAY_SET.format(number), 1)
            for number in RELAYS
        ]
    )

    publish(client, TOPIC_ONLINE, "online")

    # Read and publish states. Never initialize or toggle GPIO.
    publish_current_states(client)


def on_disconnect(client, userdata, disconnect_flags, reason_code, properties):
    log.warning("Disconnected from MQTT: %s", reason_code)


def on_message(client, userdata, message):
    if message.retain:
        log.warning(
            "Ignoring retained command: %s",
            message.topic,
        )
        return

    number = None

    for relay in RELAYS:
        if message.topic == TOPIC_RELAY_SET.format(relay):
            number = relay
            break

    if number is None:
        return

    value = parse_payload(message.payload)

    if value is None:
        log.warning(
            "Invalid command for relay %d: %r",
            number,
            message.payload,
        )
        return

    gpio = RELAYS[number]

    log.info(
        "Relay %d command: GPIO%d = %d",
        number,
        gpio,
        value,
    )

    if gpio_write(gpio, value):
        actual = gpio_read(gpio)

        if actual is not None:
            publish(
                client,
                TOPIC_RELAY_STATE.format(number),
                actual,
            )


def signal_handler(signum, frame):
    global running
    running = False


def main():
    log.info("Starting JetHome GPIO → MQTT service")
    log.info("Hardware profile: J110 HW rev.2")

    # Check that all expected GPIO files already exist.
    # Do not export or initialize any GPIO.
    for number in list(INPUTS.values()) + list(RELAYS.values()):
        path = GPIO_PATH / f"gpio{number}" / "value"

        if not path.exists():
            log.error("GPIO file not found: %s", path)
            return 1

    try:
        credentials = json.loads(
            Path("/etc/jethub-setup/mqtt.json").read_text()
        )
        mqtt_username = credentials["username"]
        mqtt_password = credentials["password"]

        if not mqtt_username or not mqtt_password:
            raise ValueError("MQTT username/password is empty")

    except Exception:
        log.exception("Cannot load MQTT credentials")
        return 1

    client = mqtt.Client(
        callback_api_version=mqtt.CallbackAPIVersion.VERSION2,
        client_id=MQTT_CLIENT_ID,
        protocol=mqtt.MQTTv311,
    )

    client.username_pw_set(mqtt_username, mqtt_password)

    client.will_set(
        TOPIC_ONLINE,
        payload="offline",
        qos=1,
        retain=True,
    )

    client.on_connect = on_connect
    client.on_disconnect = on_disconnect
    client.on_message = on_message

    signal.signal(signal.SIGTERM, signal_handler)
    signal.signal(signal.SIGINT, signal_handler)

    try:
        client.connect_async(
            MQTT_HOST,
            MQTT_PORT,
            keepalive=30,
        )

        client.loop_start()

        input_states = {}
        input_candidates = {}
        candidate_since = {}

        # Initial read only. No GPIO writes.
        for number, gpio in INPUTS.items():
            value = gpio_read(gpio)

            input_states[number] = value
            input_candidates[number] = value
            candidate_since[number] = time.monotonic()

        while running:
            now = time.monotonic()

            for number, gpio in INPUTS.items():
                value = gpio_read(gpio)

                if value is None:
                    continue

                if value != input_candidates[number]:
                    input_candidates[number] = value
                    candidate_since[number] = now
                    continue

                if (
                    value != input_states[number]
                    and now - candidate_since[number] >= DEBOUNCE_TIME
                ):
                    input_states[number] = value

                    log.info(
                        "Input %d changed: %d",
                        number,
                        value,
                    )

                    publish(
                        client,
                        TOPIC_INPUT.format(number),
                        value,
                    )

            time.sleep(POLL_INTERVAL)

    except Exception:
        log.exception("Service error")
        return 1

    finally:
        if client.is_connected():
            publish(client, TOPIC_ONLINE, "offline")

        client.disconnect()
        client.loop_stop()

        log.info("GPIO → MQTT service stopped")

    return 0


if __name__ == "__main__":
    sys.exit(main())
