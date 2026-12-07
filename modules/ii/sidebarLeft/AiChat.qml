import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions
import qs.modules.ii.sidebarLeft.aiChat
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Qt5Compat.GraphicalEffects
import Quickshell
import Quickshell.Io

Item {
    id: root
    property real padding: 4
    property var inputField: messageInputField
    property string commandPrefix: "/"

    property var suggestionQuery: ""
    property var suggestionList: []
    property bool historyShown: false

    function closeHistory() {
        root.historyShown = false;
        messageInputField.forceActiveFocus();
    }

    onFocusChanged: focus => {
        if (focus) {
            root.inputField.forceActiveFocus();
        }
    }

    Keys.onPressed: event => {
        messageInputField.forceActiveFocus();
        if (event.modifiers === Qt.NoModifier) {
            if (event.key === Qt.Key_PageUp) {
                messageListView.smoothScrollBy(-messageListView.height / 2);
                event.accepted = true;
            } else if (event.key === Qt.Key_PageDown) {
                messageListView.smoothScrollBy(messageListView.height / 2);
                event.accepted = true;
            }
        }
        if ((event.modifiers & Qt.ControlModifier) && (event.modifiers & Qt.ShiftModifier) && event.key === Qt.Key_O) {
            Ai.newChat();
        }
    }

    property var allCommands: [
        {
            name: "attach",
            description: Translation.tr("Attach a file. Works with Gemini, Claude CLI models and (images only) Ollama models."),
            execute: args => {
                Ai.attachFile(args.join(" ").trim());
            }
        },
        {
            name: "model",
            description: Translation.tr("Choose model"),
            execute: args => {
                Ai.setModel(args[0]);
            }
        },
        {
            name: "tool",
            description: Translation.tr("Turn a tool on or off (functions, search), or list them"),
            execute: args => {
                Ai.toolCommand(args);
            }
        },
        {
            name: "prompt",
            description: Translation.tr("Set the system prompt for the model."),
            execute: args => {
                if (args.length === 0 || args[0] === "get") {
                    Ai.printPrompt();
                    return;
                }
                Ai.loadPrompt(args.join(" ").trim());
            }
        },
        {
            name: "key",
            description: Translation.tr("Set API key"),
            execute: args => {
                if (args[0] == "get") {
                    Ai.printApiKey();
                } else {
                    Ai.setApiKey(args[0]);
                }
            }
        },
        {
            name: "save",
            description: Translation.tr("Save chat"),
            execute: args => {
                const joinedArgs = args.join(" ");
                if (joinedArgs.trim().length == 0) {
                    Ai.addMessage(Translation.tr("Usage: %1save CHAT_NAME").arg(root.commandPrefix), Ai.interfaceRole);
                    return;
                }
                Ai.saveChat(joinedArgs);
            }
        },
        {
            name: "load",
            description: Translation.tr("Load chat"),
            execute: args => {
                const joinedArgs = args.join(" ");
                if (joinedArgs.trim().length == 0) {
                    Ai.addMessage(Translation.tr("Usage: %1load CHAT_NAME").arg(root.commandPrefix), Ai.interfaceRole);
                    return;
                }
                Ai.loadChat(joinedArgs);
            }
        },
        {
            name: "clear",
            description: Translation.tr("Start a new chat (this one stays in the history)"),
            execute: () => {
                Ai.newChat();
            }
        },
        {
            name: "new",
            description: Translation.tr("Start a new chat (this one stays in the history)"),
            execute: () => {
                Ai.newChat();
            }
        },
        {
            name: "history",
            description: Translation.tr("Show saved chats"),
            execute: () => {
                root.historyShown = true;
            }
        },
        {
            name: "rename",
            description: Translation.tr("Rename this chat"),
            execute: args => {
                const title = args.join(" ").trim();
                if (title.length === 0) {
                    Ai.addMessage(Translation.tr("Usage: %1rename TITLE").arg(root.commandPrefix), Ai.interfaceRole);
                } else if (!Ai.currentSessionId) {
                    Ai.addMessage(Translation.tr("This chat isn't saved yet: send a message first"), Ai.interfaceRole);
                } else {
                    Ai.renameSession(Ai.currentSessionId, title);
                }
            }
        },
        {
            name: "stop",
            description: Translation.tr("Stop the response being generated"),
            execute: () => {
                if (!Ai.stopResponse()) Ai.addMessage(Translation.tr("Nothing to stop"), Ai.interfaceRole);
            }
        },
        {
            name: "effort",
            description: Translation.tr("Set the effort (thinking) level: Claude CLI and Ollama models"),
            execute: args => {
                if (args.length == 0 || args[0] == "get") {
                    Ai.printEffort();
                } else {
                    Ai.setEffort(args[0]);
                }
            }
        },
        {
            name: "refresh",
            description: Translation.tr("Reload the model list (Ollama models, Claude CLI)"),
            execute: () => {
                Ai.refreshModels(true);
            }
        },
        {
            name: "temp",
            description: Translation.tr("Set temperature (randomness) of the model. Values range between 0 to 2 for Gemini, 0 to 1 for other models. Default is 0.5."),
            execute: args => {
                // console.log(args)
                if (args.length == 0 || args[0] == "get") {
                    Ai.printTemperature();
                } else {
                    const temp = parseFloat(args[0]);
                    Ai.setTemperature(temp);
                }
            }
        },
        {
            name: "test",
            description: Translation.tr("Markdown test"),
            execute: () => {
                Ai.addMessage(`
<think>
A longer think block to test revealing animation
OwO wem ipsum dowo sit amet, consekituwet awipiscing ewit, sed do eiuwsmod tempow inwididunt ut wabowe et dowo mawa. Ut enim ad minim weniam, quis nostwud exeucitation uwuwamcow bowowis nisi ut awiquip ex ea commowo consequat. Duuis aute iwuwe dowo in wepwependewit in wowuptate velit esse ciwwum dowo eu fugiat nuwa pawiatuw. Excepteuw sint occaecat cupidatat non pwowoident, sunt in cuwpa qui officia desewunt mowit anim id est wabowum. Meouw! >w<
Mowe uwu wem ipsum!
</think>
## ✏️ Markdown test
### Formatting

- *Italic*, \`Monospace\`, **Bold**, [Link](https://example.com)
- Arch lincox icon <img src="${Quickshell.shellPath("assets/icons/arch-symbolic.svg")}" height="${Appearance.font.pixelSize.small}"/>

### Table

Quickshell vs AGS/Astal

|                          | Quickshell       | AGS/Astal         |
|--------------------------|------------------|-------------------|
| UI Toolkit               | Qt               | Gtk3/Gtk4         |
| Language                 | QML              | Js/Ts/Lua         |
| Reactivity               | Implied          | Needs declaration |
| Widget placement         | Mildly difficult | More intuitive    |
| Bluetooth & Wifi support | ❌               | ✅                |
| No-delay keybinds        | ✅               | ❌                |
| Development              | New APIs         | New syntax        |

### Code block

Just a hello world...

\`\`\`cpp
#include <bits/stdc++.h>
// This is intentionally very long to test scrolling
const std::string GREETING = \"UwU\";
int main(int argc, char* argv[]) {
    std::cout << GREETING;
}
\`\`\`

### LaTeX


Inline w/ dollar signs: $\\frac{1}{2} = \\frac{2}{4}$

Inline w/ double dollar signs: $$\\int_0^\\infty e^{-x^2} dx = \\frac{\\sqrt{\\pi}}{2}$$

Inline w/ backslash and square brackets \\[\\int_0^\\infty \\frac{1}{x^2} dx = \\infty\\]

Inline w/ backslash and round brackets \\(e^{i\\pi} + 1 = 0\\)
`, Ai.interfaceRole);
            }
        },
    ]

    function handleInput(inputText) {
        if (inputText.startsWith(root.commandPrefix)) {
            // Handle special commands
            const command = inputText.split(" ")[0].substring(1);
            const args = inputText.split(" ").slice(1);
            const commandObj = root.allCommands.find(cmd => cmd.name === `${command}`);
            if (commandObj) {
                commandObj.execute(args);
            } else {
                Ai.addMessage(Translation.tr("Unknown command: ") + command, Ai.interfaceRole);
            }
        } else {
            Ai.sendUserMessage(inputText);
        }

        // Always scroll to bottom when user sends a message
        messageListView.followOutput = true;
        messageListView.scrollToEnd();
    }

    // Pick up models pulled or deleted, or a Claude CLI installed, since the last look
    Connections {
        target: GlobalStates
        function onSidebarLeftOpenChanged() {
            if (GlobalStates.sidebarLeftOpen) Ai.refreshModels();
        }
    }

    function formatCost(value) {
        return `$${value < 0.01 ? value.toFixed(4) : value.toFixed(2)}`;
    }

    function formatRateLimitWindow(name, window) {
        if (!window) return "";
        const percent = Math.round((window.utilization ?? 0) * 100);
        const resets = window.resetsAt ? Qt.formatDateTime(new Date(window.resetsAt * 1000), "ddd hh:mm") : "?";
        return Translation.tr("%1: %2% used, resets %3").arg(name).arg(percent).arg(resets);
    }

    property var claudeRateLimitWindows: Ai.claudeRateLimit?.unifiedWindows ?? {}
    property real claudeUsagePercent: {
        const fiveHour = root.claudeRateLimitWindows.five_hour?.utilization ?? -1;
        const sevenDay = root.claudeRateLimitWindows.seven_day?.utilization ?? -1;
        const highest = Math.max(fiveHour, sevenDay);
        return highest < 0 ? -1 : Math.round(highest * 100);
    }

    Process {
        id: decodeImageAndAttachProc
        property string imageDecodePath: Directories.cliphistDecode
        property string imageDecodeFileName: "image"
        property string imageDecodeFilePath: `${imageDecodePath}/${imageDecodeFileName}`
        function handleEntry(entry: string) {
            imageDecodeFileName = parseInt(entry.match(/^(\d+)\t/)[1]);
            decodeImageAndAttachProc.exec(["bash", "-c", `[ -f ${imageDecodeFilePath} ] || echo '${StringUtils.shellSingleQuoteEscape(entry)}' | ${Cliphist.cliphistBinary} decode > '${imageDecodeFilePath}'`]);
        }
        onExited: (exitCode, exitStatus) => {
            if (exitCode === 0) {
                Ai.attachFile(imageDecodeFilePath);
            } else {
                console.error("[AiChat] Failed to decode image in clipboard content");
            }
        }
    }

    component StatusItem: MouseArea {
        id: statusItem
        property string icon
        property string statusText
        property string description
        hoverEnabled: true
        implicitHeight: statusItemRowLayout.implicitHeight
        implicitWidth: statusItemRowLayout.implicitWidth

        RowLayout {
            id: statusItemRowLayout
            spacing: 0
            MaterialSymbol {
                text: statusItem.icon
                iconSize: Appearance.font.pixelSize.huge
                color: Appearance.colors.colSubtext
            }
            StyledText {
                font.pixelSize: Appearance.font.pixelSize.small
                text: statusItem.statusText
                color: Appearance.colors.colSubtext
                animateChange: true
            }
        }

        StyledToolTip {
            text: statusItem.description
            extraVisibleCondition: false
            alternativeVisibleCondition: statusItem.containsMouse
        }
    }

    component StatusSeparator: Rectangle {
        implicitWidth: 4
        implicitHeight: 4
        radius: implicitWidth / 2
        color: Appearance.colors.colOutlineVariant
    }

    ColumnLayout {
        id: columnLayout
        anchors {
            fill: parent
            margins: root.padding
        }
        spacing: root.padding

        Item {
            // Messages
            Layout.fillWidth: true
            Layout.fillHeight: true
            layer.enabled: true
            layer.effect: OpacityMask {
                maskSource: Rectangle {
                    width: swipeView.width
                    height: swipeView.height
                    radius: Appearance.rounding.small
                }
            }

            StyledRectangularShadow {
                z: 1
                target: statusBg
                opacity: messageListView.atYBeginning ? 0 : 1
                visible: opacity > 0 && !root.historyShown
                Behavior on opacity {
                    animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
                }
            }
            Rectangle {
                id: statusBg
                z: 2
                visible: !root.historyShown
                anchors {
                    horizontalCenter: parent.horizontalCenter
                    top: parent.top
                    topMargin: 4
                }
                implicitWidth: statusRowLayout.implicitWidth + 10 * 2
                implicitHeight: Math.max(statusRowLayout.implicitHeight, 38)
                radius: Appearance.rounding.normal - root.padding
                color: messageListView.atYBeginning ? Appearance.colors.colLayer2 : Appearance.colors.colLayer2Base
                Behavior on color {
                    animation: Appearance.animation.elementMoveFast.colorAnimation.createObject(this)
                }
                RowLayout {
                    id: statusRowLayout
                    anchors.centerIn: parent
                    spacing: 10

                    property bool isClaudeCli: Ai.currentModel?.api_format === "claude-cli"
                    property bool showKey: Ai.currentModel?.requires_key ?? false
                    property bool showTemperature: !isClaudeCli
                    property bool showEffort: Ai.currentModelHasEffort
                    property bool showUsage: isClaudeCli && root.claudeUsagePercent >= 0
                    property bool showTokens: Ai.tokenCount.total > 0

                    StatusItem {
                        visible: statusRowLayout.showKey
                        icon: Ai.currentModelHasApiKey ? "key" : "key_off"
                        statusText: ""
                        description: Ai.currentModelHasApiKey ? Translation.tr("API key is set\nChange with /key YOUR_API_KEY") : Translation.tr("No API key\nSet it with /key YOUR_API_KEY")
                    }
                    StatusSeparator {
                        visible: statusRowLayout.showKey && statusRowLayout.showTemperature
                    }
                    StatusItem {
                        visible: statusRowLayout.showTemperature
                        icon: "device_thermostat"
                        statusText: Ai.temperature.toFixed(1)
                        description: Translation.tr("Temperature\nChange with /temp VALUE")
                    }
                    StatusSeparator {
                        visible: statusRowLayout.showEffort && (statusRowLayout.showKey || statusRowLayout.showTemperature)
                    }
                    StatusItem {
                        visible: statusRowLayout.showEffort
                        icon: "psychology"
                        statusText: Ai.currentEffort.length > 0 ? Ai.currentEffort : Translation.tr("default")
                        description: Translation.tr("Effort (thinking level)\nChange with /effort LEVEL")
                    }
                    StatusSeparator {
                        visible: statusRowLayout.showUsage && (statusRowLayout.showKey || statusRowLayout.showTemperature || statusRowLayout.showEffort)
                    }
                    StatusItem {
                        visible: statusRowLayout.showUsage
                        icon: "speed"
                        statusText: `${root.claudeUsagePercent}%`
                        description: [
                            Translation.tr("Claude subscription usage"),
                            root.formatRateLimitWindow(Translation.tr("5-hour limit"), root.claudeRateLimitWindows.five_hour),
                            root.formatRateLimitWindow(Translation.tr("Weekly limit"), root.claudeRateLimitWindows.seven_day),
                            (Ai.claudeRateLimit?.status ?? "allowed") !== "allowed" ? Translation.tr("Status: %1").arg(Ai.claudeRateLimit.status) : "",
                        ].filter(line => line.length > 0).join("\n")
                    }
                    StatusSeparator {
                        visible: statusRowLayout.showTokens
                    }
                    StatusItem {
                        visible: statusRowLayout.showTokens
                        icon: "token"
                        statusText: Ai.tokenCount.total
                        description: [
                            Translation.tr("Total token count\nInput: %1\nOutput: %2").arg(Ai.tokenCount.input).arg(Ai.tokenCount.output),
                            Ai.tokenCount.contextLength > 0 ? Translation.tr("Context window: %1").arg(Ai.tokenCount.contextLength) : "",
                            Ai.tokenCount.cost >= 0 ? Translation.tr("Cost at API prices: %1 last request, %2 this chat\n(covered by your subscription)").arg(root.formatCost(Ai.tokenCount.cost)).arg(root.formatCost(Ai.tokenCount.chatCost)) : "",
                        ].filter(line => line.length > 0).join("\n")
                    }
                }
            }

            ScrollEdgeFade {
                z: 1
                visible: !root.historyShown
                target: messageListView
                vertical: true
                // While following a reply, each new line leaves the view off the end until it has scrolled:
                // the end fade (and the scroll button) would flash on every line
                showEnd: !messageListView.atYEnd && !messageListView.followOutput
            }

            StyledListView { // Message list
                id: messageListView
                z: 0
                visible: !root.historyShown
                anchors.fill: parent
                spacing: 10
                popin: false
                topMargin: statusBg.implicitHeight + statusBg.anchors.topMargin * 2

                touchpadScrollFactor: Config.options.interactions.scrolling.touchpadScrollFactor * 1.4
                mouseScrollFactor: Config.options.interactions.scrolling.mouseScrollFactor * 1.4

                // Keep every message instantiated: with variable-height delegates created and destroyed while
                // scrolling, ListView keeps re-estimating its content height and the view jumps
                cacheBuffer: 100000

                // Follow streaming output while the view is at the bottom; stop once the user scrolls up.
                // Tracked as a flag: atYEnd is already false by the time contentHeightChanged arrives for
                // a chunk taller than the end tolerance, which used to make auto-scroll give up.
                property bool followOutput: true
                property bool autoScrolling: false
                // The running smooth scroll is following output, not the user's
                property bool followAnimating: false
                // animate: glide to the end instead of jumping. Each wrapped line of a streamed reply grows the
                // view by a line; jumping by that much (a frame late, after layout) looked like ghosting.
                function scrollToEnd(animate) {
                    if (dragging || (smoothScrolling && !followAnimating)) return; // The user is scrolling: don't yank the view
                    autoScrolling = true;
                    const distance = maxContentY() - contentY;
                    if ((animate || followAnimating) && distance > 0 && distance < height) {
                        smoothScrollTo(maxContentY()); // Retargets a glide that's still running
                        followAnimating = true;
                    } else { // Far away (a chat just opened) or not animated: jump
                        stopSmoothScroll();
                        positionViewAtEnd();
                    }
                    autoScrolling = false;
                }
                onSmoothScrollingChanged: {
                    if (!smoothScrolling) followAnimating = false;
                }
                function updateFollowOutput() {
                    followOutput = contentY >= maxContentY() - 2;
                }
                // Only user scrolling changes followOutput, not layout (e.g. the view getting its size)
                onContentYChanged: {
                    if (!autoScrolling && !followAnimating && (moving || smoothScrolling)) updateFollowOutput();
                }
                onUserScrolled: updateFollowOutput()
                onMovementEnded: updateFollowOutput()
                onContentHeightChanged: {
                    if (followOutput)
                        Qt.callLater(scrollToEnd, true);
                }
                onCountChanged: {
                    // Auto-scroll when new messages are added
                    if (followOutput)
                        Qt.callLater(scrollToEnd, true);
                }
                onHeightChanged: {
                    if (followOutput)
                        Qt.callLater(scrollToEnd);
                }

                add: null // Prevent function calls from being janky

                model: ScriptModel {
                    values: Ai.messageIDs.filter(id => {
                        const message = Ai.messageByID[id];
                        return message?.visibleToUser ?? true;
                    })
                }
                delegate: AiMessage {
                    required property var modelData
                    required property int index
                    messageIndex: index
                    messageData: {
                        Ai.messageByID[modelData];
                    }
                    messageInputField: root.inputField
                }
            }

            PagePlaceholder {
                z: 2
                shown: Ai.messageIDs.length === 0 && !root.historyShown
                icon: "neurology"
                title: Translation.tr("Large language models")
                description: Translation.tr("Type /key to get started with online models\nCtrl+O to expand sidebar\nCtrl+P to pin sidebar\nCtrl+D to detach sidebar")
                shape: MaterialShape.Shape.PixelCircle
            }

            ScrollToBottomButton {
                z: 3
                target: messageListView
                visible: opacity > 0 && !root.historyShown
                shown: !messageListView.atYEnd && !messageListView.followOutput
                downAction: () => {
                    messageListView.followOutput = true;
                    messageListView.scrollToEnd();
                }
            }

            ChatCornerButton { // Chat history
                anchors {
                    left: parent.left
                    top: parent.top
                    margins: 4
                }
                visible: !root.historyShown
                symbol: "history"
                tooltipText: Translation.tr("Chat history (%1history)").arg(root.commandPrefix)
                onClicked: root.historyShown = !root.historyShown
            }

            ChatCornerButton { // New chat
                anchors {
                    right: parent.right
                    top: parent.top
                    margins: 4
                }
                visible: !root.historyShown
                symbol: "edit_square"
                tooltipText: Translation.tr("New chat (%1new)").arg(root.commandPrefix)
                enabled: Ai.hasConversation()
                onClicked: Ai.newChat()
            }

            ChatHistoryPanel {
                z: 4
                anchors.fill: parent
                shown: root.historyShown
                onCloseRequested: root.closeHistory()
            }
        }

        DescriptionBox {
            text: root.suggestionList[suggestions.selectedIndex]?.description ?? ""
            showArrows: root.suggestionList.length > 1
        }

        FlowButtonGroup { // Suggestions
            id: suggestions
            visible: root.suggestionList.length > 0 && messageInputField.text.length > 0
            property int selectedIndex: 0
            Layout.fillWidth: true
            spacing: 5

            Repeater {
                id: suggestionRepeater
                model: {
                    suggestions.selectedIndex = 0;
                    return root.suggestionList.slice(0, 10);
                }
                delegate: ApiCommandButton {
                    id: commandButton
                    colBackground: suggestions.selectedIndex === index ? Appearance.colors.colSecondaryContainerHover : Appearance.colors.colSecondaryContainer
                    bounce: false
                    contentItem: StyledText {
                        font.pixelSize: Appearance.font.pixelSize.small
                        color: Appearance.m3colors.m3onSurface
                        horizontalAlignment: Text.AlignHCenter
                        text: modelData.displayName ?? modelData.name
                    }

                    onHoveredChanged: {
                        if (commandButton.hovered) {
                            suggestions.selectedIndex = index;
                        }
                    }
                    onClicked: {
                        suggestions.acceptSuggestion(modelData.name);
                    }
                }
            }

            function acceptSuggestion(word) {
                const words = messageInputField.text.trim().split(/\s+/);
                if (words.length > 0) {
                    words[words.length - 1] = word;
                } else {
                    words.push(word);
                }
                const updatedText = words.join(" ") + " ";
                messageInputField.text = updatedText;
                messageInputField.cursorPosition = messageInputField.text.length;
                messageInputField.forceActiveFocus();
            }

            function acceptSelectedWord() {
                if (suggestions.selectedIndex >= 0 && suggestions.selectedIndex < suggestionRepeater.count) {
                    const word = root.suggestionList[suggestions.selectedIndex].name;
                    suggestions.acceptSuggestion(word);
                }
            }
        }

        Rectangle { // Input area
            id: inputWrapper
            property real spacing: 5
            Layout.fillWidth: true
            radius: Appearance.rounding.normal - root.padding
            color: Appearance.colors.colLayer2
            implicitHeight: Math.max(inputFieldRowLayout.implicitHeight + inputFieldRowLayout.anchors.topMargin + commandButtonsRow.implicitHeight + commandButtonsRow.anchors.bottomMargin + spacing, 45) + (attachedFileIndicator.implicitHeight + spacing + attachedFileIndicator.anchors.topMargin)
            clip: true

            Behavior on implicitHeight {
                animation: Appearance.animation.elementMove.numberAnimation.createObject(this)
            }

            AttachedFileIndicator {
                id: attachedFileIndicator
                anchors {
                    top: parent.top
                    left: parent.left
                    right: parent.right
                    margins: visible ? 5 : 0
                }
                filePath: Ai.pendingFilePath
                onRemove: Ai.attachFile("")
            }

            RowLayout { // Input field and send button
                id: inputFieldRowLayout
                anchors {
                    top: attachedFileIndicator.bottom
                    left: parent.left
                    right: parent.right
                    topMargin: 5
                }
                spacing: 0

                StyledTextArea { // The actual TextArea
                    id: messageInputField
                    wrapMode: TextArea.Wrap
                    Layout.fillWidth: true
                    padding: 10
                    color: activeFocus ? Appearance.m3colors.m3onSurface : Appearance.m3colors.m3onSurfaceVariant
                    placeholderText: Translation.tr('Message the model... "%1" for commands').arg(root.commandPrefix)

                    background: null

                    onTextChanged: {
                        // Handle suggestions
                        if (messageInputField.text.length === 0) {
                            root.suggestionQuery = "";
                            root.suggestionList = [];
                            return;
                        } else if (messageInputField.text.startsWith(`${root.commandPrefix}model`)) {
                            root.suggestionQuery = messageInputField.text.split(" ")[1] ?? "";
                            const modelResults = Fuzzy.go(root.suggestionQuery, Ai.modelList.map(model => {
                                return {
                                    name: Fuzzy.prepare(model),
                                    obj: model
                                };
                            }), {
                                all: true,
                                key: "name"
                            });
                            root.suggestionList = modelResults.map(model => {
                                return {
                                    name: `${messageInputField.text.trim().split(" ").length == 1 ? (root.commandPrefix + "model ") : ""}${model.target}`,
                                    displayName: `${Ai.models[model.target].name}`,
                                    description: `${Ai.models[model.target].description}`
                                };
                            });
                        } else if (messageInputField.text.startsWith(`${root.commandPrefix}prompt`)) {
                            root.suggestionQuery = messageInputField.text.split(" ")[1] ?? "";
                            const promptFileResults = Fuzzy.go(root.suggestionQuery, Ai.promptFiles.map(file => {
                                return {
                                    name: Fuzzy.prepare(file),
                                    obj: file
                                };
                            }), {
                                all: true,
                                key: "name"
                            });
                            root.suggestionList = promptFileResults.map(file => {
                                return {
                                    name: `${messageInputField.text.trim().split(" ").length == 1 ? (root.commandPrefix + "prompt ") : ""}${file.target}`,
                                    displayName: `${FileUtils.trimFileExt(FileUtils.fileNameForPath(file.target))}`,
                                    description: Translation.tr("Load prompt from %1").arg(file.target)
                                };
                            });
                        } else if (messageInputField.text.startsWith(`${root.commandPrefix}save`)) {
                            root.suggestionQuery = messageInputField.text.split(" ")[1] ?? "";
                            const promptFileResults = Fuzzy.go(root.suggestionQuery, Ai.savedChats.map(file => {
                                return {
                                    name: Fuzzy.prepare(file),
                                    obj: file
                                };
                            }), {
                                all: true,
                                key: "name"
                            });
                            root.suggestionList = promptFileResults.map(file => {
                                const chatName = FileUtils.trimFileExt(FileUtils.fileNameForPath(file.target)).trim();
                                return {
                                    name: `${messageInputField.text.trim().split(" ").length == 1 ? (root.commandPrefix + "save ") : ""}${chatName}`,
                                    displayName: `${chatName}`,
                                    description: Translation.tr("Save chat to %1").arg(chatName)
                                };
                            });
                        } else if (messageInputField.text.startsWith(`${root.commandPrefix}load`)) {
                            root.suggestionQuery = messageInputField.text.split(" ")[1] ?? "";
                            const promptFileResults = Fuzzy.go(root.suggestionQuery, Ai.savedChats.map(file => {
                                return {
                                    name: Fuzzy.prepare(file),
                                    obj: file
                                };
                            }), {
                                all: true,
                                key: "name"
                            });
                            root.suggestionList = promptFileResults.map(file => {
                                const chatName = FileUtils.trimFileExt(FileUtils.fileNameForPath(file.target)).trim();
                                return {
                                    name: `${messageInputField.text.trim().split(" ").length == 1 ? (root.commandPrefix + "load ") : ""}${chatName}`,
                                    displayName: `${chatName}`,
                                    description: Translation.tr(`Load chat from %1`).arg(file.target)
                                };
                            });
                        } else if (messageInputField.text.startsWith(`${root.commandPrefix}effort`)) {
                            root.suggestionQuery = messageInputField.text.split(" ")[1] ?? "";
                            const levels = [...(Ai.effortLevels[Ai.currentModel?.api_format] ?? []), "default"];
                            const effortResults = Fuzzy.go(root.suggestionQuery, levels.map(level => {
                                return {
                                    name: Fuzzy.prepare(level),
                                    obj: level
                                };
                            }), {
                                all: true,
                                key: "name"
                            });
                            root.suggestionList = effortResults.map(level => {
                                return {
                                    name: `${messageInputField.text.trim().split(" ").length == 1 ? (root.commandPrefix + "effort ") : ""}${level.target}`,
                                    displayName: level.target,
                                    description: Translation.tr("Set effort to %1").arg(level.target)
                                };
                            });
                        } else if (messageInputField.text.startsWith(`${root.commandPrefix}tool`)) {
                            root.suggestionQuery = messageInputField.text.split(" ")[1] ?? "";
                            const toolResults = Fuzzy.go(root.suggestionQuery, [...Ai.availableTools, "none"].map(tool => {
                                return {
                                    name: Fuzzy.prepare(tool),
                                    obj: tool
                                };
                            }), {
                                all: true,
                                key: "name"
                            });
                            root.suggestionList = toolResults.map(tool => {
                                const toolName = tool.target;
                                return {
                                    name: `${messageInputField.text.trim().split(" ").length == 1 ? (root.commandPrefix + "tool ") : ""}${tool.target}`,
                                    displayName: toolName,
                                    description: toolName === "none" ? Ai.toolDescriptions[toolName]
                                        : `${Ai.toolDescriptions[toolName]} (${Ai.toolEnabled(toolName) ? Translation.tr("on, switch off") : Translation.tr("off, switch on")})`
                                };
                            });
                        } else if (messageInputField.text.startsWith(root.commandPrefix)) {
                            root.suggestionQuery = messageInputField.text;
                            root.suggestionList = root.allCommands.filter(cmd => cmd.name.startsWith(messageInputField.text.substring(1))).map(cmd => {
                                return {
                                    name: `${root.commandPrefix}${cmd.name}`,
                                    description: `${cmd.description}`
                                };
                            });
                        }
                    }

                    function accept() {
                        root.handleInput(text);
                        text = "";
                    }

                    Keys.onPressed: event => {
                        if (event.key === Qt.Key_Tab) {
                            suggestions.acceptSelectedWord();
                            event.accepted = true;
                        } else if (event.key === Qt.Key_Up && suggestions.visible) {
                            suggestions.selectedIndex = Math.max(0, suggestions.selectedIndex - 1);
                            event.accepted = true;
                        } else if (event.key === Qt.Key_Down && suggestions.visible) {
                            suggestions.selectedIndex = Math.min(root.suggestionList.length - 1, suggestions.selectedIndex + 1);
                            event.accepted = true;
                        } else if ((event.key === Qt.Key_Enter || event.key === Qt.Key_Return)) {
                            if (event.modifiers & Qt.ShiftModifier) {
                                // Insert newline
                                messageInputField.insert(messageInputField.cursorPosition, "\n");
                                event.accepted = true;
                            } else {
                                // Accept text
                                const inputText = messageInputField.text;
                                messageInputField.clear();
                                root.handleInput(inputText);
                                event.accepted = true;
                            }
                        } else if ((event.modifiers & Qt.ControlModifier) && event.key === Qt.Key_V) {
                            // Intercept Ctrl+V to handle image/file pasting
                            if (event.modifiers & Qt.ShiftModifier) {
                                // Let Shift+Ctrl+V = plain paste
                                messageInputField.text += Quickshell.clipboardText;
                                event.accepted = true;
                                return;
                            }
                            // Try image paste first
                            const currentClipboardEntry = Cliphist.entries[0];
                            const cleanCliphistEntry = StringUtils.cleanCliphistEntry(currentClipboardEntry);
                            if (/^\d+\t\[\[.*binary data.*\d+x\d+.*\]\]$/.test(currentClipboardEntry)) {
                                // First entry = currently copied entry = image?
                                decodeImageAndAttachProc.handleEntry(currentClipboardEntry);
                                event.accepted = true;
                                return;
                            } else if (cleanCliphistEntry.startsWith("file://")) {
                                // First entry = currently copied entry = image?
                                const fileName = decodeURIComponent(cleanCliphistEntry);
                                Ai.attachFile(fileName);
                                event.accepted = true;
                                return;
                            }
                            event.accepted = false; // No image, let text pasting proceed
                        } else if (event.key === Qt.Key_Escape) {
                            // Esc closes the history, else detaches the file
                            if (root.historyShown) {
                                root.closeHistory();
                                event.accepted = true;
                            } else if (Ai.pendingFilePath.length > 0) {
                                Ai.attachFile("");
                                event.accepted = true;
                            } else {
                                event.accepted = false;
                            }
                        }
                    }
                }

                RippleButton { // Send button; stop button while a response is coming in and nothing is typed
                    id: sendButton
                    property bool stopMode: Ai.responding && messageInputField.text.length === 0
                    Layout.alignment: Qt.AlignTop
                    Layout.rightMargin: 5
                    implicitWidth: 40
                    implicitHeight: 40
                    buttonRadius: Appearance.rounding.small
                    enabled: stopMode || messageInputField.text.length > 0
                    toggled: enabled

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: sendButton.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                        onClicked: {
                            if (sendButton.stopMode) {
                                Ai.stopResponse();
                                return;
                            }
                            const inputText = messageInputField.text;
                            root.handleInput(inputText);
                            messageInputField.clear();
                        }
                    }

                    contentItem: MaterialSymbol {
                        anchors.centerIn: parent
                        horizontalAlignment: Text.AlignHCenter
                        iconSize: 22
                        color: sendButton.enabled ? Appearance.m3colors.m3onPrimary : Appearance.colors.colOnLayer2Disabled
                        text: sendButton.stopMode ? "stop" : "arrow_upward"
                    }

                    StyledToolTip {
                        text: Translation.tr("Stop the response")
                        extraVisibleCondition: sendButton.stopMode
                    }
                }
            }

            RowLayout { // Controls
                id: commandButtonsRow
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 5
                anchors.leftMargin: 10
                anchors.rightMargin: 5
                spacing: 4

                property var commandsShown: [
                    {
                        name: "",
                        sendDirectly: false,
                        dontAddSpace: true
                    },
                    {
                        name: "clear",
                        sendDirectly: true
                    },
                ]

                ApiInputBoxIndicator {
                    // Model indicator
                    icon: "api"
                    text: Ai.currentModel?.name ?? Translation.tr("No model")
                    tooltipText: Translation.tr("Current model: %1\nSet it with %2model MODEL").arg(Ai.currentModel?.name ?? Translation.tr("No model")).arg(root.commandPrefix)
                }

                ButtonGroup {
                    // Tool toggles, for the tools the current model can use
                    padding: 0
                    visible: Ai.availableTools.length > 0

                    ApiToolToggle {
                        tool: "functions"
                        symbol: "terminal"
                    }
                    ApiToolToggle {
                        tool: "search"
                        symbol: "travel_explore"
                        warning: Ai.webSearchNeedsSetup
                        warningText: Translation.tr("Needs a SearXNG address: Settings → Services → AI")
                    }
                }

                Item {
                    Layout.fillWidth: true
                }

                ButtonGroup {
                    // Command buttons
                    padding: 0

                    Repeater {
                        // Command buttons
                        model: commandButtonsRow.commandsShown
                        delegate: ApiCommandButton {
                            property string commandRepresentation: `${root.commandPrefix}${modelData.name}`
                            buttonText: commandRepresentation
                            downAction: () => {
                                if (modelData.sendDirectly) {
                                    root.handleInput(commandRepresentation);
                                } else {
                                    messageInputField.text = commandRepresentation + (modelData.dontAddSpace ? "" : " ");
                                    messageInputField.cursorPosition = messageInputField.text.length;
                                    messageInputField.forceActiveFocus();
                                }
                                if (modelData.name === "clear") {
                                    messageInputField.text = "";
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
