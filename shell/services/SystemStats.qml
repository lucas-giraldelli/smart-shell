pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import ".."

// CPU load, free memory, die temperature and uptime - the prototype `system`
// slice (prototype/src/services/system.js simulates it). Sources: /proc/stat,
// /proc/meminfo (MemAvailable), the k10temp Tccd1 sensor (the real die
// temperature; Tctl runs hot on purpose) and /proc/uptime. With
// Config.cpu.baseMHz set, the load is Windows 11's "% Processor Utility":
// each core's busy share times its clock (cpufreq scaling_cur_freq) over the
// base clock, averaged and capped at 100 - a core boosting past base counts
// for more than one idling at a low clock.
Singleton {
    id: root

    readonly property int tickMs: 2000      // a steadier reading than the prototype TICK_MS (900)

    property real load: 0                   // %
    property int temp: 0                    // °C
    property real memFree: 0                // GiB
    property int memTotal: 0                // GiB
    property var history: Array(40).fill(0) // recent CPU load, oldest first
    property date bootedAt: new Date()

    property var lastCpu: null              // { idle, total } per stat line, by name
    property var cores: []                  // "cpu0", "cpu1", ...
    property string tempPath: ""

    function tick() {
        stat.reload();
        meminfo.reload();
        if (tempPath)
            tempFile.reload();
    }

    function onStat(text) {
        const now = {};
        for (const line of text.split("\n")) {
            if (!line.startsWith("cpu"))
                break;
            const p = line.trim().split(/\s+/);
            const f = p.slice(1).map(Number);
            now[p[0]] = { idle: f[3] + f[4], total: f.reduce((a, b) => a + b, 0) };
        }
        const names = Object.keys(now).filter(n => n !== "cpu");
        if (names.length !== cores.length)
            cores = names;
        const prev = lastCpu;
        lastCpu = now;
        if (!prev || !prev.cpu || now.cpu.total <= prev.cpu.total)
            return;
        const busy = n => {
            const dt = now[n].total - prev[n].total;
            return dt > 0 ? 1 - (now[n].idle - prev[n].idle) / dt : 0;
        };
        let value = busy("cpu") * 100;
        const base = Number((Config.cpu ?? {}).baseMHz) * 1000;
        if (base > 0 && freqs.count === names.length) {
            let sum = 0;
            for (let i = 0; i < names.length; i++) {
                const fv = freqs.objectAt(i);
                fv.reload();
                const khz = Number(fv.text());
                if (!(khz > 0) || !prev[names[i]])
                    return;
                sum += busy(names[i]) * khz / base;
            }
            value = sum / names.length * 100;
        }
        load = Math.max(0, Math.min(100, value));
        history = [...history.slice(1), load];
    }

    function onMeminfo(text) {
        const kib = key => Number((text.match(new RegExp("^" + key + ":\\s+(\\d+)", "m")) ?? [0, 0])[1]);
        const gib = 1024 * 1024;
        memTotal = Math.round(kib("MemTotal") / gib);
        memFree = kib("MemAvailable") / gib;
    }

    Timer {
        running: true
        repeat: true
        triggeredOnStart: true
        interval: root.tickMs
        onTriggered: root.tick()
    }

    FileView {
        id: stat
        path: "/proc/stat"
        onLoaded: root.onStat(text())
    }
    // each core's current clock (kHz), in /proc/stat order
    Instantiator {
        id: freqs
        model: root.cores
        delegate: FileView {
            required property string modelData
            path: "/sys/devices/system/cpu/" + modelData + "/cpufreq/scaling_cur_freq"
            blockLoading: true
        }
    }
    FileView {
        id: meminfo
        path: "/proc/meminfo"
        onLoaded: root.onMeminfo(text())
    }
    FileView {
        id: tempFile
        path: root.tempPath
        onLoaded: root.temp = Math.round(Number(text()) / 1000)
    }
    FileView {
        path: "/proc/uptime"
        onLoaded: root.bootedAt = new Date(Date.now() - Number(text().split(" ")[0]) * 1000)
    }

    // find the k10temp input labelled Tccd1
    Process {
        running: true
        command: ["sh", "-c", "for h in /sys/class/hwmon/hwmon*; do [ \"$(cat $h/name)\" = k10temp ] || continue; for l in $h/temp*_label; do [ \"$(cat $l)\" = Tccd1 ] && echo ${l%_label}_input; done; done"]
        stdout: StdioCollector {
            onStreamFinished: root.tempPath = text.trim().split("\n")[0]
        }
    }
}
