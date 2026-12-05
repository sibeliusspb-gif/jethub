
#!/usr/bin/env python3

import json
import logging
import signal
import time
from pathlib import Path

import paho.mqtt.client as mqtt


# Configuration
W1_PATH = Path("/sys/bus/w1/devices")
ONEWIRE_CONFIG = Path("/etc/jethub-setup/onewire.json")
MQTT_CONFIG = Path("/etc/jethub-setup/mqtt.json")

MQTT_HOST = "127.0.0.1"
MQTT_PORT = 1883

TOPIC_BASE = "jethome/1wire"
TOPIC_ONLINE = f"{TOPIC_BASE}/system/online"

POLL_INTERVAL = 5
READ_RETRIES = 3

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s %(levelname)s %(message)s",
)

log = logging.getLogger("jethub-1wire")

running = True
known_sensors = set()
last_published = {}
last_success = {}
last_online = {}
last_heartbeat = {}

TEMPERATURE_DELTA = 0.1
HEARTBEAT_INTERVAL = 60
SENSOR_TIMEOUT = 30

def stop_service(signum, frame):
    global running
    running = False


def load_mqtt_config():
    with MQTT_CONFIG.open() as f:
        return json.load(f)


def load_onewire_config():
    defaults = {
        "poll_interval": 5,
        "temperature_delta": 0.1,
        "heartbeat_interval": 60,
        "sensor_timeout": 30,
    }

    if not ONEWIRE_CONFIG.exists():
        log.warning(
            "Config %s not found, using defaults",
            ONEWIRE_CONFIG,
        )
        return defaults

    try:
        with ONEWIRE_CONFIG.open() as f:
            config = json.load(f)
    except (OSError, json.JSONDecodeError) as exc:
        raise ValueError(
            f"Cannot load 1-Wire config: {exc}"
        ) from exc

    if not isinstance(config, dict):
        raise ValueError("1-Wire config must be a JSON object")

    settings = {**defaults, **config}

    limits = {
        "poll_interval": (1, 3600),
        "temperature_delta": (0.001, 10),
        "heartbeat_interval": (10, 86400),
        "sensor_timeout": (5, 3600),
    }

    for name, (minimum, maximum) in limits.items():
        value = settings[name]

        if (
            isinstance(value, bool)
            or not isinstance(value, (int, float))
            or not minimum <= value <= maximum
        ):
            raise ValueError(
                f"Invalid {name}: {value}. "
                f"Allowed range: {minimum}..{maximum}"
            )

    if settings["sensor_timeout"] < settings["poll_interval"]:
        raise ValueError(
            "sensor_timeout must be >= poll_interval"
        )

    return settings


def read_temperature(sensor_id):
    path = W1_PATH / sensor_id / "w1_slave"

    for attempt in range(READ_RETRIES):
        try:
            lines = path.read_text().splitlines()

            if len(lines) < 2:
                raise ValueError("Incomplete sensor response")

            if not lines[0].strip().endswith("YES"):
                raise ValueError("CRC check failed")

            marker = "t="
            if marker not in lines[1]:
                raise ValueError("Temperature value missing")

            raw = int(lines[1].split(marker, 1)[1])
            temperature = raw / 1000.0

            if not -55 <= temperature <= 125:
                raise ValueError(f"Invalid temperature: {temperature}")

            return temperature

        except Exception as exc:
            if attempt == READ_RETRIES - 1:
                log.warning("%s: cannot read temperature: %s", sensor_id, exc)
            else:
                time.sleep(0.2)

    return None


def publish(client, topic, payload):
    if not client.is_connected():
        return False

    result = client.publish(
        topic,
        payload=str(payload),
        qos=1,
        retain=True,
    )

    if result.rc != mqtt.MQTT_ERR_SUCCESS:
        log.error("MQTT publish failed: %s", topic)
        return False

    return True


def on_connect(client, userdata, flags, reason_code, properties):
    if getattr(reason_code, "is_failure", False):
        log.error("MQTT connection failed: %s", reason_code)
        return

    log.info("Connected to MQTT broker")
    publish(client, TOPIC_ONLINE, "online")


