import qs.modules.common
import qs.modules.common.widgets
import qs.services
import QtQuick

/**
 * Switches one AI tool (Ai.enabledTools) on or off. Shown only for models that can use the tool.
 */
GroupButton {
    id: root
    required property string tool
    property string symbol: "build"
    property bool warning: false // On, but can't work as set up (e.g. search without a SearXNG address)
    property string warningText: ""

    visible: Ai.availableTools.includes(root.tool)
    toggled: Ai.toolEnabled(root.tool)

    horizontalPadding: 6
    verticalPadding: 4
    baseWidth: contentItem.implicitWidth + horizontalPadding * 2
    clickedWidth: baseWidth + 10
    baseHeight: contentItem.implicitHeight + verticalPadding * 2
    buttonRadius: down ? Appearance.rounding.verysmall : Appearance.rounding.small

    colBackground: Appearance.colors.colLayer2
    colBackgroundHover: Appearance.colors.colLayer2Hover
    colBackgroundActive: Appearance.colors.colLayer2Active

    downAction: () => {
        Ai.toggleTool(root.tool);
    }

    contentItem: MaterialSymbol {
        horizontalAlignment: Text.AlignHCenter
        text: root.toggled && root.warning ? "warning" : root.symbol
        iconSize: Appearance.font.pixelSize.larger
        fill: root.toggled ? 1 : 0
        color: root.toggled ? Appearance.colors.colOnPrimary : Appearance.m3colors.m3onSurface
    }

    StyledToolTip {
        text: [
            `${Ai.toolNames[root.tool] ?? root.tool}: ${root.toggled ? Translation.tr("on") : Translation.tr("off")}`,
            Ai.toolDescriptions[root.tool] ?? "",
            (root.toggled && root.warning) ? root.warningText : "",
            Translation.tr("Click or use %1 to switch").arg(`/tool ${root.tool}`),
        ].filter(line => line.length > 0).join("\n")
    }
}
