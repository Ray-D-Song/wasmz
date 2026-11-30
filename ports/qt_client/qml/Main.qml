import QtQuick
import QtQuick.Controls
import QtQuick.Controls as QC
import QtQuick.Layouts
import QtQuick.Dialogs
import WasmzStudio 1.0

ApplicationWindow {
    id: win
    visible: true
    width: 1180
    height: 780
    minimumWidth: 940
    minimumHeight: 640
    title: "wasmz Studio — ESP32-S3 Wasm Runtime & Simulator"
    color: winBg

    // Fluent 2 / WinUI 3 adaptive surface tokens
    readonly property bool isDark: theme.darkMode
    readonly property color winBg: isDark ? "#202020" : "#F3F3F3"
    readonly property color contentBg: isDark ? "#272727" : "#F9F9F9"
    readonly property color cardBg: isDark ? "#2F2F2F" : "#FFFFFF"
    readonly property color cardElevated: isDark ? "#373737" : "#F5F5F5"
    readonly property color cardStroke: isDark ? "#3F3F3F" : "#E5E5E5"
    readonly property color navHover: isDark ? "#2D2D2D" : "#E9E9E9"
    readonly property color navActive: isDark ? "#323232" : "#FFFFFF"
    readonly property color textPrimary: isDark ? "#FFFFFF" : "#1A1A1A"
    readonly property color textSecondary: isDark ? "#B3B3B3" : "#5F5F5F"
    readonly property color textTertiary: isDark ? "#888888" : "#8A8A8A"
    readonly property color accentColor: isDark ? "#60CDFF" : "#0067C0"
    readonly property color accentTint: isDark ? "#1E3A4A" : "#E6F2FA"
    readonly property color statusGreen: isDark ? "#6CCB5F" : "#0F7B0F"
    readonly property color statusAmber: isDark ? "#FCE100" : "#9D5D00"
    readonly property color statusRed: isDark ? "#FF99A4" : "#C42B1C"
    readonly property color terminalBg: isDark ? "#141414" : "#1E1E1E"

    property int navIndex: 0
    property int simScale: 2
    property string consoleFilter: "ALL"
    property var logEntries: []
    property string consoleText: ""

    property string selectedPort: {
        if (portCombo.currentIndex >= 0 && portCombo.currentIndex < usbFlasher.ports.length) {
            return usbFlasher.ports[portCombo.currentIndex].port
        }
        return ""
    }

    function selectPreferredPort() {
        if (usbFlasher.ports.length > 0 && portCombo.currentIndex < 0) {
            for (var i = 0; i < usbFlasher.ports.length; ++i) {
                if (usbFlasher.ports[i].isEsp) {
                    portCombo.currentIndex = i
                    return
                }
            }
            portCombo.currentIndex = 0
        }
    }

    function appendLog(line) {
        logEntries.push(line)
        if (logEntries.length > 600) {
            logEntries = logEntries.slice(logEntries.length - 400)
        }
        rebuildConsoleText()
    }

    function rebuildConsoleText() {
        var out = []
        for (var i = 0; i < logEntries.length; ++i) {
            var line = logEntries[i]
            if (consoleFilter === "ALL" ||
                (consoleFilter === "USB" && (line.indexOf("[usb]") === 0 || line.indexOf("[esp32]") === 0 || line.indexOf("[esptool]") === 0)) ||
                (consoleFilter === "LAN" && line.indexOf("[lan]") === 0) ||
                (consoleFilter === "SIM" && line.indexOf("[sim]") === 0)) {
                out.push(line)
            }
        }
        consoleText = out.join("\n")
        logScrollTimer.restart()
    }

    function shortPath(p) {
        if (!p) return ""
        var parts = p.split("/")
        return parts[parts.length - 1]
    }

    Component.onCompleted: selectPreferredPort()

    Timer {
        id: logScrollTimer
        interval: 40
        onTriggered: {
            if (consoleFlick) {
                consoleFlick.contentY = Math.max(0, consoleFlick.contentHeight - consoleFlick.height)
            }
            if (usbFlick) {
                usbFlick.contentY = Math.max(0, usbFlick.contentHeight - usbFlick.height)
            }
        }
    }

    Timer {
        id: autoRemoteLogTimer
        interval: 2500
        repeat: true
        running: navIndex === 1 && lanManager.selectedIp.length > 0
        onTriggered: lanManager.fetchLogs()
    }

    Connections {
        target: usbFlasher
        function onLogLine(line) { appendLog(line) }
        function onDeviceIpProvisioned(ip, apMode) {
            appendLog("[studio] auto-probing provisioned device " + ip)
            manualIpField.text = ip
            lanManager.probeIp(ip, 8080)
        }
        function onPortsChanged() { selectPreferredPort() }
    }

    Connections {
        target: lanManager
        function onLogLine(line) { appendLog(line) }
    }

    Connections {
        target: simView
        function onLogLine(line) { appendLog("[sim] " + line) }
    }

    // Reusable Fluent Card & Rounded Control components
    component FluentCard: Rectangle {
        color: cardBg
        radius: 14
        border.color: cardStroke
        border.width: 1
    }

    component FluentBtn: QC.Button {
        id: fbtn
        Binding {
            target: fbtn.background
            property: "radius"
            value: 9
            when: fbtn.background !== null
        }
    }

    component FluentInput: QC.TextField {
        id: finput
        leftPadding: 10
        rightPadding: 10
        topPadding: 6
        bottomPadding: 7
        background: Rectangle {
            implicitHeight: 34
            radius: 9
            color: isDark ? "#252525" : "#FFFFFF"
            border.color: finput.activeFocus ? accentColor : cardStroke
            border.width: finput.activeFocus ? 1.5 : 1

            Rectangle {
                visible: finput.activeFocus
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.leftMargin: 6
                anchors.rightMargin: 6
                height: 2
                radius: 1
                color: accentColor
            }
        }
    }

    component StatusChip: Rectangle {
        property string labelText: ""
        property color dotColor: statusGreen
        property color chipBg: cardElevated
        radius: 14
        color: chipBg
        border.color: cardStroke
        border.width: 1
        implicitHeight: 26
        implicitWidth: rowChip.implicitWidth + 20
        RowLayout {
            id: rowChip
            anchors.centerIn: parent
            spacing: 6
            Rectangle {
                width: 7; height: 7; radius: 4
                color: dotColor
            }
            Label {
                text: labelText
                font.pixelSize: 11
                color: textPrimary
            }
        }
    }

    FolderDialog {
        id: bundleFolderDialog
        title: "选择 esp32-wasm-runtime 固件包目录"
        onAccepted: bundleDirField.text = selectedFolder.toString().replace(/^file:\/\//, "")
    }

    FileDialog {
        id: simWasmDialog
        title: "打开 .wasm 应用到桌面模拟器"
        nameFilters: ["WebAssembly 模块 (*.wasm)", "所有文件 (*)"]
        onAccepted: {
            var p = selectedFile.toString().replace(/^file:\/\//, "")
            simPathField.text = p
            simView.loadAndStart(p)
        }
    }

    FileDialog {
        id: otaWasmDialog
        title: "选择 .wasm 模块并热更新到 ESP32-S3"
        nameFilters: ["WebAssembly 模块 (*.wasm)", "所有文件 (*)"]
        onAccepted: {
            var p = selectedFile.toString().replace(/^file:\/\//, "")
            lanManager.uploadWasm(p, "", true)
        }
    }

    RowLayout {
        anchors.fill: parent
        spacing: 0

        // ═══════════════════════════════════════════════════════
        // LEFT FLUENT NAVIGATIONVIEW RAIL
        // ═══════════════════════════════════════════════════════
        Rectangle {
            Layout.preferredWidth: 228
            Layout.minimumWidth: 228
            Layout.maximumWidth: 228
            Layout.fillWidth: false
            Layout.fillHeight: true
            color: winBg

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: 12
                anchors.topMargin: 16
                spacing: 8

                // Navigation Items
                Repeater {
                    model: [
                        { title: "桌面模拟器", glyph: "\u25A3", sub: "LVGL9 实时调试" },
                        { title: "局域网与 OTA", glyph: "\u25CE", sub: "节点发现与热切换" },
                        { title: "USB 烧录配网", glyph: "\u2399", sub: "固件刷写与串口" },
                        { title: "运行控制台", glyph: "\u2261", sub: "系统日志终端" }
                    ]

                    delegate: Rectangle {
                        required property int index
                        required property var modelData
                        readonly property bool active: navIndex === index
                        Layout.fillWidth: true
                        height: 46
                        radius: 10
                        color: active ? navActive : (navMouse.containsMouse ? navHover : "transparent")
                        border.color: active ? cardStroke : "transparent"
                        border.width: active ? 1 : 0

                        // Signature WinUI 3 left accent pill
                        Rectangle {
                            visible: active
                            width: 3
                            height: 20
                            radius: 2
                            color: accentColor
                            anchors.left: parent.left
                            anchors.leftMargin: 4
                            anchors.verticalCenter: parent.verticalCenter
                        }

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 16
                            anchors.rightMargin: 10
                            spacing: 12

                            Label {
                                text: modelData.glyph
                                font.pixelSize: 15
                                color: active ? accentColor : textSecondary
                            }
                            ColumnLayout {
                                spacing: 0
                                Layout.fillWidth: true
                                Label {
                                    text: modelData.title
                                    font.pixelSize: 13
                                    font.weight: active ? Font.DemiBold : Font.Normal
                                    color: textPrimary
                                }
                                Label {
                                    text: modelData.sub
                                    font.pixelSize: 10
                                    color: textTertiary
                                }
                            }
                        }

                        MouseArea {
                            id: navMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: navIndex = index
                        }
                    }
                }

                Item { Layout.fillHeight: true }

                // Compact Device Link Status Card at bottom of Nav Rail
                FluentCard {
                    Layout.fillWidth: true
                    implicitHeight: statusCol.implicitHeight + 20

                    ColumnLayout {
                        id: statusCol
                        anchors.fill: parent
                        anchors.margins: 10
                        spacing: 6

                        Label {
                            text: "连接状态"
                            font.pixelSize: 11
                            font.bold: true
                            color: textSecondary
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 6
                            Rectangle {
                                width: 7; height: 7; radius: 4
                                color: usbFlasher.connected ? statusGreen : textTertiary
                            }
                            Label {
                                text: usbFlasher.connected
                                      ? ("USB: " + shortPath(usbFlasher.activePort))
                                      : "USB: 未连接"
                                font.pixelSize: 11
                                color: textPrimary
                                elide: Text.ElideRight
                                Layout.fillWidth: true
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 6
                            Rectangle {
                                width: 7; height: 7; radius: 4
                                color: lanManager.selectedIp.length > 0 ? accentColor : textTertiary
                            }
                            Label {
                                text: lanManager.selectedIp.length > 0
                                      ? ("LAN: " + lanManager.selectedIp)
                                      : ("发现 " + lanManager.devices.length + " 台设备")
                                font.pixelSize: 11
                                color: textPrimary
                                elide: Text.ElideRight
                                Layout.fillWidth: true
                            }
                        }
                    }
                }

                // Fluent Theme Switcher
                RowLayout {
                    Layout.fillWidth: true
                    Layout.leftMargin: 8
                    Layout.rightMargin: 4
                    Layout.topMargin: 4
                    Label {
                        text: isDark ? "深色主题" : "浅色主题"
                        font.pixelSize: 12
                        color: textSecondary
                        Layout.fillWidth: true
                    }
                    Switch {
                        checked: theme.darkMode
                        onToggled: theme.darkMode = checked
                    }
                }
            }
        }

        // ═══════════════════════════════════════════════════════
        // RIGHT FLUENT CONTENT PANE (Rounded Mica-layer container)
        // ═══════════════════════════════════════════════════════
        Rectangle {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.topMargin: 8
            Layout.rightMargin: 8
            Layout.bottomMargin: 8
            radius: 16
            color: contentBg
            border.color: cardStroke
            border.width: 1

            StackLayout {
                anchors.fill: parent
                anchors.margins: 24
                currentIndex: navIndex

                // ───────────────────────────────────────────────
                // PAGE 0: 桌面模拟器 (Hero Viewport + Inspector)
                // ───────────────────────────────────────────────
                ColumnLayout {
                    spacing: 18

                    // Page Header
                    RowLayout {
                        Layout.fillWidth: true
                        ColumnLayout {
                            spacing: 2
                            Layout.fillWidth: true
                            Label {
                                text: "桌面 LVGL9 模拟器"
                                font.pixelSize: 22
                                font.bold: true
                                color: textPrimary
                                Layout.fillWidth: true
                            }
                            Label {
                                text: "本地预览 240×240 RGB565 界面与交互，调试完成后一键热部署到 ESP32-S3"
                                font.pixelSize: 12
                                color: textSecondary
                                elide: Text.ElideRight
                                Layout.fillWidth: true
                            }
                        }

                        StatusChip {
                            labelText: simView.statusText
                            dotColor: simView.running ? statusGreen : textTertiary
                        }

                        FluentBtn {
                            text: "推送当前程序到 ESP32"
                            enabled: !lanManager.busy && lanManager.selectedIp.length > 0 && simPathField.text.length > 0
                            highlighted: enabled
                            onClicked: {
                                lanManager.uploadWasm(simPathField.text, "", true)
                                navIndex = 1
                            }
                        }
                    }

                    // Main 2-column Studio Body
                    RowLayout {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        spacing: 18

                        // Left Hero LCD Canvas Card
                        FluentCard {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            Layout.minimumWidth: 320
                            Layout.preferredWidth: 540

                            ColumnLayout {
                                anchors.fill: parent
                                anchors.margins: 16
                                spacing: 12

                                RowLayout {
                                    Layout.fillWidth: true
                                    Label {
                                        text: "ST7789 240×240 虚拟屏幕"
                                        font.pixelSize: 13
                                        font.weight: Font.DemiBold
                                        color: textPrimary
                                        Layout.fillWidth: true
                                    }
                                    Label {
                                        text: "Reactor 事件: " + simView.eventsDispatched
                                        font.pixelSize: 12
                                        color: accentColor
                                    }
                                    FluentBtn {
                                        text: "1x"
                                        checkable: true
                                        checked: simScale === 1
                                        onClicked: simScale = 1
                                    }
                                    FluentBtn {
                                        text: "2x"
                                        checkable: true
                                        checked: simScale === 2
                                        onClicked: simScale = 2
                                    }
                                }

                                Item {
                                    id: simStage
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    clip: true

                                    readonly property int dispSize: Math.max(180, Math.min(240 * simScale, Math.floor(Math.min(width - 28, height - 28))))

                                    // Realistic ESP32-S3 Display Bezel
                                    Rectangle {
                                        anchors.centerIn: parent
                                        width: simStage.dispSize + 22
                                        height: simStage.dispSize + 22
                                        radius: 22
                                        color: "#0A0D12"
                                        border.color: simView.running ? accentColor : "#3A3F4B"
                                        border.width: 2

                                        SimViewport {
                                            id: simView
                                            anchors.centerIn: parent
                                            width: simStage.dispSize
                                            height: simStage.dispSize
                                        }
                                    }
                                }

                                Label {
                                    Layout.alignment: Qt.AlignHCenter
                                    text: simView.running ? "提示：可在屏幕区域直接点击或拖拽测试 LVGL 输入事件" : "选择右侧预设应用或本地 .wasm 文件点击启动"
                                    font.pixelSize: 11
                                    color: textTertiary
                                }
                            }
                        }

                        // Right Inspector Column
                        ColumnLayout {
                            Layout.preferredWidth: 340
                            Layout.minimumWidth: 320
                            Layout.maximumWidth: 360
                            Layout.fillWidth: false
                            Layout.fillHeight: true
                            spacing: 14

                            // Module Loader Card
                            FluentCard {
                                Layout.fillWidth: true
                                implicitHeight: simLoaderCol.implicitHeight + 28

                                ColumnLayout {
                                    id: simLoaderCol
                                    anchors.fill: parent
                                    anchors.margins: 14
                                    spacing: 10

                                    Label {
                                        text: "加载 .wasm 模块"
                                        font.pixelSize: 14
                                        font.weight: Font.DemiBold
                                        color: textPrimary
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 8
                                        FluentInput {
                                            id: simPathField
                                            Layout.fillWidth: true
                                            text: "zig-out/esp32s3/sysmon_rust.wasm"
                                            placeholderText: "选择 .wasm 文件路径"
                                            Component.onCompleted: cursorPosition = 0
                                        }
                                        FluentBtn {
                                            text: "浏览"
                                            onClicked: simWasmDialog.open()
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 8
                                        FluentBtn {
                                            text: "启动运行"
                                            highlighted: true
                                            Layout.fillWidth: true
                                            onClicked: simView.loadAndStart(simPathField.text)
                                        }
                                        FluentBtn {
                                            text: "重启"
                                            enabled: simPathField.text.length > 0
                                            onClicked: simView.loadAndStart(simPathField.text)
                                        }
                                        FluentBtn {
                                            text: "停止"
                                            enabled: simView.running
                                            onClicked: simView.stopSim()
                                        }
                                    }
                                }
                            }

                            // Built-in Presets Card
                            FluentCard {
                                Layout.fillWidth: true
                                implicitHeight: presetCol.implicitHeight + 28

                                ColumnLayout {
                                    id: presetCol
                                    anchors.fill: parent
                                    anchors.margins: 14
                                    spacing: 10

                                    Label {
                                        text: "内置示例快速启动"
                                        font.pixelSize: 14
                                        font.weight: Font.DemiBold
                                        color: textPrimary
                                    }

                                    Repeater {
                                        model: [
                                            {
                                                name: "Rust 系统资源监视器",
                                                path: "zig-out/esp32s3/sysmon_rust.wasm",
                                                desc: "no_std Rust · 实时图表 / SRAM / PSRAM"
                                            },
                                            {
                                                name: "LVGL9 交互组件演示",
                                                path: "zig-out/esp32s3/lvgl_demo.wasm",
                                                desc: "弧形进度 / 按钮 / 多页控件演示"
                                            }
                                        ]

                                        delegate: Rectangle {
                                            required property var modelData
                                            Layout.fillWidth: true
                                            height: 58
                                            radius: 10
                                            color: presetArea.containsMouse ? cardElevated : contentBg
                                            border.color: simPathField.text === modelData.path && simView.running ? accentColor : cardStroke

                                            RowLayout {
                                                anchors.fill: parent
                                                anchors.margins: 10
                                                spacing: 8
                                                ColumnLayout {
                                                    Layout.fillWidth: true
                                                    spacing: 2
                                                    Label {
                                                        text: modelData.name
                                                        font.pixelSize: 12
                                                        font.weight: Font.DemiBold
                                                        color: textPrimary
                                                    }
                                                    Label {
                                                        text: modelData.desc
                                                        font.pixelSize: 10
                                                        color: textSecondary
                                                        elide: Text.ElideRight
                                                        Layout.fillWidth: true
                                                    }
                                                }
                                                FluentBtn {
                                                    text: "运行"
                                                    onClicked: {
                                                        simPathField.text = modelData.path
                                                        simView.loadAndStart(modelData.path)
                                                    }
                                                }
                                            }

                                            MouseArea {
                                                id: presetArea
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                acceptedButtons: Qt.NoButton
                                            }
                                        }
                                    }
                                }
                            }

                            // Target ESP32 Quick Deploy Card
                            FluentCard {
                                Layout.fillWidth: true
                                Layout.fillHeight: true

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.margins: 14
                                    spacing: 8

                                    Label {
                                        text: "局域网目标设备"
                                        font.pixelSize: 14
                                        font.weight: Font.DemiBold
                                        color: textPrimary
                                    }

                                    Label {
                                        text: lanManager.selectedIp.length > 0
                                              ? ("已选定节点：" + lanManager.selectedIp + ":" + lanManager.selectedPort)
                                              : "尚未选定局域网中的 ESP32-S3 节点"
                                        font.pixelSize: 12
                                        color: lanManager.selectedIp.length > 0 ? accentColor : textSecondary
                                        wrapMode: Text.WordWrap
                                        Layout.fillWidth: true
                                    }

                                    Item { Layout.fillHeight: true }

                                    FluentBtn {
                                        text: lanManager.selectedIp.length > 0 ? "前往设备管理页" : "扫描局域网设备"
                                        Layout.fillWidth: true
                                        onClicked: {
                                            lanManager.discoverNow()
                                            navIndex = 1
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // ───────────────────────────────────────────────
                // PAGE 1: 局域网与 OTA (Master-Detail Device Studio)
                // ───────────────────────────────────────────────
                ColumnLayout {
                    spacing: 16

                    RowLayout {
                        Layout.fillWidth: true
                        ColumnLayout {
                            spacing: 2
                            Layout.fillWidth: true
                            Label {
                                text: "局域网节点与 OTA 热更新"
                                font.pixelSize: 22
                                font.bold: true
                                color: textPrimary
                            }
                            Label {
                                text: "通过 UDP :37800 自动发现运行 esp32-wasm-runtime 的设备，动态上传并切换 .wasm 程序"
                                font.pixelSize: 12
                                color: textSecondary
                                elide: Text.ElideRight
                                Layout.fillWidth: true
                            }
                        }
                        FluentBtn {
                            text: "扫描设备"
                            onClicked: lanManager.discoverNow()
                        }
                        FluentBtn {
                            text: "上传并热切换 .wasm"
                            enabled: !lanManager.busy && lanManager.selectedIp.length > 0
                            highlighted: enabled
                            onClicked: otaWasmDialog.open()
                        }
                    }

                    // Probe & Auth Toolbar Card
                    FluentCard {
                        Layout.fillWidth: true
                        implicitHeight: 54
                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 14
                            anchors.rightMargin: 14
                            spacing: 10

                            Label { text: "直连 IP:"; font.pixelSize: 12; color: textSecondary }
                            FluentInput {
                                id: manualIpField
                                Layout.preferredWidth: 160
                                text: "192.168.4.1"
                                placeholderText: "例如 192.168.4.1"
                            }
                            FluentBtn {
                                text: "探测连接"
                                onClicked: lanManager.probeIp(manualIpField.text, 8080)
                            }

                            Rectangle { width: 1; height: 22; color: cardStroke }

                            Label { text: "API Token:"; font.pixelSize: 12; color: textSecondary }
                            FluentInput {
                                id: lanTokenField
                                Layout.preferredWidth: 200
                                placeholderText: "未设密码可留空"
                                echoMode: TextInput.Password
                                onTextChanged: lanManager.authToken = text
                            }

                            Item { Layout.fillWidth: true }
                            StatusChip {
                                labelText: lanManager.statusText
                                dotColor: lanManager.selectedIp.length > 0 ? statusGreen : accentColor
                            }
                        }
                    }

                    // Master-Detail Body
                    RowLayout {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        spacing: 16

                        // Left: Discovered ESP32 Nodes
                        FluentCard {
                            Layout.preferredWidth: 310
                            Layout.minimumWidth: 290
                            Layout.maximumWidth: 330
                            Layout.fillWidth: false
                            Layout.fillHeight: true

                            ColumnLayout {
                                anchors.fill: parent
                                anchors.margins: 12
                                spacing: 10

                                Label {
                                    text: "在线节点 (" + lanManager.devices.length + ")"
                                    font.pixelSize: 13
                                    font.weight: Font.DemiBold
                                    color: textPrimary
                                }

                                ListView {
                                    id: deviceList
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    clip: true
                                    spacing: 8
                                    model: lanManager.devices

                                    delegate: Rectangle {
                                        required property var modelData
                                        readonly property bool isSel: modelData.ip === lanManager.selectedIp
                                        width: deviceList.width
                                        height: 82
                                        radius: 10
                                        color: isSel ? accentTint : cardElevated
                                        border.color: isSel ? accentColor : cardStroke
                                        border.width: isSel ? 1.5 : 1

                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: lanManager.selectDevice(modelData.ip, modelData.httpPort)
                                        }

                                        ColumnLayout {
                                            anchors.fill: parent
                                            anchors.margins: 10
                                            spacing: 4

                                            RowLayout {
                                                Layout.fillWidth: true
                                                Rectangle {
                                                    width: 8; height: 8; radius: 4
                                                    color: modelData.online ? statusGreen : statusRed
                                                }
                                                Label {
                                                    text: modelData.name
                                                    font.pixelSize: 13
                                                    font.bold: true
                                                    color: textPrimary
                                                    Layout.fillWidth: true
                                                    elide: Text.ElideRight
                                                }
                                                Rectangle {
                                                    radius: 6; color: cardBg; border.color: cardStroke
                                                    implicitWidth: modeLbl.implicitWidth + 10
                                                    implicitHeight: 18
                                                    Label {
                                                        id: modeLbl
                                                        anchors.centerIn: parent
                                                        text: modelData.apMode ? "AP" : "STA"
                                                        font.pixelSize: 10
                                                        color: accentColor
                                                    }
                                                }
                                                Rectangle {
                                                    visible: modelData.authRequired
                                                    radius: 6; color: cardBg; border.color: statusAmber
                                                    implicitWidth: 38; implicitHeight: 18
                                                    Label {
                                                        anchors.centerIn: parent
                                                        text: "TOKEN"
                                                        font.pixelSize: 9
                                                        color: statusAmber
                                                    }
                                                }
                                            }

                                            Label {
                                                text: modelData.ip + ":" + modelData.httpPort + " · " + modelData.activeApp
                                                font.pixelSize: 11
                                                color: textPrimary
                                                elide: Text.ElideRight
                                                Layout.fillWidth: true
                                            }

                                            Label {
                                                text: "Heap " + Math.round(modelData.heapFree / 1024) + " KB  ·  PSRAM "
                                                      + Math.round(modelData.psramFree / 1024) + " KB  ·  " + modelData.uptimeS + "s"
                                                font.pixelSize: 10
                                                color: textSecondary
                                            }
                                        }
                                    }

                                    Label {
                                        anchors.centerIn: parent
                                        visible: deviceList.count === 0
                                        text: "暂未发现设备\n请确认与电脑处于同一局域网\n或通过 SoftAP 192.168.4.1 探测"
                                        horizontalAlignment: Text.AlignHCenter
                                        font.pixelSize: 12
                                        color: textTertiary
                                    }
                                }
                            }
                        }

                        // Right: Selected Device App Store + Remote Logs
                        ColumnLayout {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            spacing: 14

                            FluentCard {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                Layout.preferredHeight: 3

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.margins: 14
                                    spacing: 10

                                    RowLayout {
                                        Layout.fillWidth: true
                                        Label {
                                            text: lanManager.selectedIp.length > 0
                                                  ? ("已安装模块 — " + lanManager.selectedIp)
                                                  : "请在左侧选择一台 ESP32 设备"
                                            font.pixelSize: 14
                                            font.weight: Font.DemiBold
                                            color: textPrimary
                                            Layout.fillWidth: true
                                        }
                                        FluentBtn {
                                            text: "停止运行"
                                            enabled: lanManager.selectedIp.length > 0
                                            onClicked: lanManager.stopApp()
                                        }
                                        FluentBtn {
                                            text: "刷新列表"
                                            enabled: lanManager.selectedIp.length > 0
                                            onClicked: {
                                                lanManager.refreshApps()
                                                lanManager.fetchLogs()
                                            }
                                        }
                                    }

                                    ListView {
                                        id: appList
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        clip: true
                                        spacing: 6
                                        model: lanManager.remoteApps

                                        delegate: Rectangle {
                                            required property var modelData
                                            width: appList.width
                                            height: 48
                                            radius: 10
                                            color: modelData.active ? accentTint : cardElevated
                                            border.color: modelData.active ? accentColor : cardStroke

                                            RowLayout {
                                                anchors.fill: parent
                                                anchors.leftMargin: 12
                                                anchors.rightMargin: 10
                                                spacing: 10

                                                Rectangle {
                                                    width: 7; height: 7; radius: 4
                                                    color: modelData.active ? statusGreen : textTertiary
                                                }
                                                Label {
                                                    text: modelData.name
                                                    font.pixelSize: 13
                                                    font.weight: modelData.active ? Font.DemiBold : Font.Normal
                                                    color: textPrimary
                                                    Layout.fillWidth: true
                                                }
                                                Label {
                                                    text: modelData.builtin ? "内置固件" : "SPIFFS"
                                                    font.pixelSize: 11
                                                    color: modelData.builtin ? accentColor : textSecondary
                                                }
                                                Label {
                                                    text: Math.max(1, Math.round(modelData.size / 1024)) + " KB"
                                                    font.pixelSize: 11
                                                    color: textSecondary
                                                }
                                                FluentBtn {
                                                    text: modelData.active ? "重启" : "运行"
                                                    highlighted: !modelData.active
                                                    onClicked: lanManager.switchApp(modelData.name)
                                                }
                                                FluentBtn {
                                                    text: "删除"
                                                    visible: !modelData.builtin
                                                    onClicked: lanManager.deleteApp(modelData.name)
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            FluentCard {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                Layout.preferredHeight: 2

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.margins: 14
                                    spacing: 8

                                    RowLayout {
                                        Layout.fillWidth: true
                                        Label {
                                            text: "设备实时日志 (/api/logs)"
                                            font.pixelSize: 13
                                            font.weight: Font.DemiBold
                                            color: textPrimary
                                            Layout.fillWidth: true
                                        }
                                        FluentBtn {
                                            text: "刷新日志"
                                            enabled: lanManager.selectedIp.length > 0
                                            onClicked: lanManager.fetchLogs()
                                        }
                                    }

                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        radius: 10
                                        color: terminalBg
                                        border.color: cardStroke
                                        ScrollView {
                                            anchors.fill: parent
                                            anchors.margins: 4
                                            TextArea {
                                                readOnly: true
                                                text: lanManager.remoteLogs
                                                color: "#D4D4D4"
                                                font.family: "Menlo"
                                                font.pixelSize: 11
                                                background: Item {}
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // ───────────────────────────────────────────────
                // PAGE 2: USB 烧录与串口配网 (Stepped Settings Cards)
                // ───────────────────────────────────────────────
                ColumnLayout {
                    spacing: 16

                    RowLayout {
                        Layout.fillWidth: true
                        ColumnLayout {
                            spacing: 2
                            Layout.fillWidth: true
                            Label {
                                text: "USB 固件烧录与串口配网"
                                font.pixelSize: 22
                                font.bold: true
                                color: textPrimary
                            }
                            Label {
                                text: "通过 USB 向 ESP32-S3 写入 esp32-wasm-runtime（保留 NVS 与 /wasm 分区），并下发 Wi-Fi 凭据与 API Token"
                                font.pixelSize: 12
                                color: textSecondary
                                elide: Text.ElideRight
                                Layout.fillWidth: true
                            }
                        }
                        StatusChip {
                            labelText: usbFlasher.connected ? ("已连接 " + shortPath(usbFlasher.activePort)) : "串口未打开"
                            dotColor: usbFlasher.connected ? statusGreen : textTertiary
                        }
                        FluentBtn {
                            text: "刷新串口"
                            onClicked: usbFlasher.refreshPorts()
                        }
                    }

                    ScrollView {
                        id: usbScroll
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        clip: true

                        ColumnLayout {
                            width: Math.max(480, Math.min(usbScroll.availableWidth - 12, 860))
                            spacing: 14

                            // Step 1 Card: USB Flasher
                            FluentCard {
                                Layout.fillWidth: true
                                implicitHeight: flashCol.implicitHeight + 32

                                ColumnLayout {
                                    id: flashCol
                                    anchors.fill: parent
                                    anchors.margins: 16
                                    spacing: 12

                                    Label {
                                        text: "1. 选择串口与固件镜像（0x0 / 0x8000 / 0x10000）"
                                        font.pixelSize: 14
                                        font.weight: Font.DemiBold
                                        color: textPrimary
                                    }

                                    GridLayout {
                                        Layout.fillWidth: true
                                        columns: 3
                                        columnSpacing: 10
                                        rowSpacing: 10

                                        Label { text: "目标串口:"; color: textSecondary; font.pixelSize: 12 }
                                        ComboBox {
                                            id: portCombo
                                            Layout.fillWidth: true
                                            model: usbFlasher.ports
                                            textRole: "label"
                                        }
                                        FluentBtn {
                                            text: usbFlasher.connected ? "关闭串口" : "打开串口监视"
                                            enabled: !usbFlasher.busy && selectedPort.length > 0
                                            onClicked: {
                                                if (usbFlasher.connected) {
                                                    usbFlasher.closeMonitor()
                                                } else {
                                                    usbFlasher.openMonitor(selectedPort, 115200)
                                                }
                                            }
                                        }

                                        Label { text: "固件包目录:"; color: textSecondary; font.pixelSize: 12 }
                                        FluentInput {
                                            id: bundleDirField
                                            Layout.fillWidth: true
                                            text: usbFlasher.defaultBundleDir
                                            placeholderText: "zig-out/esp32s3/runtime-bundle"
                                        }
                                        FluentBtn {
                                            text: "浏览..."
                                            onClicked: bundleFolderDialog.open()
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 12
                                        FluentBtn {
                                            text: usbFlasher.busy ? "正在烧录..." : "刷入 esp32-wasm-runtime"
                                            enabled: !usbFlasher.busy && selectedPort.length > 0
                                            highlighted: enabled
                                            onClicked: usbFlasher.flashBundle(selectedPort, bundleDirField.text)
                                        }
                                        ProgressBar {
                                            Layout.fillWidth: true
                                            from: 0
                                            to: 100
                                            value: usbFlasher.progress
                                        }
                                        Label {
                                            text: usbFlasher.progress + "%"
                                            font.pixelSize: 12
                                            color: textSecondary
                                            Layout.preferredWidth: 38
                                        }
                                    }

                                    Label {
                                        text: "状态: " + usbFlasher.statusText
                                        font.pixelSize: 12
                                        color: textSecondary
                                    }
                                }
                            }

                            // Step 2 Card: Wi-Fi & Token Provisioning
                            FluentCard {
                                Layout.fillWidth: true
                                implicitHeight: provCol.implicitHeight + 32

                                ColumnLayout {
                                    id: provCol
                                    anchors.fill: parent
                                    anchors.margins: 16
                                    spacing: 12

                                    RowLayout {
                                        Layout.fillWidth: true
                                        Label {
                                            text: "2. 串口下发 Wi-Fi 凭据与 API Token"
                                            font.pixelSize: 14
                                            font.weight: Font.DemiBold
                                            color: textPrimary
                                            Layout.fillWidth: true
                                        }
                                        FluentBtn {
                                            text: "读取设备信息 (DEV_INFO)"
                                            enabled: usbFlasher.connected
                                            onClicked: usbFlasher.sendSerialCommand("DEV_INFO")
                                        }
                                        FluentBtn {
                                            text: "运行片上自检 (RUN_TESTS)"
                                            enabled: usbFlasher.connected
                                            onClicked: usbFlasher.sendSerialCommand("RUN_TESTS")
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 10
                                        FluentInput {
                                            id: wifiSsidField
                                            Layout.fillWidth: true
                                            placeholderText: "Wi-Fi SSID"
                                        }
                                        FluentInput {
                                            id: wifiPassField
                                            Layout.fillWidth: true
                                            echoMode: TextInput.Password
                                            placeholderText: "Wi-Fi 密码"
                                        }
                                        FluentBtn {
                                            text: "写入 Wi-Fi 并重连"
                                            enabled: usbFlasher.connected && wifiSsidField.text.length > 0
                                            highlighted: enabled
                                            onClicked: usbFlasher.provisionWifi(wifiSsidField.text, wifiPassField.text)
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 10
                                        FluentInput {
                                            id: usbTokenField
                                            Layout.fillWidth: true
                                            placeholderText: "可选 API Token（留空并提交则清除鉴权）"
                                            echoMode: TextInput.Password
                                        }
                                        FluentBtn {
                                            text: "设置 / 清除 Token"
                                            enabled: usbFlasher.connected
                                            onClicked: {
                                                usbFlasher.provisionToken(usbTokenField.text)
                                                lanTokenField.text = usbTokenField.text
                                                lanManager.authToken = usbTokenField.text
                                            }
                                        }
                                    }
                                }
                            }

                            // Step 3 Card: Serial Terminal
                            FluentCard {
                                Layout.fillWidth: true
                                implicitHeight: 260

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.margins: 16
                                    spacing: 10

                                    Label {
                                        text: "3. 串口控制台终端"
                                        font.pixelSize: 14
                                        font.weight: Font.DemiBold
                                        color: textPrimary
                                    }

                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        radius: 10
                                        color: terminalBg
                                        border.color: cardStroke

                                        ScrollView {
                                            anchors.fill: parent
                                            anchors.margins: 4
                                            Flickable {
                                                id: usbFlick
                                                contentWidth: width
                                                contentHeight: usbLogArea.implicitHeight
                                                clip: true
                                                TextArea {
                                                    id: usbLogArea
                                                    width: usbFlick.width
                                                    readOnly: true
                                                    wrapMode: TextEdit.WrapAnywhere
                                                    text: consoleText
                                                    color: "#D4D4D4"
                                                    font.family: "Menlo"
                                                    font.pixelSize: 11
                                                    background: Item {}
                                                }
                                            }
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 8
                                        FluentInput {
                                            id: serialCmdField
                                            Layout.fillWidth: true
                                            placeholderText: "输入串口指令（如 DEV_INFO / APP_SWITCH @lvgl_demo.wasm / RUN_TESTS）"
                                            enabled: usbFlasher.connected
                                            onAccepted: {
                                                usbFlasher.sendSerialCommand(text)
                                                text = ""
                                            }
                                        }
                                        FluentBtn {
                                            text: "发送"
                                            enabled: usbFlasher.connected && serialCmdField.text.length > 0
                                            onClicked: {
                                                usbFlasher.sendSerialCommand(serialCmdField.text)
                                                serialCmdField.text = ""
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // ───────────────────────────────────────────────
                // PAGE 3: 运行控制台 (Filterable Console)
                // ───────────────────────────────────────────────
                ColumnLayout {
                    spacing: 14

                    RowLayout {
                        Layout.fillWidth: true
                        ColumnLayout {
                            spacing: 2
                            Layout.fillWidth: true
                            Label {
                                text: "统一运行控制台"
                                font.pixelSize: 22
                                font.bold: true
                                color: textPrimary
                            }
                            Label {
                                text: "汇总 USB 烧录、ESP32 串口输出、LAN OTA 操作与桌面模拟器日志"
                                font.pixelSize: 12
                                color: textSecondary
                            }
                        }

                        Repeater {
                            model: [
                                { key: "ALL", label: "全部" },
                                { key: "USB", label: "USB / 串口" },
                                { key: "LAN", label: "LAN OTA" },
                                { key: "SIM", label: "模拟器" }
                            ]
                            delegate: FluentBtn {
                                required property var modelData
                                text: modelData.label
                                checkable: true
                                checked: consoleFilter === modelData.key
                                onClicked: {
                                    consoleFilter = modelData.key
                                    rebuildConsoleText()
                                }
                            }
                        }

                        FluentBtn {
                            text: "清空日志"
                            onClicked: {
                                logEntries = []
                                consoleText = ""
                            }
                        }
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        radius: 12
                        color: terminalBg
                        border.color: cardStroke

                        ScrollView {
                            anchors.fill: parent
                            anchors.margins: 6
                            Flickable {
                                id: consoleFlick
                                contentWidth: width
                                contentHeight: consoleArea.implicitHeight
                                clip: true
                                TextArea {
                                    id: consoleArea
                                    width: consoleFlick.width
                                    readOnly: true
                                    wrapMode: TextEdit.WrapAnywhere
                                    text: consoleText
                                    color: "#D4D4D4"
                                    font.family: "Menlo"
                                    font.pixelSize: 12
                                    background: Item {}
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