def on_disconnect(client, userdata, disconnect_flags, reason_code, properties):
    log.warning("Disconnected from MQTT: %s", reason_code)


def discover_sensors():
    if not W1_PATH.exists():
        return set()

    return {
        path.name
        for path in W1_PATH.glob("28-*")
        if (path / "w1_slave").exists()
    }


def process_sensors(client):
    global known_sensors

    now = time.monotonic()
    current_sensors = discover_sensors()

    # Newly detected sensors
    for sensor_id in sorted(current_sensors - known_sensors):
        log.info("Discovered DS18B20: %s", sensor_id)

        publish(
            client,
            f"{TOPIC_BASE}/{sensor_id}/online",
            "online",
        )
        last_online[sensor_id] = True

    # Sensors removed from 1-Wire bus
    for sensor_id in sorted(known_sensors - current_sensors):
        log.warning("Sensor disconnected: %s", sensor_id)

        publish(
            client,
            f"{TOPIC_BASE}/{sensor_id}/online",
            "offline",
        )
        last_online[sensor_id] = False

    known_sensors = current_sensors

    for sensor_id in sorted(current_sensors):
        temperature = read_temperature(sensor_id)

        if temperature is None:
            last_success.setdefault(sensor_id, now)

            if now - last_success[sensor_id] >= SENSOR_TIMEOUT:
                if last_online.get(sensor_id) is not False:
                    publish(
                        client,
                        f"{TOPIC_BASE}/{sensor_id}/online",
                        "offline",
                    )
                    last_online[sensor_id] = False
                    log.warning("%s: sensor offline", sensor_id)
            continue

        last_success[sensor_id] = now

        if last_online.get(sensor_id) is not True:
            publish(
                client,
                f"{TOPIC_BASE}/{sensor_id}/online",
                "online",
            )
            last_online[sensor_id] = True

        previous = last_published.get(sensor_id)
        heartbeat_due = (
            now - last_heartbeat.get(sensor_id, 0)
            >= HEARTBEAT_INTERVAL
        )

        changed = (
            previous is None
            or abs(temperature - previous) >= TEMPERATURE_DELTA
        )

        if changed or heartbeat_due:
            topic = f"{TOPIC_BASE}/{sensor_id}/temperature"

            if publish(client, topic, f"{temperature:.3f}"):
                last_published[sensor_id] = temperature
                last_heartbeat[sensor_id] = now

                log.info(
                    "%s: %.3f °C%s",
                    sensor_id,
                    temperature,
                    " (changed)" if changed else " (heartbeat)",
                )



def main():

    global POLL_INTERVAL
    global TEMPERATURE_DELTA
    global HEARTBEAT_INTERVAL
    global SENSOR_TIMEOUT

    settings = load_onewire_config()

    POLL_INTERVAL = settings["poll_interval"]
    TEMPERATURE_DELTA = settings["temperature_delta"]
    HEARTBEAT_INTERVAL = settings["heartbeat_interval"]
    SENSOR_TIMEOUT = settings["sensor_timeout"]

    log.info("1-Wire settings: %s", settings)

    config = load_mqtt_config()

    client = mqtt.Client(
        callback_api_version=mqtt.CallbackAPIVersion.VERSION2,
        client_id="jethub-1wire",
        protocol=mqtt.MQTTv311,
    )

    client.username_pw_set(
        config["username"],
        config["password"],
    )

    client.will_set(
        TOPIC_ONLINE,
        payload="offline",
        qos=1,
        retain=True,
    )

    client.on_connect = on_connect
    client.on_disconnect = on_disconnect

    log.info("Starting JetHome 1-Wire MQTT service")

    client.connect(MQTT_HOST, MQTT_PORT, keepalive=30)
    client.loop_start()

    try:
        while running:
            if client.is_connected():
                process_sensors(client)

            time.sleep(POLL_INTERVAL)

    finally:
        if client.is_connected():
            publish(client, TOPIC_ONLINE, "offline")
            client.disconnect()

        client.loop_stop()
        log.info("1-Wire MQTT service stopped")


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, stop_service)
    signal.signal(signal.SIGINT, stop_service)
    main()
