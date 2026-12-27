pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Bluetooth
import Quickshell.Io
import qs.modules.common

Singleton {
    id: root

    property var lamzuDevices: []
    property var headsetDevices: []

    function normalizedDeviceName(name) {
        return (name ?? "").toLowerCase()
            .replace(/\b(lamzu|steelseries|keychron)\b/g, "")
            .replace(/[^a-z0-9]/g, "");
    }

    readonly property var devices: {
        const result = [...root.lamzuDevices, ...root.headsetDevices];
        const bluetoothDevices = Bluetooth.devices.values
            .filter(device => device.connected && device.batteryAvailable
                && Number.isFinite(device.battery) && device.battery >= 0 && device.battery <= 1)
            .map(device => ({
                id: `bluetooth-${device.address ?? device.name}`,
                name: device.name ?? Translation.tr("Unknown device"),
                icon: Icons.getBluetoothDeviceMaterialSymbol(device.icon ?? ""),
                percentage: Math.round(device.battery * 100)
            }));

        for (const device of bluetoothDevices) {
            const name = root.normalizedDeviceName(device.name);
            const alreadyListed = name && result.some(existing =>
                root.normalizedDeviceName(existing.name) === name
            );
            if (!alreadyListed) result.push(device);
        }

        return result;
    }
    readonly property bool available: devices.length > 0

    function refresh() {
        if (!lamzuProcess.running) lamzuProcess.running = true;
        if (!headsetProcess.running) headsetProcess.running = true;
    }

    Component.onCompleted: refresh()

    Timer {
        interval: 60000
        repeat: true
        running: true
        onTriggered: root.refresh()
    }

    Process {
        id: lamzuProcess
        command: ["python3", `${Directories.scriptPath}/battery/read_lamzu_battery.py`]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const devices = JSON.parse(text);
                    if (!Array.isArray(devices)) throw new Error("Expected a JSON array");
                    root.lamzuDevices = devices;
                } catch (error) {
                    root.lamzuDevices = [];
                    console.warn(`[PeripheralBatteries] Could not parse Lamzu battery data: ${error}`);
                }
            }
        }
        stderr: StdioCollector {
            onStreamFinished: {
                if (text.trim()) console.warn(`[PeripheralBatteries] ${text.trim()}`);
            }
        }
        onExited: (exitCode, exitStatus) => {
            if (exitCode !== 0) root.lamzuDevices = [];
        }
    }

    Process {
        id: headsetProcess
        command: ["headsetcontrol", "-b", "-o", "json"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const response = JSON.parse(text);
                    const devices = [];

                    for (const device of response.devices ?? []) {
                        const percentage = Number(device.battery?.level);
                        if (device.battery?.status !== "BATTERY_AVAILABLE"
                                || !Number.isFinite(percentage) || percentage < 0 || percentage > 100)
                            continue;
                        devices.push({
                            id: `headset-${device.id_vendor}:${device.id_product}`,
                            name: `${device.vendor} ${device.product}`,
                            icon: "headphones",
                            percentage
                        });
                    }

                    root.headsetDevices = devices;
                } catch (error) {
                    root.headsetDevices = [];
                    console.warn(`[PeripheralBatteries] Could not parse HeadsetControl data: ${error}`);
                }
            }
        }
        stderr: StdioCollector {
            onStreamFinished: {
                if (text.trim()) console.warn(`[PeripheralBatteries] ${text.trim()}`);
            }
        }
        onExited: (exitCode, exitStatus) => {
            if (exitCode !== 0) root.headsetDevices = [];
        }
    }
}
