#!/usr/bin/env python3

import fcntl
import json
import os
import sys
import time
from pathlib import Path


VENDOR_ID = 0x37B0
PRODUCT_IDS = {0x0011, 0x0015}
FEATURE_REPORT_SIZE = 65


def ioctl_request(number):
    return (3 << 30) | (FEATURE_REPORT_SIZE << 16) | (ord("H") << 8) | number


def find_control_endpoints():
    endpoints = []

    for hidraw in sorted(Path("/sys/class/hidraw").glob("hidraw*")):
        try:
            fields = dict(
                line.split("=", 1)
                for line in (hidraw / "device" / "uevent").read_text().splitlines()
                if "=" in line
            )
            _, vendor, product = fields.get("HID_ID", "").split(":")
            if int(vendor, 16) != VENDOR_ID or int(product, 16) not in PRODUCT_IDS:
                continue

            descriptor = (hidraw / "device" / "report_descriptor").read_bytes()
        except (OSError, ValueError):
            continue

        if b"\x06\xff\xff" in descriptor and b"\x95\x40\xb1\x02" in descriptor:
            endpoints.append(Path("/dev") / hidraw.name)
    return endpoints


def read_battery(path):
    fd = os.open(path, os.O_RDWR | os.O_NONBLOCK)
    try:
        request = bytearray(FEATURE_REPORT_SIZE)
        request[3] = 0x02
        request[4] = 0x02
        request[6] = 0x83
        fcntl.ioctl(fd, ioctl_request(0x06), request, True)

        time.sleep(0.1)
        response = bytearray(FEATURE_REPORT_SIZE)
        fcntl.ioctl(fd, ioctl_request(0x07), response, True)

        if response[1] != 0xA1 or response[4] != 0x02 or response[6] != 0x83:
            raise RuntimeError(f"unexpected HID response: {response[:10].hex()}")

        percentage = response[8]
        if percentage > 100:
            raise RuntimeError(f"invalid battery percentage: {percentage}")
        if percentage == 0:
            return None

        return {
            "id": "lamzu-maya",
            "name": "Lamzu Maya",
            "icon": "mouse",
            "percentage": percentage,
        }
    finally:
        os.close(fd)


def main():
    device_paths = find_control_endpoints()
    if not device_paths:
        print("[]")
        return 0

    errors = []
    for device_path in device_paths:
        try:
            device = read_battery(device_path)
        except (OSError, RuntimeError) as error:
            errors.append(f"{device_path}: {error}")
            continue

        if device:
            print(json.dumps([device]))
            return 0

    if errors:
        print(f"Lamzu Maya battery query failed: {'; '.join(errors)}", file=sys.stderr)
        return 1

    print("[]")
    return 0


if __name__ == "__main__":
    sys.exit(main())
