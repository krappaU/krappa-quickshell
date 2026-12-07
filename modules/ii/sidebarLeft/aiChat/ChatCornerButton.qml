import qs.modules.common
import qs.modules.common.widgets
import QtQuick

// Small round icon button floating over the corners of the chat
RippleButton {
    id: root
    property string symbol
    property string tooltipText

    z: 2
    implicitWidth: 38
    implicitHeight: 38
    buttonRadius: Appearance.rounding.small
    colBackground: Appearance.colors.colLayer2
    colBackgroundHover: Appearance.colors.colLayer2Hover
    colRipple: Appearance.colors.colLayer2Active
    opacity: enabled ? 1 : 0.5

    contentItem: MaterialSymbol {
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        iconSize: Appearance.font.pixelSize.larger
        text: root.symbol
        color: Appearance.colors.colOnLayer2
    }

    StyledToolTip {
        text: root.tooltipText
    }
}
