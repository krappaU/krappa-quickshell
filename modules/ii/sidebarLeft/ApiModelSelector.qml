import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions
import qs.services
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

/**
 * The current model, as a button that opens a list of the models to switch to, grouped by where
 * they come from (Ai.modelSources). Same as /model MODEL, without the chat message.
 */
RippleButton {
    id: root
    property string commandPrefix: "/"
    property real maxTextWidth: 180
    signal closed() // The list closed (picked or dismissed): give the focus back to the input

    readonly property var sourceNames: ({
        "claude-cli": Translation.tr("Claude CLI"),
        "ollama": Translation.tr("Ollama"),
        "llama-swap": Translation.tr("llama-swap"),
        "extra": Translation.tr("Other models"),
    })
    // Headers and models in one list, in Ai.modelList's order (by source)
    readonly property var entries: {
        const result = [];
        let lastSource = null;
        for (const id of Ai.modelList) {
            const source = Ai.modelSources[id] ?? "extra";
            if (source !== lastSource) {
                result.push({ header: true, label: root.sourceNames[source] ?? source });
                lastSource = source;
            }
            result.push({ header: false, id: id });
        }
        return result;
    }

    implicitHeight: buttonRow.implicitHeight + 4 * 2
    implicitWidth: buttonRow.implicitWidth + 6 * 2
    buttonRadius: Appearance.rounding.small
    colBackground: modelMenu.opened ? Appearance.colors.colLayer2Hover : ColorUtils.transparentize(Appearance.colors.colLayer2Hover, 1)
    colBackgroundHover: Appearance.colors.colLayer2Hover
    colRipple: Appearance.colors.colLayer2Active

    onClicked: {
        if (modelMenu.opened) {
            modelMenu.close();
            return;
        }
        Ai.refreshModels(); // Pick up models pulled or removed since the sidebar opened
        modelMenu.open();
    }

    contentItem: RowLayout {
        id: buttonRow
        spacing: 4

        ModelIcon {
            iconName: Ai.currentModel?.icon ?? ""
            color: Appearance.m3colors.m3onSurface
        }
        StyledText {
            Layout.maximumWidth: root.maxTextWidth
            font.pixelSize: Appearance.font.pixelSize.smaller
            color: Appearance.m3colors.m3onSurface
            elide: Text.ElideRight
            text: Ai.currentModel?.name ?? Translation.tr("No model")
            animateChange: true
        }
        MaterialSymbol {
            text: "keyboard_arrow_up"
            iconSize: Appearance.font.pixelSize.normal
            color: Appearance.m3colors.m3onSurface
            rotation: modelMenu.opened ? 180 : 0
            Behavior on rotation {
                animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
            }
        }
    }

    StyledToolTip {
        extraVisibleCondition: !modelMenu.visible
        text: Translation.tr("Current model: %1\nClick to switch, or use %2model MODEL")
            .arg(Ai.currentModel?.name ?? Translation.tr("No model")).arg(root.commandPrefix)
    }

    // A model's icon (an svg in assets/icons, e.g. spark-symbolic), or a symbol when it has none
    component ModelIcon: Item {
        id: modelIcon
        property string iconName: ""
        property color color
        implicitWidth: Appearance.font.pixelSize.normal
        implicitHeight: Appearance.font.pixelSize.normal

        Loader {
            anchors.fill: parent
            active: modelIcon.iconName.length > 0
            sourceComponent: CustomIcon {
                source: modelIcon.iconName
                colorize: true
                color: modelIcon.color
            }
        }
        MaterialSymbol {
            anchors.centerIn: parent
            visible: modelIcon.iconName.length === 0
            text: "api"
            iconSize: Appearance.font.pixelSize.normal
            color: modelIcon.color
        }
    }

    Popup {
        id: modelMenu
        // Above the button, kept inside the sidebar's window
        x: 0
        y: -height - 6
        margins: 6
        width: Math.max(root.width, 280)
        height: Math.min(menuColumn.implicitHeight + topPadding + bottomPadding, 420)
        padding: 6
        focus: true
        onClosed: root.closed()

        enter: Transition {
            PropertyAnimation {
                properties: "opacity"
                from: 0
                to: 1
                duration: Appearance.animation.elementMoveFast.duration
                easing.type: Easing.BezierSpline
                easing.bezierCurve: Appearance.animation.elementMoveFast.bezierCurve
            }
        }
        exit: Transition {
            PropertyAnimation {
                properties: "opacity"
                to: 0
                duration: Appearance.animation.elementMoveFast.duration
                easing.type: Easing.BezierSpline
                easing.bezierCurve: Appearance.animation.elementMoveFast.bezierCurve
            }
        }

        background: Item {
            StyledRectangularShadow {
                target: menuBackground
            }
            Rectangle {
                id: menuBackground
                anchors.fill: parent
                radius: Appearance.rounding.normal
                color: Appearance.colors.colSurfaceContainerHigh
            }
        }

        contentItem: StyledFlickable {
            id: menuFlickable
            clip: true
            contentHeight: menuColumn.implicitHeight
            boundsBehavior: Flickable.StopAtBounds

            ColumnLayout {
                id: menuColumn
                width: menuFlickable.width
                spacing: 2

                StyledText {
                    visible: Ai.modelList.length === 0
                    Layout.fillWidth: true
                    Layout.margins: 10
                    color: Appearance.colors.colSubtext
                    wrapMode: Text.Wrap
                    text: Translation.tr("No models. Install the Claude CLI, pull an Ollama model, set up llama-swap or add one to ai.extraModels.")
                }

                Repeater {
                    model: modelMenu.visible ? root.entries : []
                    delegate: Loader {
                        id: entryLoader
                        required property var modelData
                        Layout.fillWidth: true
                        sourceComponent: modelData.header ? sectionHeader : modelItem

                        Component {
                            id: sectionHeader
                            StyledText {
                                topPadding: 6
                                leftPadding: 10
                                bottomPadding: 2
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                color: Appearance.colors.colSubtext
                                text: entryLoader.modelData.label
                            }
                        }

                        Component {
                            id: modelItem
                            RippleButton {
                                id: modelButton
                                readonly property var model: Ai.models[entryLoader.modelData.id]
                                readonly property bool current: entryLoader.modelData.id === Ai.currentModelId
                                readonly property bool needsKey: (model?.requires_key ?? false) && Ai.apiKeysLoaded && !((Ai.apiKeys[model?.key_id] ?? "").length > 0)
                                readonly property color colText: current ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnLayer3

                                implicitHeight: 36
                                buttonRadius: Appearance.rounding.small
                                toggled: current
                                colBackground: ColorUtils.transparentize(Appearance.colors.colLayer3, 1)
                                colBackgroundHover: Appearance.colors.colLayer3Hover
                                colRipple: Appearance.colors.colLayer3Active
                                colBackgroundToggled: Appearance.colors.colSecondaryContainer
                                colBackgroundToggledHover: Appearance.colors.colSecondaryContainerHover
                                colRippleToggled: Appearance.colors.colSecondaryContainerActive

                                onClicked: {
                                    if (!modelButton.current) Ai.setModel(entryLoader.modelData.id, false);
                                    modelMenu.close();
                                }

                                contentItem: RowLayout {
                                    spacing: 10
                                    ModelIcon {
                                        Layout.leftMargin: 4
                                        iconName: modelButton.model?.icon ?? ""
                                        color: modelButton.colText
                                    }
                                    StyledText {
                                        Layout.fillWidth: true
                                        color: modelButton.colText
                                        elide: Text.ElideRight
                                        text: modelButton.model?.name ?? entryLoader.modelData.id
                                    }
                                    MaterialSymbol {
                                        visible: modelButton.needsKey
                                        text: "key_off"
                                        iconSize: Appearance.font.pixelSize.normal
                                        color: Appearance.colors.colSubtext
                                    }
                                    MaterialSymbol {
                                        visible: modelButton.current
                                        Layout.rightMargin: 4
                                        text: "check"
                                        iconSize: Appearance.font.pixelSize.normal
                                        color: modelButton.colText
                                    }
                                }

                                StyledToolTip {
                                    text: [
                                        modelButton.model?.description ?? "",
                                        modelButton.needsKey ? Translation.tr("Needs an API key: set it with /key YOUR_API_KEY") : "",
                                    ].filter(line => line.length > 0).join("\n")
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
