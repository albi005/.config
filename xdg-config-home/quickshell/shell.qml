pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Services.Mpris
import Quickshell.Services.SystemTray
import Quickshell.Services.UPower
import Quickshell.Wayland
import Quickshell.Widgets

ShellRoot {
    id: root

    // Catppuccin Mocha palette
    readonly property color cSurface0: "#313244"
    readonly property color cSurface1: "#45475a"
    readonly property color cOverlay0: "#6c7086"
    readonly property color cSubtext0: "#a6adc8"
    readonly property color cText: "#cdd6f4"
    readonly property color cBlue: "#89b4fa"
    readonly property color cLavender: "#b4befe"
    readonly property color cGreen: "#a6e3a1"
    readonly property color cYellow: "#f9e2af"
    readonly property color cPeach: "#fab387"
    readonly property color cRed: "#f38ba8"
    readonly property color cMauve: "#cba6f7"
    readonly property string fontMono: "Cascadia Code"
    readonly property string fontSans: "Cantarell"

    // Shared reactive state polled once across all monitors
    property string devLabel: ""
    property bool devHasRepo: false
    property bool devDirty: false
    property string nightlightState: "off"
    property int volumePct: 0
    property bool volumeMuted: false
    property int notifCount: 0
    property bool notifDnd: false

    readonly property var activePlayer: {
        const list = Mpris.players.values;
        if (!list || list.length === 0) return null;
        for (let i = 0; i < list.length; i++)
            if (list[i] && list[i].playbackState === MprisPlaybackState.Playing) return list[i];
        return list[0];
    }

    readonly property bool hasBattery: UPower.displayDevice.ready
        && UPower.displayDevice.isLaptopBattery
        && UPower.displayDevice.isPresent
    readonly property int batteryPct: Math.round(
        UPower.displayDevice.percentage > 1.0
            ? UPower.displayDevice.percentage
            : UPower.displayDevice.percentage * 100
    )
    readonly property bool batteryCharging:
        UPower.displayDevice.state === UPowerDeviceState.Charging
        || UPower.displayDevice.state === UPowerDeviceState.FullyCharged

    SystemClock { id: clock; precision: SystemClock.Minutes }

    // Live .dev / infra repo status (falls back to host status if ~/src/infra is absent)
    Process {
        id: devProc
        command: [
            "sh", "-c",
            "d=\"${INFRA_DIR:-$HOME/src/infra}\"; " +
            "if [ -d \"$d/.git\" ]; then " +
            "  b=$(git -C \"$d\" rev-parse --abbrev-ref HEAD 2>/dev/null || echo detached); " +
            "  n=$(git -C \"$d\" status --porcelain 2>/dev/null | wc -l | tr -d ' '); " +
            "  printf 'repo\\t%s\\t%s\\n' \"$b\" \"$n\"; " +
            "else printf 'host\\t%s\\t0\\n' \"$(hostname)\"; fi"
        ]
        stdout: StdioCollector {
            onStreamFinished: {
                const parts = this.text.trim().split("\t");
                if (parts[0] === "repo" && parts[1]) {
                    const dirty = parseInt(parts[2] || "0", 10);
                    root.devHasRepo = true;
                    root.devDirty = dirty > 0;
                    root.devLabel = dirty > 0 ? (parts[1] + " +" + dirty) : parts[1];
                } else {
                    root.devHasRepo = false;
                    root.devDirty = false;
                    root.devLabel = (parts[1] || "nixos") + " · nixos";
                }
            }
        }
    }

    Process {
        id: nlProc
        command: ["nightlight", "status"]
        stdout: StdioCollector { onStreamFinished: root.nightlightState = this.text.trim() || "off" }
    }

    Process {
        id: volProc
        command: ["wpctl", "get-volume", "@DEFAULT_AUDIO_SINK@"]
        stdout: StdioCollector {
            onStreamFinished: {
                const out = this.text.trim();
                const m = out.match(/Volume:\s*([0-9.]+)/);
                if (m) root.volumePct = Math.round(parseFloat(m[1]) * 100);
                root.volumeMuted = out.indexOf("[MUTED]") !== -1;
            }
        }
    }

    // Event-driven SwayNC subscription (instant unread count + DND updates)
    Process {
        id: swayncSub
        running: true
        command: ["swaync-client", "-s"]
        stdout: SplitParser {
            onRead: line => {
                const s = line.trim();
                if (!s.startsWith("{")) return;
                try {
                    const data = JSON.parse(s);
                    root.notifCount = data.count || 0;
                    root.notifDnd = !!data.dnd;
                } catch (e) {}
            }
        }
    }

    Timer { interval: 2000; running: true; repeat: true; triggeredOnStart: true; onTriggered: if (!volProc.running) volProc.running = true }
    Timer { interval: 5000; running: true; repeat: true; triggeredOnStart: true; onTriggered: if (!nlProc.running) nlProc.running = true }
    Timer { interval: 15000; running: true; repeat: true; triggeredOnStart: true; onTriggered: if (!devProc.running) devProc.running = true }
    Timer {
        id: quickRefresh; interval: 180; repeat: false
        onTriggered: {
            if (!volProc.running) volProc.running = true;
            if (!nlProc.running) nlProc.running = true;
        }
    }

    function runAndRefresh(cmd) { Quickshell.execDetached(cmd); quickRefresh.restart(); }
    function volumeIcon() {
        if (root.volumeMuted || root.volumePct === 0) return "󰖁";
        return root.volumePct < 34 ? "󰕿" : (root.volumePct < 67 ? "󰖀" : "󰕾");
    }
    function batteryIcon() {
        if (root.batteryCharging) return "󰂄";
        if (root.batteryPct >= 90) return "󰁹";
        if (root.batteryPct >= 65) return "󰂀";
        if (root.batteryPct >= 40) return "󰁾";
        return root.batteryPct >= 15 ? "󰁼" : "󰂎";
    }

    component TextPill: Rectangle {
        property alias text: label.text
        property alias textColor: label.color
        property int weight: Font.DemiBold
        property bool hovered: false
        implicitHeight: 22
        implicitWidth: label.implicitWidth + 14
        radius: 6
        color: hovered ? root.cSurface1 : root.cSurface0
        Text {
            id: label
            anchors.centerIn: parent
            font { family: root.fontMono; pixelSize: 11; weight: parent.weight }
        }
    }

    Variants {
        model: Quickshell.screens

        PanelWindow {
            id: bar
            required property var modelData
            screen: modelData
            anchors { top: true; left: true; right: true }
            implicitHeight: 30
            color: "transparent"
            WlrLayershell.namespace: "quickshell-bar"

            readonly property var screenWorkspaces: {
                const all = Hyprland.workspaces.values;
                const out = [];
                for (let i = 0; i < all.length; i++) {
                    const ws = all[i];
                    if (!ws || !ws.monitor || ws.monitor.name !== bar.screen.name) continue;
                    if (ws.name && ws.name.startsWith("special:")) continue;
                    out.push(ws);
                }
                out.sort((a, b) => {
                    if (a.id > 0 && b.id > 0) return a.id - b.id;
                    if (a.id > 0) return -1;
                    if (b.id > 0) return 1;
                    return a.name.localeCompare(b.name);
                });
                return out;
            }

            Rectangle {
                anchors.fill: parent
                color: Qt.rgba(30 / 255, 30 / 255, 46 / 255, 0.92)
                Rectangle { anchors { left: parent.left; right: parent.right; bottom: parent.bottom } height: 1; color: root.cSurface0 }

                // LEFT: .dev / infra repo pill + MPRIS controls & track
                RowLayout {
                    anchors { left: parent.left; leftMargin: 8; verticalCenter: parent.verticalCenter }
                    spacing: 6

                    Rectangle {
                        visible: root.devLabel.length > 0
                        implicitHeight: 22; implicitWidth: devRow.implicitWidth + 14; radius: 6
                        color: devMa.containsMouse ? root.cSurface1 : root.cSurface0
                        RowLayout {
                            id: devRow; anchors.centerIn: parent; spacing: 5
                            Rectangle { implicitWidth: 6; implicitHeight: 6; radius: 3; color: !root.devHasRepo ? root.cBlue : (root.devDirty ? root.cYellow : root.cGreen) }
                            Text { text: root.devLabel; color: root.cText; font { family: root.fontMono; pixelSize: 11; weight: Font.DemiBold } }
                        }
                        MouseArea { id: devMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: if (!devProc.running) devProc.running = true }
                    }

                    Rectangle {
                        visible: root.activePlayer !== null
                        implicitHeight: 22; implicitWidth: mediaRow.implicitWidth + 14; radius: 6; color: root.cSurface0
                        RowLayout {
                            id: mediaRow; anchors.centerIn: parent; spacing: 6
                            Text {
                                visible: root.activePlayer !== null && root.activePlayer.canGoPrevious
                                text: "󰒮"; color: prevMa.containsMouse ? root.cText : root.cSubtext0; font { family: root.fontMono; pixelSize: 13 }
                                MouseArea { id: prevMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: if (root.activePlayer) root.activePlayer.previous() }
                            }
                            Text {
                                text: (root.activePlayer && root.activePlayer.isPlaying) ? "󰏤" : "󰐊"
                                color: playMa.containsMouse ? root.cMauve : root.cText; font { family: root.fontMono; pixelSize: 13 }
                                MouseArea { id: playMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: if (root.activePlayer) root.activePlayer.togglePlaying() }
                            }
                            Text {
                                visible: root.activePlayer !== null && root.activePlayer.canGoNext
                                text: "󰒭"; color: nextMa.containsMouse ? root.cText : root.cSubtext0; font { family: root.fontMono; pixelSize: 13 }
                                MouseArea { id: nextMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: if (root.activePlayer) root.activePlayer.next() }
                            }
                            Text {
                                visible: text.length > 0; Layout.maximumWidth: 240; elide: Text.ElideRight
                                text: {
                                    const p = root.activePlayer;
                                    if (!p) return "";
                                    return (p.trackArtist && p.trackTitle) ? (p.trackArtist + " — " + p.trackTitle) : (p.trackTitle || p.trackArtist || p.identity || "");
                                }
                                color: root.cText; font { family: root.fontSans; pixelSize: 12; weight: Font.Medium }
                                MouseArea {
                                    anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                    onClicked: if (root.activePlayer) root.activePlayer.togglePlaying()
                                    onWheel: wheel => { if (root.activePlayer) wheel.angleDelta.y > 0 ? root.activePlayer.next() : root.activePlayer.previous(); }
                                }
                            }
                        }
                    }
                }

                // CENTER: Clickable Hyprland workspaces (numbered 1..10 + named T/M/O/B)
                RowLayout {
                    anchors.centerIn: parent; spacing: 4
                    Repeater {
                        model: bar.screenWorkspaces
                        Rectangle {
                            id: wsBtn
                            required property var modelData
                            implicitHeight: 22; implicitWidth: Math.max(24, wsText.implicitWidth + 12); radius: 6
                            color: wsBtn.modelData.focused ? root.cSurface1 : (wsMa.containsMouse ? root.cSurface0 : "transparent")
                            Text {
                                id: wsText; anchors.centerIn: parent; text: wsBtn.modelData.name
                                color: wsBtn.modelData.urgent ? root.cRed : (wsBtn.modelData.focused ? root.cBlue : (wsBtn.modelData.active ? root.cLavender : root.cSubtext0))
                                font { family: root.fontMono; pixelSize: 12; weight: (wsBtn.modelData.active || wsBtn.modelData.focused) ? Font.Bold : Font.Medium }
                            }
                            Rectangle {
                                visible: wsBtn.modelData.active || wsBtn.modelData.focused
                                anchors { horizontalCenter: parent.horizontalCenter; bottom: parent.bottom }
                                width: parent.width - 8; height: 2; radius: 1; color: wsBtn.modelData.focused ? root.cBlue : root.cOverlay0
                            }
                            MouseArea {
                                id: wsMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                onClicked: wsBtn.modelData.activate()
                                onWheel: wheel => Hyprland.dispatch(wheel.angleDelta.y > 0 ? "workspace e-1" : "workspace e+1")
                            }
                        }
                    }
                }

                // RIGHT: SystemTray + Night Light + Volume + Battery + SwayNC + Clock
                RowLayout {
                    anchors { right: parent.right; rightMargin: 8; verticalCenter: parent.verticalCenter }
                    spacing: 6

                    RowLayout {
                        visible: SystemTray.items.values.length > 0; spacing: 4
                        Repeater {
                            model: SystemTray.items
                            Rectangle {
                                id: trayBtn; required property var modelData
                                implicitWidth: 22; implicitHeight: 22; radius: 6
                                color: trayMa.containsMouse ? root.cSurface0 : "transparent"
                                IconImage { anchors.centerIn: parent; source: trayBtn.modelData.icon; implicitSize: 15 }
                                MouseArea {
                                    id: trayMa; anchors.fill: parent; hoverEnabled: true
                                    acceptedButtons: Qt.LeftButton | Qt.RightButton; cursorShape: Qt.PointingHandCursor
                                    onClicked: mouse => {
                                        if ((mouse.button === Qt.RightButton || trayBtn.modelData.onlyMenu) && trayBtn.modelData.hasMenu) {
                                            const pos = trayBtn.mapToItem(bar.contentItem, 0, trayBtn.height);
                                            trayBtn.modelData.display(bar, Math.round(pos.x), Math.round(pos.y));
                                        } else if (mouse.button === Qt.RightButton) trayBtn.modelData.secondaryActivate();
                                        else trayBtn.modelData.activate();
                                    }
                                }
                            }
                        }
                    }

                    TextPill {
                        readonly property bool nlOn: root.nightlightState !== "off"
                        text: nlOn ? ("󰖔 " + root.nightlightState) : "󰖨"
                        textColor: nlOn ? root.cPeach : root.cSubtext0
                        hovered: nlMa.containsMouse
                        MouseArea {
                            id: nlMa; anchors.fill: parent; hoverEnabled: true
                            acceptedButtons: Qt.LeftButton | Qt.RightButton; cursorShape: Qt.PointingHandCursor
                            onClicked: mouse => root.runAndRefresh(["nightlight", mouse.button === Qt.RightButton ? "cycle" : "toggle"])
                        }
                    }

                    TextPill {
                        text: root.volumeIcon() + " " + root.volumePct + "%"
                        textColor: root.volumeMuted ? root.cRed : root.cText
                        hovered: volMa.containsMouse
                        MouseArea {
                            id: volMa; anchors.fill: parent; hoverEnabled: true
                            acceptedButtons: Qt.LeftButton | Qt.RightButton; cursorShape: Qt.PointingHandCursor
                            onClicked: mouse => mouse.button === Qt.RightButton
                                ? Quickshell.execDetached(["pavucontrol"])
                                : root.runAndRefresh(["wpctl", "set-mute", "@DEFAULT_AUDIO_SINK@", "toggle"])
                            onWheel: wheel => root.runAndRefresh(
                                wheel.angleDelta.y > 0
                                    ? ["wpctl", "set-volume", "-l", "1.5", "@DEFAULT_AUDIO_SINK@", "5%+"]
                                    : ["wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", "5%-"]
                            )
                        }
                    }

                    TextPill {
                        visible: root.hasBattery
                        text: root.batteryIcon() + " " + root.batteryPct + "%"
                        textColor: root.batteryCharging ? root.cGreen : (root.batteryPct <= 20 ? root.cRed : root.cText)
                    }

                    TextPill {
                        text: root.notifDnd ? (root.notifCount > 0 ? ("󰂛 " + root.notifCount) : "󰂛") : (root.notifCount > 0 ? ("󱅫 " + root.notifCount) : "󰂚")
                        textColor: root.notifDnd ? root.cMauve : (root.notifCount > 0 ? root.cBlue : root.cSubtext0)
                        hovered: bellMa.containsMouse
                        MouseArea {
                            id: bellMa; anchors.fill: parent; hoverEnabled: true
                            acceptedButtons: Qt.LeftButton | Qt.RightButton; cursorShape: Qt.PointingHandCursor
                            onClicked: mouse => Quickshell.execDetached(["swaync-client", mouse.button === Qt.RightButton ? "-d" : "-t", "-sw"])
                        }
                    }

                    TextPill {
                        text: Qt.formatDateTime(clock.date, "ddd, MMM dd  HH:mm")
                        textColor: root.cText
                        weight: Font.Bold
                    }
                }
            }
        }
    }
}
