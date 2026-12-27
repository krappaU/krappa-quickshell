import qs.modules.common
import qs.modules.common.widgets
import qs.services
import QtQuick
import QtQuick.Layouts

MouseArea {
    id: root

    property bool vertical: false

    implicitWidth: vertical ? Appearance.sizes.baseVerticalBarWidth : indicatorLayout.implicitWidth + 8
    implicitHeight: vertical ? indicatorLayout.implicitHeight + 8 : Appearance.sizes.barHeight

    hoverEnabled: !Config.options.bar.tooltips.clickToShow

    GridLayout {
        id: indicatorLayout
        anchors.centerIn: parent
        columns: root.vertical ? 1 : Math.max(1, PeripheralBatteries.devices.length)
        columnSpacing: 4
        rowSpacing: 4

        Repeater {
            model: PeripheralBatteries.devices

            delegate: RowLayout {
                required property var modelData
                spacing: 2

                MaterialSymbol {
                    text: modelData.icon
                    iconSize: Appearance.font.pixelSize.normal
                    color: modelData.percentage <= Config.options.battery.low
                        ? Appearance.colors.colError : Appearance.colors.colOnLayer2
                }
                StyledText {
                    text: `${Math.round(modelData.percentage)}%`
                    font.pixelSize: Appearance.font.pixelSize.smaller
                    color: modelData.percentage <= Config.options.battery.low
                        ? Appearance.colors.colError : Appearance.colors.colOnLayer2
                }
            }
        }
    }

    StyledPopup {
        hoverTarget: root

        ColumnLayout {
            anchors.centerIn: parent
            spacing: 4

            StyledPopupHeaderRow {
                icon: "devices"
                label: Translation.tr("Peripheral batteries")
            }

            Repeater {
                model: PeripheralBatteries.devices

                delegate: StyledPopupValueRow {
                    required property var modelData
                    icon: modelData.icon
                    label: modelData.name
                    value: `${Math.round(modelData.percentage)}%`
                }
            }
        }
    }
}
