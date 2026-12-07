import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell

/**
 * Chat history: the saved chat sessions (Ai.sessions), newest first, with search, rename and delete.
 * Covers the message list while shown.
 */
Rectangle {
    id: root
    property bool shown: false
    signal closeRequested()

    color: Appearance.colors.colLayer1
    radius: Appearance.rounding.small
    opacity: shown ? 1 : 0
    visible: opacity > 0
    Behavior on opacity {
        animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
    }

    onShownChanged: {
        if (shown) {
            searchField.text = "";
            searchField.forceActiveFocus();
        }
    }

    // Swallow clicks and scrolling so they don't reach the messages underneath
    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.AllButtons
        onWheel: wheel => wheel.accepted = true
    }

    property var filteredSessions: {
        const query = searchField.text.trim().toLowerCase();
        if (query.length === 0) return Ai.sessions;
        return Ai.sessions.filter(session => {
            const modelName = Ai.models[session.model]?.name ?? session.model ?? "";
            return `${session.title} ${modelName}`.toLowerCase().includes(query);
        });
    }

    function formatTime(ms) {
        if (!ms) return "";
        const date = new Date(ms);
        const now = new Date();
        const startOfToday = new Date(now.getFullYear(), now.getMonth(), now.getDate()).getTime();
        const day = 24 * 60 * 60 * 1000;
        if (ms >= startOfToday) return Qt.formatDateTime(date, "hh:mm");
        if (ms >= startOfToday - day) return Translation.tr("Yesterday %1").arg(Qt.formatDateTime(date, "hh:mm"));
        if (ms >= startOfToday - 6 * day) return Qt.formatDateTime(date, "ddd hh:mm");
        if (date.getFullYear() === now.getFullYear()) return Qt.formatDateTime(date, "d MMM");
        return Qt.formatDateTime(date, "d MMM yyyy");
    }

    function openSession(id) {
        Ai.openSession(id);
        root.closeRequested();
    }

    ColumnLayout {
        anchors {
            fill: parent
            margins: 8
        }
        spacing: 8

        RowLayout { // Header
            Layout.fillWidth: true
            spacing: 4

            StyledText {
                Layout.fillWidth: true
                Layout.leftMargin: 4
                text: Translation.tr("Chat history")
                font {
                    family: Appearance.font.family.title
                    pixelSize: Appearance.font.pixelSize.title
                    variableAxes: Appearance.font.variableAxes.title
                }
                color: Appearance.colors.colOnLayer1
            }

            AiMessageControlButton {
                implicitHeight: 36
                buttonIcon: "edit_square"
                onClicked: {
                    Ai.newChat();
                    root.closeRequested();
                }
                StyledToolTip {
                    text: Translation.tr("New chat")
                }
            }

            AiMessageControlButton {
                implicitHeight: 36
                buttonIcon: "close"
                onClicked: root.closeRequested()
                StyledToolTip {
                    text: Translation.tr("Close (Esc)")
                }
            }
        }

        ToolbarTextField {
            id: searchField
            Layout.fillWidth: true
            Layout.fillHeight: false
            implicitHeight: 40
            placeholderText: Translation.tr("Search chats")
            colBackground: Appearance.colors.colLayer2

            Keys.onPressed: event => {
                if (event.key === Qt.Key_Escape) {
                    if (searchField.text.length > 0) searchField.text = "";
                    else root.closeRequested();
                    event.accepted = true;
                } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                    if (root.filteredSessions.length > 0) root.openSession(root.filteredSessions[0].id);
                    event.accepted = true;
                }
            }
        }

        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true

            StyledListView {
                id: sessionListView
                anchors.fill: parent
                clip: true
                spacing: 4
                popin: false
                animateAppearance: false

                model: ScriptModel {
                    values: root.filteredSessions
                    objectProp: "id"
                }

                delegate: RippleButton {
                    id: sessionItem
                    required property var modelData
                    property bool current: modelData.id === Ai.currentSessionId
                    property bool renaming: false
                    property bool confirmingDelete: false

                    width: sessionListView.width
                    implicitHeight: sessionRow.implicitHeight + 8 * 2
                    buttonRadius: Appearance.rounding.small
                    toggled: current
                    colBackground: Appearance.colors.colLayer2
                    colBackgroundHover: Appearance.colors.colLayer2Hover
                    colRipple: Appearance.colors.colLayer2Active
                    colBackgroundToggled: Appearance.colors.colSecondaryContainer
                    colBackgroundToggledHover: Appearance.colors.colSecondaryContainerHover
                    colRippleToggled: Appearance.colors.colSecondaryContainerActive

                    onClicked: {
                        if (!sessionItem.renaming) root.openSession(sessionItem.modelData.id);
                    }

                    function finishRename(save) {
                        if (save) Ai.renameSession(sessionItem.modelData.id, renameField.text);
                        sessionItem.renaming = false;
                        searchField.forceActiveFocus();
                    }

                    Timer {
                        id: deleteConfirmTimer
                        interval: 3000
                        onTriggered: sessionItem.confirmingDelete = false
                    }

                    contentItem: RowLayout {
                        id: sessionRow
                        anchors {
                            fill: parent
                            leftMargin: 12
                            rightMargin: 6
                        }
                        spacing: 4

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 2

                            StyledText {
                                visible: !sessionItem.renaming
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                                text: sessionItem.modelData.title || Translation.tr("Untitled chat")
                                font.pixelSize: Appearance.font.pixelSize.normal
                                font.weight: sessionItem.current ? Font.DemiBold : Font.Normal
                                color: sessionItem.current ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnLayer2
                            }

                            ToolbarTextField {
                                id: renameField
                                visible: sessionItem.renaming
                                Layout.fillWidth: true
                                Layout.fillHeight: false
                                implicitHeight: 32
                                padding: 6
                                colBackground: Appearance.colors.colLayer3
                                Keys.onPressed: event => {
                                    if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                        sessionItem.finishRename(true);
                                        event.accepted = true;
                                    } else if (event.key === Qt.Key_Escape) {
                                        sessionItem.finishRename(false);
                                        event.accepted = true;
                                    }
                                }
                            }

                            StyledText {
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                color: sessionItem.current ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colSubtext
                                text: [
                                    Ai.models[sessionItem.modelData.model]?.name ?? sessionItem.modelData.model,
                                    root.formatTime(sessionItem.modelData.updated),
                                    Translation.tr("%1 messages").arg(sessionItem.modelData.messageCount),
                                ].filter(part => part && String(part).length > 0).join(" · ")
                            }
                        }

                        AiMessageControlButton {
                            implicitHeight: 32
                            buttonIcon: sessionItem.renaming ? "check" : "edit"
                            onClicked: {
                                if (sessionItem.renaming) {
                                    sessionItem.finishRename(true);
                                } else {
                                    renameField.text = sessionItem.modelData.title;
                                    sessionItem.renaming = true;
                                    renameField.forceActiveFocus();
                                    renameField.selectAll();
                                }
                            }
                            StyledToolTip {
                                text: sessionItem.renaming ? Translation.tr("Save name") : Translation.tr("Rename")
                            }
                        }

                        AiMessageControlButton {
                            implicitHeight: 32
                            buttonIcon: sessionItem.confirmingDelete ? "delete_forever" : "delete"
                            activated: sessionItem.confirmingDelete
                            onClicked: {
                                if (sessionItem.confirmingDelete) {
                                    deleteConfirmTimer.stop();
                                    Ai.deleteSession(sessionItem.modelData.id);
                                } else {
                                    sessionItem.confirmingDelete = true;
                                    deleteConfirmTimer.restart();
                                }
                            }
                            StyledToolTip {
                                text: sessionItem.confirmingDelete ? Translation.tr("Click again to delete") : Translation.tr("Delete")
                            }
                        }
                    }
                }
            }

            PagePlaceholder {
                shown: root.filteredSessions.length === 0
                icon: searchField.text.length > 0 ? "search_off" : "history"
                title: searchField.text.length > 0 ? Translation.tr("No matching chats") : Translation.tr("No chats yet")
                description: searchField.text.length > 0 ? "" : Translation.tr("Chats are saved here as you go")
                shape: MaterialShape.Shape.Cookie7Sided
            }
        }
    }
}
