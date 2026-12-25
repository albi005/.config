import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Services.Mpris
import Quickshell.Services.Pipewire
import Quickshell.Services.SystemTray
import Quickshell.Services.UPower
import Quickshell.Wayland

Scope {
    id: root

    required property var notifications

    property string clockText: ""
    readonly property var huDays: ["v.", "h.", "k.", "sze.", "cs.", "p.", "szo."]

    function formatClock(d) {
        return Qt.formatDateTime(d, "yyyy. MM. dd.") + ", " + huDays[d.getDay()] + ", " + Qt.formatDateTime(d, "HH:mm t")
    }

    Timer {
        interval: 1000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: {
            root.clockText = root.formatClock(new Date())
        }
    }

    // Track default PipeWire sink so volume & mute stay reactive
    PwObjectTracker {
        objects: Pipewire.defaultAudioSink ? [Pipewire.defaultAudioSink] : []
    }

    readonly property var audioSink: Pipewire.defaultAudioSink
    readonly property bool audioReady: !!(audioSink && audioSink.audio)
    readonly property bool audioMuted: audioReady ? audioSink.audio.muted : false
    readonly property int audioPercent: audioReady ? Math.round(audioSink.audio.volume * 100) : 0

    function volumeIcon() {
        if (audioMuted || audioPercent <= 0) return "󰝟"
        if (audioPercent < 34) return "󰕿"
        if (audioPercent < 67) return "󰖀"
        return "󰕾"
    }

    function adjustVolume(delta) {
        if (!audioReady) return
        const next = Math.max(0.0, Math.min(1.5, audioSink.audio.volume + delta))
        audioSink.audio.volume = next
    }

    // Battery (shown only on laptops like water)
    readonly property var battery: UPower.displayDevice
    readonly property bool hasBattery: !!(battery && battery.isLaptopBattery)
    readonly property int batteryPercent: hasBattery ? Math.round(battery.percentage * 100) : 0

    function batteryIcon() {
        if (!hasBattery) return ""
        if (battery.state === UPowerDeviceState.Charging || battery.state === UPowerDeviceState.FullyCharged)
            return "󰂄"
        const icons = ["󰂎", "󰁺", "󰁻", "󰁼", "󰁽", "󰁾", "󰁿", "󰂀", "󰂁", "󰂂", "󰁹"]
        const idx = Math.max(0, Math.min(10, Math.round(batteryPercent / 10)))
        return icons[idx]
    }

    // Active MPRIS player (prefer playing, else first available)
    readonly property var activePlayer: {
        const list = Mpris.players.values
        if (!list || list.length === 0) return null
        for (let i = 0; i < list.length; i++) {
            if (list[i].playbackState === MprisPlaybackState.Playing)
                return list[i]
        }
        return list[0]
    }

    function switchWorkspace(ws) {
        if (!ws) return
        // Use Hyprland 0.57 Lua-safe dispatcher syntax (matches hyprland.lua)
        if (/^-?[0-9]+$/.test(ws.name)) {
            Hyprland.dispatch("hl.dsp.focus{ workspace = " + ws.id + " }")
        } else {
            const safe = ws.name.replace(/'/g, "")
            Hyprland.dispatch("hl.dsp.focus{ workspace = 'name:" + safe + "' }")
        }
    }

    Variants {
        model: Quickshell.screens

        PanelWindow {
            id: barWin
            required property var modelData
            screen: modelData

            anchors {
                top: true
                left: true
                right: true
            }
            implicitHeight: Theme.barHeight
            WlrLayershell.layer: WlrLayer.Bottom
            WlrLayershell.namespace: "quickshell-bar"
            color: Theme.base

            readonly property var hyprMonitor: Hyprland.monitorFor(screen)
            readonly property int screenIndex: {
                const list = Quickshell.screens
                for (let i = 0; i < list.length; i++) {
                    if (list[i] === screen) return i
                }
                return 0
            }
            readonly property bool isMultiMonitor: Quickshell.screens.length > 1

            readonly property var monitorWorkspaces: {
                const all = Hyprland.workspaces.values
                if (!all) return []
                const monName = hyprMonitor ? hyprMonitor.name : screen.name
                return all
                    .filter(w => w.id > 0 && w.monitor && w.monitor.name === monName)
                    .sort((a, b) => a.id - b.id)
            }

            // Subtle hairline border along bottom edge
            Rectangle {
                anchors {
                    left: parent.left
                    right: parent.right
                    bottom: parent.bottom
                }
                height: 1
                color: Theme.surface0
            }

            // Left: Media controls (monitor 0) / Media label (monitor 1+, or inline on single-monitor)
            Row {
                anchors {
                    left: parent.left
                    leftMargin: 10
                    verticalCenter: parent.verticalCenter
                }
                spacing: 8
                visible: root.activePlayer !== null

                // Playback buttons on primary monitor
                Row {
                    visible: barWin.screenIndex === 0
                    spacing: 2
                    anchors.verticalCenter: parent.verticalCenter

                    BarIconButton {
                        visible: root.activePlayer && root.activePlayer.canGoPrevious
                        glyph: "󰒮"
                        onClicked: root.activePlayer.previous()
                    }
                    BarIconButton {
                        visible: root.activePlayer && root.activePlayer.canTogglePlaying
                        glyph: (root.activePlayer && root.activePlayer.playbackState === MprisPlaybackState.Playing) ? "󰏤" : "󰐊"
                        onClicked: root.activePlayer.togglePlaying()
                    }
                    BarIconButton {
                        visible: root.activePlayer && root.activePlayer.canGoNext
                        glyph: "󰒭"
                        onClicked: root.activePlayer.next()
                    }
                }

                // Track label on secondary monitor(s), or inline on single-monitor setups
                Item {
                    visible: (!barWin.isMultiMonitor || barWin.screenIndex > 0) && trackRow.implicitWidth > 0
                    implicitWidth: Math.min(360, trackRow.implicitWidth)
                    implicitHeight: Theme.barHeight
                    clip: true

                    Row {
                        id: trackRow
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 8

                        Text {
                            visible: text !== ""
                            text: (root.activePlayer && root.activePlayer.trackArtist) ? root.activePlayer.trackArtist : ""
                            color: Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, 0.6)
                            font.family: Theme.fontSans
                            font.pixelSize: 13
                            font.bold: true
                        }
                        Text {
                            visible: text !== ""
                            text: (root.activePlayer && root.activePlayer.trackTitle) ? root.activePlayer.trackTitle : ""
                            color: Theme.text
                            font.family: Theme.fontSans
                            font.pixelSize: 13
                            font.bold: true
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            if (root.activePlayer && root.activePlayer.canTogglePlaying)
                                root.activePlayer.togglePlaying()
                        }
                        onWheel: wheel => {
                            if (!root.activePlayer) return
                            if (wheel.angleDelta.y > 0 && root.activePlayer.canGoNext)
                                root.activePlayer.next()
                            else if (wheel.angleDelta.y < 0 && root.activePlayer.canGoPrevious)
                                root.activePlayer.previous()
                        }
                    }
                }
            }

            // Center: Workspaces (AGS style: bold label + 2px bottom accent underline on focused)
            Row {
                anchors.centerIn: parent
                spacing: 2

                Repeater {
                    model: barWin.monitorWorkspaces

                    delegate: Item {
                        required property var modelData
                        readonly property bool isFocused: modelData.active || modelData.focused
                        implicitWidth: Math.max(26, wsLabel.implicitWidth + 14)
                        implicitHeight: Theme.barHeight

                        Rectangle {
                            anchors.fill: parent
                            color: wsMa.containsMouse ? Qt.rgba(Theme.surface0.r, Theme.surface0.g, Theme.surface0.b, 0.55) : "transparent"
                        }

                        Text {
                            id: wsLabel
                            anchors.centerIn: parent
                            text: modelData.name
                            color: isFocused ? Theme.text : Theme.subtext0
                            font.family: Theme.fontSans
                            font.pixelSize: 13
                            font.bold: true
                        }

                        Rectangle {
                            visible: isFocused
                            anchors {
                                left: parent.left
                                right: parent.right
                                bottom: parent.bottom
                            }
                            height: 2
                            color: Theme.blue
                        }

                        MouseArea {
                            id: wsMa
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.switchWorkspace(modelData)
                        }
                    }
                }
            }

            // Right: SysTray, Volume, Battery, Notification Bell, Clock
            Row {
                anchors {
                    right: parent.right
                    rightMargin: 10
                    verticalCenter: parent.verticalCenter
                }
                spacing: 12

                // System tray
                Row {
                    visible: SystemTray.items.values.length > 0
                    spacing: 6
                    anchors.verticalCenter: parent.verticalCenter

                    Repeater {
                        model: SystemTray.items

                        delegate: Item {
                            id: trayItem
                            required property var modelData
                            width: 20
                            height: Theme.barHeight

                            Image {
                                anchors.centerIn: parent
                                width: 16
                                height: 16
                                source: modelData.icon
                                smooth: true
                            }

                            MouseArea {
                                anchors.fill: parent
                                acceptedButtons: Qt.LeftButton | Qt.RightButton
                                cursorShape: Qt.PointingHandCursor
                                onClicked: mouse => {
                                    if (mouse.button === Qt.LeftButton && !modelData.onlyMenu) {
                                        modelData.activate()
                                    } else if (modelData.hasMenu) {
                                        const pt = trayItem.mapToItem(null, mouse.x, Theme.barHeight)
                                        modelData.display(barWin, Math.round(pt.x), Math.round(pt.y))
                                    }
                                }
                            }
                        }
                    }
                }

                // Volume (click mute, scroll +/- 5%)
                Item {
                    visible: root.audioReady
                    implicitWidth: volRow.implicitWidth + 8
                    implicitHeight: Theme.barHeight
                    anchors.verticalCenter: parent.verticalCenter

                    Row {
                        id: volRow
                        anchors.centerIn: parent
                        spacing: 6

                        Text {
                            text: root.volumeIcon()
                            color: root.audioMuted ? Theme.overlay0 : Theme.text
                            font.family: Theme.fontMono
                            font.pixelSize: 13
                            anchors.verticalCenter: parent.verticalCenter
                        }
                        Text {
                            text: root.audioPercent + "%"
                            color: root.audioMuted ? Theme.overlay0 : Theme.text
                            font.family: Theme.fontSans
                            font.pixelSize: 13
                            font.bold: true
                            anchors.verticalCenter: parent.verticalCenter
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            if (root.audioReady)
                                root.audioSink.audio.muted = !root.audioSink.audio.muted
                        }
                        onWheel: wheel => {
                            if (wheel.angleDelta.y > 0) root.adjustVolume(0.05)
                            else if (wheel.angleDelta.y < 0) root.adjustVolume(-0.05)
                        }
                    }
                }

                // Battery (laptops only)
                Row {
                    visible: root.hasBattery
                    spacing: 5
                    anchors.verticalCenter: parent.verticalCenter

                    Text {
                        text: root.batteryIcon()
                        color: root.batteryPercent <= 15 ? Theme.red : (root.batteryPercent <= 25 ? Theme.yellow : Theme.text)
                        font.family: Theme.fontMono
                        font.pixelSize: 13
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    Text {
                        text: root.batteryPercent + "%"
                        color: root.batteryPercent <= 15 ? Theme.red : Theme.text
                        font.family: Theme.fontSans
                        font.pixelSize: 13
                        font.bold: true
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }

                // Notification bell (left-click drawer, right-click DND)
                Item {
                    implicitWidth: bellRow.implicitWidth + 10
                    implicitHeight: Theme.barHeight
                    anchors.verticalCenter: parent.verticalCenter

                    Rectangle {
                        anchors {
                            fill: parent
                            topMargin: 3
                            bottomMargin: 3
                        }
                        radius: 6
                        color: (root.notifications.drawerOpen || bellMa.containsMouse) ? Theme.surface0 : "transparent"
                    }

                    Row {
                        id: bellRow
                        anchors.centerIn: parent
                        spacing: 4

                        Text {
                            text: root.notifications.dnd ? "󰂛" : "󰂚"
                            color: root.notifications.dnd
                                ? Theme.overlay0
                                : (root.notifications.count > 0 ? Theme.yellow : Theme.subtext1)
                            font.family: Theme.fontMono
                            font.pixelSize: 13
                            anchors.verticalCenter: parent.verticalCenter
                        }
                        Text {
                            visible: root.notifications.count > 0
                            text: String(root.notifications.count)
                            color: root.notifications.dnd ? Theme.overlay0 : Theme.yellow
                            font.family: Theme.fontSans
                            font.pixelSize: 12
                            font.bold: true
                            anchors.verticalCenter: parent.verticalCenter
                        }
                    }

                    MouseArea {
                        id: bellMa
                        anchors.fill: parent
                        hoverEnabled: true
                        acceptedButtons: Qt.LeftButton | Qt.RightButton
                        cursorShape: Qt.PointingHandCursor
                        onClicked: mouse => {
                            if (mouse.button === Qt.RightButton)
                                root.notifications.toggleDnd()
                            else
                                root.notifications.toggleDrawer()
                        }
                    }
                }

                // Clock
                Text {
                    text: root.clockText
                    color: Theme.text
                    font.family: Theme.fontSans
                    font.pixelSize: 13
                    font.bold: true
                    anchors.verticalCenter: parent.verticalCenter
                }
            }
        }
    }

    component BarIconButton: Item {
        property string glyph: ""
        signal clicked()
        width: 24
        height: Theme.barHeight

        Rectangle {
            anchors {
                fill: parent
                topMargin: 3
                bottomMargin: 3
            }
            radius: 5
            color: btnMa.containsMouse ? Theme.surface0 : "transparent"
        }

        Text {
            anchors.centerIn: parent
            text: parent.glyph
            color: Theme.text
            font.family: Theme.fontMono
            font.pixelSize: 13
        }

        MouseArea {
            id: btnMa
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: parent.clicked()
        }
    }
}
