pragma Singleton
pragma ComponentBehavior: Bound

import qs.modules.common.functions as CF
import qs.modules.common
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import QtQuick
import qs.services.ai

/**
 * Basic service to handle LLM chats. Supports Google's, OpenAI's and Mistral's API formats,
 * Ollama's native API (see ai/OllamaApiStrategy.qml) and the local Claude Code CLI
 * (`claude -p`, see ai/ClaudeCliStrategy.qml).
 */
Singleton {
    id: root

    property Component aiMessageComponent: AiMessageData {}
    property Component aiModelComponent: AiModel {}
    property Component geminiApiStrategy: GeminiApiStrategy {}
    property Component openaiApiStrategy: OpenAiApiStrategy {}
    property Component mistralApiStrategy: MistralApiStrategy {}
    property Component ollamaApiStrategy: OllamaApiStrategy {}
    property Component llamaSwapApiStrategy: LlamaSwapApiStrategy {}
    property Component claudeCliStrategy: ClaudeCliStrategy {}
    readonly property string interfaceRole: "interface"
    readonly property string apiKeyEnvVarName: "API_KEY"

    signal responseFinished()

    property string systemPrompt: {
        let prompt = Config.options?.ai?.systemPrompt ?? "";
        for (let key in root.promptSubstitutions) {
            // prompt = prompt.replaceAll(key, root.promptSubstitutions[key]);
            // QML/JS doesn't support replaceAll, so use split/join
            prompt = prompt.split(key).join(root.promptSubstitutions[key]);
        }
        return prompt;
    }
    // property var messages: []
    property var messageIDs: []
    property var messageByID: ({})
    readonly property var apiKeys: KeyringStorage.keyringData?.apiKeys ?? {}
    readonly property var apiKeysLoaded: KeyringStorage.loaded
    readonly property bool currentModelHasApiKey: {
        const model = models[currentModelId];
        if (!model || !model.requires_key) return true;
        if (!apiKeysLoaded) return false;
        const key = apiKeys[model.key_id];
        return (key?.length > 0);
    }
    property var postResponseHook
    property real temperature: Persistent.states?.ai?.temperature ?? 0.5
    property QtObject tokenCount: QtObject {
        property int input: -1
        property int output: -1
        property int total: -1
        property real cost: -1 // Last request, in USD at API prices (Claude CLI)
        property real chatCost: 0 // Sum over this chat
        property int contextLength: -1 // Context the loaded Ollama model runs with
    }
    // Last rate_limit_event from the Claude CLI: subscription usage windows. Account-wide, so kept across chats.
    property var claudeRateLimit: null
    property bool contextWarningShown: false
    readonly property bool responding: requester.running || commandExecutionProc.running

    // Effort / thinking level, per backend. Stored in the config: ai.claudeCli.effort, ai.ollama.think
    readonly property var effortLevels: ({
        "claude-cli": ["low", "medium", "high", "xhigh", "max"],
        "ollama": ["off", "low", "medium", "high"],
    })
    readonly property bool currentModelHasEffort: {
        const format = root.currentModel?.api_format;
        if (format === "claude-cli") return true;
        if (format === "ollama") return (root.currentModel?.capabilities ?? []).includes("thinking");
        return false;
    }
    readonly property string currentEffort: {
        const format = root.currentModel?.api_format;
        if (format === "claude-cli") return Config.options?.ai?.claudeCli?.effort ?? "";
        if (format === "ollama") return Config.options?.ai?.ollama?.think ?? "";
        return "";
    }

    function idForMessage(message) {
        // Generate a unique ID using timestamp and random value
        return Date.now().toString(36) + Math.random().toString(36).substr(2, 8);
    }

    function safeModelName(modelName) {
        return modelName.replace(/:/g, "_").replace(/ /g, "-").replace(/\//g, "-")
    }

    property list<var> defaultPrompts: []
    property list<var> userPrompts: []
    property list<var> promptFiles: [...defaultPrompts, ...userPrompts]
    property list<var> savedChats: []

    // ------------------------------------------------------------------ chat sessions
    // Every chat is saved as a session (see ai/ChatSessionStore.qml) as it goes, with any model.
    // The shell keeps the messages and resends them, so sessions work the same for every provider.
    ChatSessionStore {
        id: sessionStore
        onScanned: root.restoreSession()
        onImported: count => root.addMessage(Translation.tr("Imported %1 saved chats into the chat history").arg(count), root.interfaceRole)
    }
    readonly property var sessions: sessionStore.sessions // Newest first
    property string currentSessionId: "" // Empty until the new chat's first message
    property string currentSessionTitle: ""
    property string currentSessionTitleSource: "auto"
    property real currentSessionCreated: 0
    property bool sessionRestoreDone: false

    Connections {
        target: Persistent
        function onReadyChanged() { root.restoreSession(); }
    }

    Timer {
        id: sessionSaveTimer
        interval: 400
        onTriggered: root.saveCurrentSession()
    }

    function scheduleSessionSave() {
        sessionSaveTimer.restart();
    }

    function flushSessionSave() {
        if (sessionSaveTimer.running) {
            sessionSaveTimer.stop();
            root.saveCurrentSession();
        }
    }

    // Saved: user and assistant turns and function output; not interface notes or a reply that never started
    function sessionMessages() {
        return root.chatToJson().filter((message, index) => {
            if (message.role === root.interfaceRole) return false;
            const original = root.messageByID[root.messageIDs[index]];
            return !(message.role === "assistant" && !original.done && message.rawContent.length === 0);
        });
    }

    function saveCurrentSession() {
        const messages = root.sessionMessages();
        if (!messages.some(message => message.role === "user")) return; // Nothing worth keeping yet
        const now = Date.now();
        if (!root.currentSessionId) root.currentSessionId = `${now.toString(36)}-${Math.random().toString(36).slice(2, 6)}`;
        if (!root.currentSessionCreated) root.currentSessionCreated = now;
        if (root.currentSessionTitleSource !== "user") {
            const firstUserMessage = messages.find(message => message.role === "user")?.rawContent ?? "";
            root.currentSessionTitle = sessionStore.titleFor(firstUserMessage) || Translation.tr("Chat from %1").arg(Qt.formatDateTime(new Date(root.currentSessionCreated), "ddd d MMM hh:mm"));
        }
        sessionStore.write({
            id: root.currentSessionId,
            title: root.currentSessionTitle,
            titleSource: root.currentSessionTitleSource,
            created: root.currentSessionCreated,
            updated: now,
            model: root.currentModelId,
            messages: messages,
        });
        if (Persistent.ready) Persistent.states.ai.session = root.currentSessionId;
    }

    // Leaves the current chat (it's already saved, or saved now) for an empty one
    function newChat() {
        if (root.responding) root.stopResponse();
        root.flushSessionSave();
        root.clearMessages();
        root.currentSessionId = "";
        root.currentSessionTitle = "";
        root.currentSessionTitleSource = "auto";
        root.currentSessionCreated = 0;
        if (Persistent.ready) Persistent.states.ai.session = "";
    }

    function openSession(id) {
        if (id === root.currentSessionId) return;
        sessionStore.read(id, session => {
            if (!session) {
                root.addMessage(Translation.tr("Couldn't open that chat: its file is missing or unreadable"), root.interfaceRole);
                return;
            }
            root.newChat();
            root.showSession(session);
        });
    }

    function showSession(session) {
        root.clearMessages();
        const ids = [];
        for (const message of session.messages ?? []) {
            const aiMessage = root.aiMessageComponent.createObject(root, Object.assign({}, message, {
                "content": message.rawContent ?? "",
                "thinking": false,
                "done": true,
            }));
            const id = root.idForMessage(aiMessage);
            ids.push(id);
            root.messageByID[id] = aiMessage;
        }
        root.messageIDs = ids;
        root.currentSessionId = session.id;
        root.currentSessionTitle = session.title ?? "";
        root.currentSessionTitleSource = session.titleSource ?? "auto";
        root.currentSessionCreated = session.created ?? Date.now();
        if (Persistent.ready) Persistent.states.ai.session = session.id;
        // Continue with the model the chat last used, if it's available
        if (session.model && session.model !== root.currentModelId && root.modelList.includes(session.model))
            root.setModel(session.model, false, true);
    }

    // At startup (and on hot reload), reopen the chat that was open
    function restoreSession() {
        if (root.sessionRestoreDone || !sessionStore.loaded || !Persistent.ready) return;
        root.sessionRestoreDone = true;
        const id = Persistent.states.ai.session;
        if (!id || root.hasConversation() || !root.sessions.some(session => session.id === id)) return;
        sessionStore.read(id, session => {
            if (session && !root.hasConversation()) root.showSession(session);
        });
    }

    function hasConversation() {
        return root.messageIDs.some(id => root.messageByID[id]?.role !== root.interfaceRole);
    }

    function renameSession(id, title) {
        const trimmed = String(title ?? "").replace(/\s+/g, " ").trim();
        if (trimmed.length === 0) return;
        if (id === root.currentSessionId) {
            root.currentSessionTitle = trimmed;
            root.currentSessionTitleSource = "user";
            root.flushSessionSave();
        }
        sessionStore.rename(id, trimmed);
    }

    function deleteSession(id) {
        if (id === root.currentSessionId) {
            sessionSaveTimer.stop(); // Don't save it back
            root.newChat();
        }
        sessionStore.remove(id);
    }

    property var promptSubstitutions: {
        "{DISTRO}": SystemInfo.distroName,
        "{DATETIME}": `${DateTime.time}, ${DateTime.collapsedCalendarFormat}`,
        "{WINDOWCLASS}": ToplevelManager.activeToplevel?.appId ?? "Unknown",
        "{DE}": `${SystemInfo.desktopEnvironment} (${SystemInfo.windowingSystem})`
    }

    // OpenAI-style function declarations, shared by the OpenAI, Mistral and Ollama formats
    readonly property var openAiFunctionTools: [
        {
            "type": "function",
            "function": {
                "name": "get_shell_config",
                "description": "Get the desktop shell config file contents",
                "parameters": { "type": "object", "properties": {} }
            },
        },
        {
            "type": "function",
            "function": {
                "name": "set_shell_config",
                "description": "Set a field in the desktop graphical shell config file. Must only be used after `get_shell_config`.",
                "parameters": {
                    "type": "object",
                    "properties": {
                        "key": {
                            "type": "string",
                            "description": "The key to set, e.g. `bar.borderless`. MUST NOT BE GUESSED, use `get_shell_config` to see what keys are available before setting.",
                        },
                        "value": {
                            "type": "string",
                            "description": "The value to set, e.g. `true`"
                        }
                    },
                    "required": ["key", "value"]
                }
            }
        },
        {
            "type": "function",
            "function": {
                "name": "run_shell_command",
                "description": "Run a shell command in bash and get its output. Use this only for quick commands that don't require user interaction. For commands that require interaction, ask the user to run manually instead.",
                "parameters": {
                    "type": "object",
                    "properties": {
                        "command": {
                            "type": "string",
                            "description": "The bash command to run",
                        },
                    },
                    "required": ["command"]
                }
            },
        },
    ]

    // Web tools for the search toggle on models without built-in search. They run scripts/ai/web_tools.py
    // against a SearXNG instance (ai.webSearch.searxngUrl).
    readonly property var openAiWebTools: [
        {
            "type": "function",
            "function": {
                "name": "web_search",
                "description": "Search the web. Returns the top results' titles, URLs and snippets. Use `fetch_url` to read a result in full.",
                "parameters": {
                    "type": "object",
                    "properties": {
                        "query": {
                            "type": "string",
                            "description": "The search query",
                        },
                    },
                    "required": ["query"]
                }
            },
        },
        {
            "type": "function",
            "function": {
                "name": "fetch_url",
                "description": "Fetch a web page and get its readable text (long pages are cut off).",
                "parameters": {
                    "type": "object",
                    "properties": {
                        "url": {
                            "type": "string",
                            "description": "The http(s) URL to fetch",
                        },
                    },
                    "required": ["url"]
                }
            },
        },
    ]

    // Gemini: https://ai.google.dev/gemini-api/docs/function-calling
    // switch_to_search_mode is only offered when search is on too: Gemini can't take Google Search and
    // function declarations in one request, so it takes an extra turn with search only (geminiSearchTurn).
    readonly property var geminiFunctionDeclarations: [
        {
            "name": "switch_to_search_mode",
            "description": "Search the web",
        },
        {
            "name": "get_shell_config",
            "description": "Get the desktop shell config file contents",
        },
        {
            "name": "set_shell_config",
            "description": "Set a field in the desktop graphical shell config file. Must only be used after `get_shell_config`.",
            "parameters": {
                "type": "object",
                "properties": {
                    "key": {
                        "type": "string",
                        "description": "The key to set, e.g. `bar.borderless`. MUST NOT BE GUESSED, use `get_shell_config` to see what keys are available before setting.",
                    },
                    "value": {
                        "type": "string",
                        "description": "The value to set, e.g. `true`"
                    }
                },
                "required": ["key", "value"]
            }
        },
        {
            "name": "run_shell_command",
            "description": "Run a shell command in bash and get its output. Use this only for quick commands that don't require user interaction. For commands that require interaction, ask the user to run manually instead.",
            "parameters": {
                "type": "object",
                "properties": {
                    "command": {
                        "type": "string",
                        "description": "The bash command to run",
                    },
                },
                "required": ["command"]
            }
        },
    ]

    // Tool toggles (ai.tools), any combination of:
    // - functions: read/set the shell config, run commands (a command asks first). For the Claude CLI: its
    //   Bash/Read/Glob/Grep/Edit/Write, with its permission requests answered in the chat
    // - search: Google Search for Gemini, WebSearch/WebFetch for the Claude CLI, and web_search/fetch_url
    //   through SearXNG for Ollama, llama-swap and Mistral
    // The OpenAI format gets none: its strategy doesn't parse tool calls.
    readonly property var toolSupport: ({
        "gemini": ["functions", "search"],
        "mistral": ["functions", "search"],
        "ollama": ["functions", "search"],
        "llama-swap": ["functions", "search"],
        "claude-cli": ["functions", "search"],
        "openai": [],
    })
    readonly property list<string> enabledTools: Config.options?.ai?.tools ?? []
    readonly property list<string> availableTools: root.toolSupport[root.currentModel?.api_format] ?? []
    readonly property list<string> activeTools: root.enabledTools.filter(tool => root.availableTools.includes(tool))
    readonly property string searxngUrl: (Config.options?.ai?.webSearch?.searxngUrl ?? "").trim().replace(/\/+$/, "")
    // Search is on for a model that needs SearXNG for it, but no SearXNG address is set
    readonly property bool webSearchNeedsSetup: root.activeTools.includes("search") && root.searxngUrl.length === 0
        && !["gemini", "claude-cli"].includes(root.currentModel?.api_format)
    property bool geminiSearchTurn: false
    property var toolDescriptions: {
        "functions": Translation.tr("Read and change the shell config, run commands (asks first)"),
        "search": Translation.tr("Search the web and read pages"),
        "none": Translation.tr("Turn all tools off")
    }
    property var toolNames: {
        "functions": Translation.tr("Functions"),
        "search": Translation.tr("Web search"),
    }

    function toolEnabled(tool) {
        return root.enabledTools.includes(tool);
    }

    function setToolEnabled(tool, enabled) {
        if (!Config.options?.ai) return;
        const others = root.enabledTools.filter(name => name !== tool);
        Config.options.ai.tools = enabled ? [...others, tool] : others;
    }

    function toggleTool(tool) {
        root.setToolEnabled(tool, !root.toolEnabled(tool));
        if (tool === "search" && root.webSearchNeedsSetup) root.addWebSearchSetupNote();
    }

    // The tools sent with a request to `model`
    function requestToolsFor(model) {
        const supported = root.toolSupport[model?.api_format] ?? [];
        const on = tool => root.enabledTools.includes(tool) && supported.includes(tool);
        if (model?.api_format === "gemini") {
            if (root.geminiSearchTurn) return [{ "google_search": {} }];
            if (on("functions")) {
                return [{ "functionDeclarations": root.geminiFunctionDeclarations.filter(declaration => declaration.name !== "switch_to_search_mode" || on("search")) }];
            }
            return on("search") ? [{ "google_search": {} }] : [];
        }
        if (model?.api_format === "claude-cli") return []; // Its tools are CLI flags (see ClaudeCliStrategy)
        let tools = [];
        if (on("functions")) tools = tools.concat(root.openAiFunctionTools);
        if (on("search") && root.searxngUrl.length > 0) tools = tools.concat(root.openAiWebTools);
        return tools;
    }

    // ai.tool (one tool) became ai.tools (toggles): carry the old choice over once
    function migrateToolSetting() {
        if (!Config.ready || !Config.options?.ai || Config.options.ai.toolsMigrated) return;
        const legacy = Config.options.ai.tool;
        Config.options.ai.tools = (legacy === "functions" || legacy === "search") ? [legacy] : [];
        Config.options.ai.toolsMigrated = true;
    }

    // Models come from the Claude CLI, the Ollama server, the llama-swap server and ai.extraModels (see rebuildModels()).
    // Model properties (also the fields of an ai.extraModels entry):
    // - name: Name of the model
    // - icon: Icon name of the model
    // - description: Description of the model
    // - endpoint: Endpoint of the model
    // - model: Model name of the model
    // - requires_key: Whether the model requires an API key
    // - key_id: The identifier of the API key. Use the same identifier for models that can be accessed with the same key.
    // - key_get_link: Link to get an API key
    // - key_get_description: Description of pricing and how to get an API key
    // - api_format: The API format of the model: "openai", "gemini", "mistral", "ollama", "llama-swap" or "claude-cli". Default is "openai".
    // - extraParams: Extra parameters to be passed to the model. This is a JSON object.
    property var models: ({})
    property var modelList: Object.keys(root.models)
    // The saved choice when it's available (it may not be, e.g. an online model under the local-only
    // policy), else the first model that works without setting anything up (no API key needed, or one
    // is set), else the first model. The saved choice is kept, so it comes back once available again.
    readonly property string currentModelId: {
        const saved = Persistent.states?.ai?.model ?? "";
        if (root.modelList.includes(saved)) return saved;
        const usable = root.modelList.find(id => {
            const model = root.models[id];
            return model && (!model.requires_key || (root.apiKeys[model.key_id]?.length ?? 0) > 0);
        });
        return usable ?? root.modelList[0] ?? "";
    }
    property var currentModel: models[currentModelId] ?? null

    property var apiStrategies: {
        "openai": openaiApiStrategy.createObject(this),
        "gemini": geminiApiStrategy.createObject(this),
        "mistral": mistralApiStrategy.createObject(this),
        "ollama": ollamaApiStrategy.createObject(this),
        "llama-swap": llamaSwapApiStrategy.createObject(this),
        "claude-cli": claudeCliStrategy.createObject(this),
    }
    property ApiStrategy currentApiStrategy: apiStrategies[models[currentModelId]?.api_format || "openai"]
    property string requestScriptFilePath: "/tmp/quickshell/ai/request.sh"
    property string pendingFilePath: ""

    Component.onCompleted: {
        if (Config.ready) {
            root.migrateToolSetting();
            root.startModelDiscovery();
        }
    }

    Connections {
        target: Config
        function onReadyChanged() {
            if (Config.ready) {
                root.migrateToolSetting();
                root.startModelDiscovery();
            }
        }
    }

    function startModelDiscovery() {
        root.rebuildModels();
        root.refreshModels();
    }

    // ------------------------------------------------------------------ model list
    // `models` is rebuilt from its sources (the Claude CLI, the Ollama server and ai.extraModels) whenever one of them or a related config option changes, so no restart is needed.
    property string claudeCliPath: ""
    property var ollamaModelInfos: [] // Last list from the Ollama server
    property string ollamaModelInfosHost: "" // The host that list came from
    property var llamaSwapModelInfos: [] // Last text model list from the llama-swap server
    property string llamaSwapModelInfosHost: "" // The host that list came from
    property var modelSources: ({}) // id -> "claude-cli", "ollama", "llama-swap" or "extra"
    property bool ollamaRefreshing: false
    property bool ollamaRefreshQueued: false
    property bool ollamaRefreshFeedback: false
    property bool llamaSwapRefreshing: false
    property bool llamaSwapRefreshQueued: false
    property bool llamaSwapRefreshFeedback: false

    onClaudeCliPathChanged: root.scheduleModelRebuild()

    Timer {
        id: modelRebuildTimer
        interval: 100 // Coalesces the burst of changes a config file reload emits
        onTriggered: root.rebuildModels()
    }

    function scheduleModelRebuild() {
        if (Config.ready) modelRebuildTimer.restart();
    }

    Connections {
        target: Config.options?.policies ?? null
        function onAiChanged() { root.scheduleModelRebuild(); }
    }
    Connections {
        target: Config.options?.ai ?? null
        function onExtraModelsChanged() { root.scheduleModelRebuild(); }
    }
    Connections {
        target: Config.options?.ai?.claudeCli ?? null
        function onEnableChanged() { root.scheduleModelRebuild(); }
        function onModelsChanged() { root.scheduleModelRebuild(); }
        function onCommandChanged() { root.findClaudeCliAgain(); }
    }
    Connections {
        target: Config.options?.ai?.ollama ?? null
        function onHostChanged() { root.refreshOllamaModels(); }
        function onEnableChanged() { root.refreshOllamaModels(); }
    }
    Connections {
        target: Config.options?.ai?.llamaSwap ?? null
        function onHostChanged() { root.refreshLlamaSwapModels(); }
        function onEnableChanged() { root.refreshLlamaSwapModels(); }
    }

    // Re-checks the Claude CLI and re-syncs the Ollama and llama-swap models. Runs when the sidebar opens and on /refresh.
    function refreshModels(feedback = false) {
        root.findClaudeCliAgain();
        root.refreshOllamaModels(feedback);
        root.refreshLlamaSwapModels(feedback);
    }

    function isLocalEndpoint(endpoint) {
        return /^(https?:\/\/)?(localhost|127\.|\[::1\])/.test(String(endpoint ?? ""));
    }

    function rebuildModels() {
        if (!Config.ready) return;
        const onlineAllowed = Config.options.policies.ai !== 2;
        const specs = {};
        const sources = {};
        const add = (id, source, data) => {
            if (specs[id]) return; // Earlier sources win
            specs[id] = data;
            sources[id] = source;
        };

        if (onlineAllowed) {
            const claudeCli = Config.options.ai.claudeCli;
            if (root.claudeCliPath && claudeCli.enable) {
                for (const alias of claudeCli.models ?? [])
                    add(root.safeModelName(`claude-cli-${alias}`).toLowerCase(), "claude-cli", root.claudeCliModelData(alias));
            }
        }
        for (const info of root.ollamaModelInfos) add(root.safeModelName(info.name), "ollama", root.ollamaModelData(info));
        for (const info of root.llamaSwapModelInfos) add(root.safeModelName(info.id), "llama-swap", root.llamaSwapModelData(info));
        for (const extra of Config.options.ai.extraModels ?? []) {
            if (!extra?.model) continue;
            if (!onlineAllowed && !["ollama", "llama-swap"].includes(extra.api_format) && !root.isLocalEndpoint(extra.endpoint)) continue;
            add(root.safeModelName(extra.model), "extra", extra);
        }

        // Update models that stay in place, create new ones, destroy the rest
        const previous = root.models;
        const previousId = root.currentModelId;
        const previousName = previous[previousId]?.name ?? "";
        const next = {};
        for (const id in specs) {
            let model = previous[id];
            if (model && root.modelSources[id] === sources[id]) {
                for (const key in specs[id]) {
                    if (key in model && model[key] !== specs[id][key]) model[key] = specs[id][key];
                }
            } else {
                model = root.aiModelComponent.createObject(root, specs[id]);
            }
            next[id] = model;
        }
        root.modelSources = sources;
        root.models = next;
        root.modelList = Object.keys(next);
        for (const id in previous) {
            if (next[id] !== previous[id]) previous[id].destroy();
        }

        // Not setModel(): a fallback shouldn't save itself as the choice or ask for an API key
        root.currentModel = next[root.currentModelId] ?? null;
        if (root.currentModelId !== previousId) root.tokenCount.contextLength = -1;
        if (previousName && !next[previousId] && root.currentModel) {
            root.addMessage(Translation.tr("%1 isn't available right now, so %2 is used instead. It comes back when it's available again.")
                .arg(previousName).arg(root.currentModel.name), root.interfaceRole);
        }
    }

    /**
     * Claude Code CLI models (ai.claudeCli in the config): use the `claude` login (e.g. a Pro
     * subscription) instead of an API key. Only added when the binary is found. The shell's
     * systemd PATH usually lacks ~/.local/bin, so look there too.
     */
    Process {
        id: findClaudeCli
        property string configuredCommand: Config.options?.ai?.claudeCli?.command ?? ""
        command: ["bash", "-c", 'if [ -n "$1" ]; then cmd="${1/#\\~/$HOME}"; command -v "$cmd" || { [ -x "$cmd" ] && echo "$cmd"; }; else command -v claude || { [ -x "$HOME/.local/bin/claude" ] && echo "$HOME/.local/bin/claude"; }; fi', "find-claude", configuredCommand]
        stdout: StdioCollector {
            onStreamFinished: root.claudeCliPath = text.trim()
        }
        onRunningChanged: {
            if (!running && findClaudeCli.runAgain) {
                findClaudeCli.runAgain = false;
                findClaudeCli.running = true;
            }
        }
        property bool runAgain: false
    }

    function findClaudeCliAgain() {
        if (findClaudeCli.running) findClaudeCli.runAgain = true;
        else findClaudeCli.running = true;
    }

    function claudeCliModelData(alias) {
        const prettyAlias = String(alias).charAt(0).toUpperCase() + String(alias).slice(1);
        return {
            "name": `Claude ${prettyAlias} (CLI)`,
            "icon": "spark-symbolic",
            "description": Translation.tr("Claude Code CLI | Uses your Claude subscription login, no API key needed.\nModel alias: %1. Temperature isn't used.").arg(alias),
            "homepage": "https://claude.com/claude-code",
            "endpoint": root.claudeCliPath,
            "model": alias,
            "requires_key": false,
            "api_format": "claude-cli",
        };
    }

    function guessModelLogo(model) {
        if (model.includes("llama")) return "ollama-symbolic";
        if (model.includes("gemma")) return "google-gemini-symbolic";
        if (model.includes("deepseek")) return "deepseek-symbolic";
        if (/^phi\d*:/i.test(model)) return "microsoft-symbolic";
        return "ollama-symbolic";
    }

    function guessModelName(model) {
        const replaced = model.replace(/-/g, ' ').replace(/:/g, ' ');
        let words = replaced.split(' ');
        words[words.length - 1] = words[words.length - 1].replace(/(\d+)b$/, (_, num) => `${num}B`)
        words = words.map((word) => {
            return (word.charAt(0).toUpperCase() + word.slice(1))
        });
        if (words[words.length - 1] === "Latest") words.pop();
        else words[words.length - 1] = `(${words[words.length - 1]})`; // Surround the last word with square brackets
        const result = words.join(' ');
        return result;
    }

    OllamaClient {
        id: ollamaClient
    }
    LlamaSwapClient {
        id: llamaSwapClient
    }
    function describeOllamaModel(info) {
        const details = [info.parameterSize, info.quantization].filter(text => text.length > 0);
        const capabilities = (info.capabilities ?? []).filter(capability => capability !== "completion");
        if (capabilities.length > 0) details.push(capabilities.join(", "));
        if (info.contextLength > 0) details.push(Translation.tr("up to %1 tokens of context").arg(info.contextLength));
        return Translation.tr("Local Ollama model | %1").arg(info.name) + (details.length > 0 ? `\n${details.join(" · ")}` : "");
    }

    function ollamaModelData(info) {
        return {
            "name": guessModelName(info.name),
            "icon": guessModelLogo(info.name),
            "description": root.describeOllamaModel(info),
            "homepage": `https://ollama.com/library/${info.name}`,
            "endpoint": ollamaClient.chatEndpoint,
            "model": info.name,
            "requires_key": false,
            "api_format": "ollama",
            "capabilities": info.capabilities ?? [],
        };
    }

    /**
     * Syncs the Ollama models with what the Ollama server (ai.ollama.host) has. The selected model is
     * kept even if it was deleted, so the chat doesn't switch models under you. Runs at startup, when the
     * sidebar opens, on /refresh and when the host changes.
     */
    function refreshOllamaModels(feedback = false) {
        // Turned off in the config: the server isn't contacted and its models drop out
        if (!(Config.options?.ai?.ollama?.enable ?? true)) {
            if (root.ollamaModelInfos.length > 0) {
                root.ollamaModelInfos = [];
                root.ollamaModelInfosHost = "";
                root.rebuildModels();
            }
            return;
        }
        if (feedback) root.ollamaRefreshFeedback = true;
        if (root.ollamaRefreshing) {
            root.ollamaRefreshQueued = true; // e.g. the host changed while a fetch was running
            return;
        }
        root.ollamaRefreshing = true;
        const host = ollamaClient.host;
        ollamaClient.fetchModels(list => {
            const showFeedback = root.ollamaRefreshFeedback;
            root.ollamaRefreshFeedback = false;
            root.ollamaRefreshing = false;
            if (list === null) {
                if (showFeedback) root.addMessage(Translation.tr("Couldn't reach Ollama at %1").arg(host), root.interfaceRole);
                // Keep the last list only if it came from this host: Ollama may just be restarting
                if (root.ollamaModelInfosHost !== host) {
                    root.ollamaModelInfos = [];
                    root.ollamaModelInfosHost = host;
                    root.rebuildModels();
                }
            } else {
                const previousNames = root.ollamaModelInfosHost === host ? root.ollamaModelInfos.map(info => info.name) : [];
                const names = list.map(info => info.name);
                const selected = root.ollamaModelInfos.find(info => root.safeModelName(info.name) === root.currentModelId);
                if (selected && root.ollamaModelInfosHost === host && !names.includes(selected.name)) list.push(selected);
                root.ollamaModelInfos = list;
                root.ollamaModelInfosHost = host;
                root.rebuildModels();
                if (showFeedback) {
                    const added = names.filter(name => !previousNames.includes(name)).length;
                    const removed = previousNames.filter(name => !list.some(info => info.name === name)).length;
                    root.addMessage(Translation.tr("Ollama at %1: %2 models (%3 new, %4 removed)")
                        .arg(host).arg(names.length).arg(added).arg(removed), root.interfaceRole);
                }
            }
            if (root.ollamaRefreshQueued) {
                root.ollamaRefreshQueued = false;
                root.refreshOllamaModels();
            }
        });
    }

    function describeLlamaSwapModel(info) {
        const details = [];
        if (info.contextLength > 0) details.push(Translation.tr("up to %1 tokens of context").arg(info.contextLength));
        return Translation.tr("Local llama-swap model | %1").arg(info.name) + (details.length > 0 ? `\n${details.join("\n")}` : "");
    }

    function llamaSwapModelData(info) {
        // llama-swap reports input and output modalities ("text+image->text"): image input is vision
        const input = String(info.modality ?? "").split("->")[0];
        const capabilities = input.split("+").map(part => part.trim()).includes("image") ? ["vision"] : [];
        return {
            "name": info.name,
            "icon": guessModelLogo(info.id),
            "description": root.describeLlamaSwapModel(info),
            "homepage": "https://github.com/mostlygeek/llama-swap",
            "endpoint": llamaSwapClient.chatEndpoint,
            "model": info.id,
            "requires_key": false,
            "api_format": "llama-swap",
            "capabilities": capabilities,
            "modality": String(info.modality ?? ""),
        };
    }

    /**
     * Syncs the models with what the llama-swap server (ai.llamaSwap.host) lists, text chat models
     * only. Like the Ollama sync: the selected model is kept even if it goes away, runs at startup,
     * when the sidebar opens, on /refresh and when the host changes.
     */
    function refreshLlamaSwapModels(feedback = false) {
        // Turned off in the config: the server isn't contacted and its models drop out
        if (!(Config.options?.ai?.llamaSwap?.enable ?? true)) {
            if (root.llamaSwapModelInfos.length > 0) {
                root.llamaSwapModelInfos = [];
                root.llamaSwapModelInfosHost = "";
                root.rebuildModels();
            }
            return;
        }
        if (feedback) root.llamaSwapRefreshFeedback = true;
        if (root.llamaSwapRefreshing) {
            root.llamaSwapRefreshQueued = true; // e.g. the host changed while a fetch was running
            return;
        }
        root.llamaSwapRefreshing = true;
        const host = llamaSwapClient.host;
        llamaSwapClient.fetchModels(list => {
            const showFeedback = root.llamaSwapRefreshFeedback;
            root.llamaSwapRefreshFeedback = false;
            root.llamaSwapRefreshing = false;
            if (list === null) {
                if (showFeedback) root.addMessage(Translation.tr("Couldn't reach llama-swap at %1").arg(host), root.interfaceRole);
                // Keep the last list only if it came from this host: it may just be restarting
                if (root.llamaSwapModelInfosHost !== host) {
                    root.llamaSwapModelInfos = [];
                    root.llamaSwapModelInfosHost = host;
                    root.rebuildModels();
                }
            } else {
                const previousNames = root.llamaSwapModelInfosHost === host ? root.llamaSwapModelInfos.map(info => info.id) : [];
                const names = list.map(info => info.id);
                const selected = root.llamaSwapModelInfos.find(info => root.safeModelName(info.id) === root.currentModelId);
                if (selected && root.llamaSwapModelInfosHost === host && !names.includes(selected.id)) list.push(selected);
                root.llamaSwapModelInfos = list;
                root.llamaSwapModelInfosHost = host;
                root.rebuildModels();
                if (showFeedback) {
                    const added = names.filter(name => !previousNames.includes(name)).length;
                    const removed = previousNames.filter(name => !list.some(info => info.id === name)).length;
                    root.addMessage(Translation.tr("llama-swap at %1: %2 models (%3 new, %4 removed)")
                        .arg(host).arg(names.length).arg(added).arg(removed), root.interfaceRole);
                }
            }
            if (root.llamaSwapRefreshQueued) {
                root.llamaSwapRefreshQueued = false;
                root.refreshLlamaSwapModels();
            }
        });
    }

    // Ollama drops the oldest messages once the context is full, without saying so: warn before that
    function checkOllamaContext(model) {
        const used = root.tokenCount.total;
        if (used <= 0) return;
        ollamaClient.fetchLoadedContextLength(model.model, contextLength => {
            if (contextLength <= 0) return;
            root.tokenCount.contextLength = contextLength;
            if (root.contextWarningShown || used < contextLength * 0.9) return;
            root.contextWarningShown = true;
            root.addMessage(Translation.tr("This chat has used %1 of the %2 tokens of context %3 runs with. Once it's full, Ollama drops the oldest messages. Raise the context length in Settings → Services → AI, or start over with /clear.")
                .arg(used).arg(contextLength).arg(model.name), root.interfaceRole);
        });
    }

    Process {
        id: getDefaultPrompts
        running: true
        command: ["ls", "-1", Directories.defaultAiPrompts]
        stdout: StdioCollector {
            onStreamFinished: {
                if (text.length === 0) return;
                root.defaultPrompts = text.split("\n")
                    .filter(fileName => fileName.endsWith(".md") || fileName.endsWith(".txt"))
                    .map(fileName => `${Directories.defaultAiPrompts}/${fileName}`)
            }
        }
    }

    Process {
        id: getUserPrompts
        running: true
        command: ["ls", "-1", Directories.userAiPrompts]
        stdout: StdioCollector {
            onStreamFinished: {
                if (text.length === 0) return;
                root.userPrompts = text.split("\n")
                    .filter(fileName => fileName.endsWith(".md") || fileName.endsWith(".txt"))
                    .map(fileName => `${Directories.userAiPrompts}/${fileName}`)
            }
        }
    }

    Process {
        id: getSavedChats
        running: true
        command: ["ls", "-1", Directories.aiChats]
        stdout: StdioCollector {
            onStreamFinished: {
                if (text.length === 0) return;
                root.savedChats = text.split("\n")
                    .filter(fileName => fileName.endsWith(".json"))
                    .map(fileName => `${Directories.aiChats}/${fileName}`)
            }
        }
    }

    FileView {
        id: promptLoader
        watchChanges: false;
        onLoadedChanged: {
            if (!promptLoader.loaded) return;
            Config.options.ai.systemPrompt = promptLoader.text();
            root.addMessage(Translation.tr("Loaded the following system prompt\n\n---\n\n%1").arg(Config.options.ai.systemPrompt), root.interfaceRole);
        }
    }

    function printPrompt() {
        root.addMessage(Translation.tr("The current system prompt is\n\n---\n\n%1").arg(Config.options.ai.systemPrompt), root.interfaceRole);
    }

    function loadPrompt(filePath) {
        promptLoader.path = "" // Unload
        promptLoader.path = filePath; // Load
        promptLoader.reload();
    }

    function addMessage(message, role) {
        if (message.length === 0) return;
        const aiMessage = aiMessageComponent.createObject(root, {
            "role": role,
            "content": message,
            "rawContent": message,
            "thinking": false,
            "done": true,
        });
        const id = idForMessage(aiMessage);
        root.messageIDs = [...root.messageIDs, id];
        root.messageByID[id] = aiMessage;
    }

    function removeMessage(index) {
        if (index < 0 || index >= messageIDs.length) return;
        const id = root.messageIDs[index];
        root.messageIDs.splice(index, 1);
        root.messageIDs = [...root.messageIDs];
        delete root.messageByID[id];
        root.scheduleSessionSave();
    }

    function addApiKeyAdvice(model) {
        root.addMessage(
            Translation.tr('To set an API key, pass it with the %4 command\n\nTo view the key, pass "get" with the command<br/>\n\n### For %1:\n\n**Link**: %2\n\n%3')
                .arg(model.name).arg(model.key_get_link).arg(model.key_get_description ?? Translation.tr("<i>No further instruction provided</i>")).arg("/key"),
            Ai.interfaceRole
        );
    }

    function getModel() {
        return models[currentModelId];
    }

    function setModel(modelId, feedback = true, setPersistentState = true) {
        if (!modelId) modelId = ""
        modelId = modelId.toLowerCase()
        if (modelList.indexOf(modelId) !== -1) {
            const model = models[modelId]
            // See if policy prevents online models
            if (Config.options.policies.ai === 2 && !["ollama", "llama-swap"].includes(model.api_format) && !model.endpoint.includes("localhost")) {
                root.addMessage(
                    Translation.tr("Online models disallowed\n\nControlled by `policies.ai` config option"),
                    root.interfaceRole
                );
                return;
            }
            if (setPersistentState) Persistent.states.ai.model = modelId;
            if (feedback) root.addMessage(Translation.tr("Model set to %1").arg(model.name), root.interfaceRole);
            root.currentModel = model
            root.tokenCount.contextLength = -1;
            if (model.requires_key) {
                // If key not there show advice
                if (root.apiKeysLoaded && (!root.apiKeys[model.key_id] || root.apiKeys[model.key_id].length === 0)) {
                    root.addApiKeyAdvice(model)
                }
            }
        } else {
            if (feedback) root.addMessage(Translation.tr("Invalid model. Supported: \n```\n") + modelList.join("\n```\n```\n"), Ai.interfaceRole) + "\n```"
        }
    }

    // /tool: no args lists the toggles; TOOL [on|off] switches one (no state: flips it); "none" turns all off
    function toolCommand(args) {
        const status = () => root.availableTools.length === 0
            ? Translation.tr("%1 can't use tools.").arg(root.currentModel?.name ?? Translation.tr("This model"))
            : root.availableTools.map(tool => `- **${root.toolNames[tool] ?? tool}** (\`${tool}\`): ${root.toolEnabled(tool) ? Translation.tr("on") : Translation.tr("off")}`).join("\n");
        if (args.length === 0 || args[0] === "get") {
            root.addMessage(status(), root.interfaceRole);
            return;
        }
        const tool = args[0];
        if (tool === "none") {
            Config.options.ai.tools = [];
            root.addMessage(Translation.tr("All tools are off"), root.interfaceRole);
            return;
        }
        if (!(tool in root.toolNames)) {
            root.addMessage(Translation.tr("Unknown tool: %1. Tools: functions, search, none").arg(tool), root.interfaceRole);
            return;
        }
        const state = args[1];
        root.setToolEnabled(tool, state === "on" ? true : state === "off" ? false : !root.toolEnabled(tool));
        let note = status();
        if (!root.availableTools.includes(tool))
            note = Translation.tr("%1 can't use this tool. The setting stays for models that can.").arg(root.currentModel?.name ?? "") + "\n\n" + note;
        root.addMessage(note, root.interfaceRole);
        if (root.webSearchNeedsSetup) root.addWebSearchSetupNote();
    }

    function addWebSearchSetupNote() {
        root.addMessage(Translation.tr("Web search for this model goes through SearXNG. Set its address (with JSON output enabled) in Settings → Services → AI, or `ai.webSearch.searxngUrl` in the config."), root.interfaceRole);
    }

    function getTemperature() {
        return root.temperature;
    }

    function setTemperature(value) {
        if (value == NaN || value < 0 || value > 2) {
            root.addMessage(Translation.tr("Temperature must be between 0 and 2"), Ai.interfaceRole);
            return;
        }
        Persistent.states.ai.temperature = value;
        root.temperature = value;
        root.addMessage(Translation.tr("Temperature set to %1").arg(value), Ai.interfaceRole);
    }

    function setApiKey(key) {
        const model = models[currentModelId];
        if (!model.requires_key) {
            root.addMessage(Translation.tr("%1 does not require an API key").arg(model.name), Ai.interfaceRole);
            return;
        }
        if (!key || key.length === 0) {
            const model = models[currentModelId];
            root.addApiKeyAdvice(model)
            return;
        }
        KeyringStorage.setNestedField(["apiKeys", model.key_id], key.trim());
        root.addMessage(Translation.tr("API key set for %1").arg(model.name), Ai.interfaceRole);
    }

    function printApiKey() {
        const model = models[currentModelId];
        if (model.requires_key) {
            const key = root.apiKeys[model.key_id];
            if (key) {
                root.addMessage(Translation.tr("API key:\n\n```txt\n%1\n```").arg(key), Ai.interfaceRole);
            } else {
                root.addMessage(Translation.tr("No API key set for %1").arg(model.name), Ai.interfaceRole);
            }
        } else {
            root.addMessage(Translation.tr("%1 does not require an API key").arg(model.name), Ai.interfaceRole);
        }
    }

    function printTemperature() {
        root.addMessage(Translation.tr("Temperature: %1").arg(root.temperature), Ai.interfaceRole);
    }

    function printEffort() {
        const levels = root.effortLevels[root.currentModel?.api_format];
        if (!levels) {
            root.addMessage(Translation.tr("%1 has no effort setting").arg(root.currentModel?.name), Ai.interfaceRole);
            return;
        }
        root.addMessage(Translation.tr("Effort: %1\n\nOptions: %2, default").arg(root.currentEffort || Translation.tr("default")).arg(levels.join(", ")), Ai.interfaceRole);
    }

    function setEffort(value) {
        const format = root.currentModel?.api_format;
        const levels = root.effortLevels[format];
        if (!levels) {
            root.addMessage(Translation.tr("%1 has no effort setting").arg(root.currentModel?.name), Ai.interfaceRole);
            return;
        }
        let level = String(value ?? "").trim().toLowerCase();
        if (level === "default") level = "";
        if (level.length > 0 && !levels.includes(level)) {
            root.addMessage(Translation.tr("Invalid effort level. Options: %1, default").arg(levels.join(", ")), Ai.interfaceRole);
            return;
        }
        if (format === "claude-cli") Config.options.ai.claudeCli.effort = level;
        else Config.options.ai.ollama.think = level;
        let feedback = Translation.tr("Effort set to %1").arg(level || Translation.tr("default"));
        if (format === "ollama" && !root.currentModelHasEffort)
            feedback += "\n\n" + Translation.tr("%1 doesn't support thinking, so this applies to other models only").arg(root.currentModel.name);
        root.addMessage(feedback, Ai.interfaceRole);
    }

    function clearMessages() {
        root.messageIDs = [];
        root.messageByID = ({});
        root.tokenCount.input = -1;
        root.tokenCount.output = -1;
        root.tokenCount.total = -1;
        root.tokenCount.cost = -1;
        root.tokenCount.chatCost = 0;
        root.tokenCount.contextLength = -1;
        root.contextWarningShown = false;
    }

    // Kills a process and everything it started (curl, the claude CLI, a shell command's children)
    function killProcessTree(pid) {
        if (!pid) return;
        Quickshell.execDetached(["bash", "-c", 'tree() { local c; for c in $(pgrep -P "$1"); do tree "$c"; done; echo "$1"; }; kill -TERM $(tree "$1") 2>/dev/null', "kill-tree", String(pid)]);
    }

    /**
     * Stops the response being generated (keeping what arrived so far), or a running function command.
     * Returns false if nothing was running.
     */
    function stopResponse() {
        requester.requestQueued = false;
        let stopped = false;
        if (commandExecutionProc.running) {
            commandExecutionProc.stopped = true;
            root.killProcessTree(commandExecutionProc.processId);
            stopped = true;
        }
        if (webToolProc.running) {
            webToolProc.stopped = true;
            root.killProcessTree(webToolProc.processId);
            stopped = true;
        }
        if (requester.running) {
            requester.stopped = true;
            root.killProcessTree(requester.processId);
            stopped = true;
        }
        return stopped;
    }

    FileView {
        id: requesterScriptFile
    }

    Process {
        id: requester
        property list<string> baseCommand: ["zsh"]
        property AiMessageData message
        property ApiStrategy currentStrategy
        // A response counts as finished when its last line arrives, which can be a moment before
        // the process exits (noticeably so for the Claude CLI). Requests made in that window wait.
        property bool requestQueued: false
        property bool stopped: false
        property string pendingStdin: ""

        onRunningChanged: {
            if (requester.running && requester.pendingStdin.length > 0) {
                requester.write(requester.pendingStdin);
                requester.pendingStdin = "";
            }
        }

        function markDone() {
            requester.message.done = true;
            const model = root.models[requester.message.model];
            if (model?.api_format === "ollama") root.checkOllamaContext(model);
            if (root.postResponseHook) {
                root.postResponseHook();
                root.postResponseHook = null; // Reset hook after use
            }
            root.scheduleSessionSave()
            root.responseFinished()
        }

        function makeRequest() {
            if (requester.running) {
                requester.requestQueued = true;
                return;
            }
            const model = models[currentModelId];
            if (!model) {
                root.addMessage(Translation.tr("No model is available. Check the AI policy in Settings → General, or /refresh the model list."), root.interfaceRole);
                return;
            }

            // Fetch API keys if needed
            if (model?.requires_key && !KeyringStorage.loaded) KeyringStorage.fetchKeyringData();

            requester.currentStrategy = root.currentApiStrategy;
            requester.currentStrategy.reset(); // Reset strategy state
            requester.stopped = false;

            /* Put API key in environment variable */
            if (model.requires_key) requester.environment[`${root.apiKeyEnvVarName}`] = root.apiKeys ? (root.apiKeys[model.key_id] ?? "") : ""

            /* Build endpoint, request data */
            const endpoint = root.currentApiStrategy.buildEndpoint(model);
            const attachedFilePath = root.pendingFilePath;
            const messageArray = root.messageIDs.map(id => root.messageByID[id]);
            const filteredMessageArray = messageArray.filter(message => message.role !== Ai.interfaceRole);
            const requestTools = root.requestToolsFor(model);
            const data = root.currentApiStrategy.buildRequestData(model, filteredMessageArray, root.systemPrompt, root.temperature, requestTools, root.pendingFilePath);
            // console.log("[Ai] Request data: ", JSON.stringify(data, null, 2));

            let requestHeaders = {
                "Content-Type": "application/json",
            }

            /* Create local message object */
            requester.message = root.aiMessageComponent.createObject(root, {
                "role": "assistant",
                "model": currentModelId,
                "content": "",
                "rawContent": "",
                "thinking": true,
                "done": false,
            });
            const id = idForMessage(requester.message);
            root.messageIDs = [...root.messageIDs, id];
            root.messageByID[id] = requester.message;

            /* Build header string for curl */
            let headerString = Object.entries(requestHeaders)
                .filter(([k, v]) => v && v.length > 0)
                .map(([k, v]) => `-H '${k}: ${v}'`)
                .join(' ');

            // console.log("Request headers: ", JSON.stringify(requestHeaders));
            // console.log("Header string: ", headerString);

            /* Get authorization header from strategy */
            const authHeader = requester.currentStrategy.buildAuthorizationHeader(root.apiKeyEnvVarName);

            /* Script shebang */
            const scriptShebang = "#!/usr/bin/env bash\n";

            /* Create extra setup when there's an attached file */
            let scriptFileSetupContent = ""
            if (root.pendingFilePath && root.pendingFilePath.length > 0) {
                requester.message.localFilePath = root.pendingFilePath;
                scriptFileSetupContent = requester.currentStrategy.buildScriptFileSetup(root.pendingFilePath);
                root.pendingFilePath = ""
            }

            /* Create command string: the strategy's own (e.g. a CLI), else curl */
            let scriptRequestContent = requester.currentStrategy.buildRequestScript(model, filteredMessageArray, root.systemPrompt, root.activeTools, attachedFilePath, root.temperature, requestTools)
            if (!scriptRequestContent) {
                scriptRequestContent = `curl --no-buffer "${endpoint}"`
                    + ` ${headerString}`
                    + (authHeader ? ` ${authHeader}` : "")
                    + ` --data '${CF.StringUtils.shellSingleQuoteEscape(JSON.stringify(data))}'`
                    + "\n"
            }

            /* Send the request */
            const scriptContent = requester.currentStrategy.finalizeScriptContent(scriptShebang + scriptFileSetupContent + scriptRequestContent)
            const shellScriptPath = CF.FileUtils.trimFileProtocol(root.requestScriptFilePath)
            requesterScriptFile.path = Qt.resolvedUrl(shellScriptPath)
            requesterScriptFile.setText(scriptContent)
            requester.command = baseCommand.concat([shellScriptPath]);
            requester.pendingStdin = requester.currentStrategy.requestStdin();
            requester.stdinEnabled = requester.pendingStdin.length > 0; // Kept open for permission answers
            requester.running = true
        }

        stdout: SplitParser {
            onRead: data => {
                if (data.length === 0) return;
                if (requester.message.thinking) requester.message.thinking = false;
                // console.log("[Ai] Raw response line: ", data);

                // Handle response line
                try {
                    const result = requester.currentStrategy.parseResponseLine(data, requester.message);
                    // console.log("[Ai] Parsed response result: ", JSON.stringify(result, null, 2));

                    if (result.functionCall) {
                        requester.message.functionCall = result.functionCall;
                        root.handleFunctionCall(result.functionCall.name, result.functionCall.args, requester.message);
                    }
                    if (result.tokenUsage) {
                        root.tokenCount.input = result.tokenUsage.input;
                        root.tokenCount.output = result.tokenUsage.output;
                        root.tokenCount.total = result.tokenUsage.total;
                    }
                    if (typeof result.cost === "number") {
                        root.tokenCount.cost = result.cost;
                        root.tokenCount.chatCost += result.cost;
                    }
                    if (result.rateLimit) root.claudeRateLimit = result.rateLimit;
                    if (result.permissionRequest) root.queueCliPermission(result.permissionRequest);
                    if (result.finished) {
                        root.clearCliPermissions();
                        if (requester.stdinEnabled) requester.stdinEnabled = false; // Lets the CLI exit
                        requester.markDone();
                    }

                } catch (e) {
                    console.log("[AI] Could not parse response: ", e);
                    requester.message.rawContent += data;
                    requester.message.content += data;
                }
            }
        }

        onExited: (exitCode, exitStatus) => {
            root.clearCliPermissions();
            requester.stdinEnabled = false;
            if (requester.stopped) {
                // Close a thinking block cut off midway, so the rest isn't shown as thinking
                const content = requester.message.content;
                if ((content.match(/<think>/g) ?? []).length > (content.match(/<\/think>/g) ?? []).length) {
                    requester.message.content += "\n\n</think>\n\n";
                    requester.message.rawContent += "\n\n</think>\n\n";
                }
                const note = `\n\n*${Translation.tr("Stopped")}*`;
                requester.message.content += note;
                requester.message.rawContent += note;
                requester.stopped = false;
                requester.message.thinking = false;
                if (!requester.message.done) requester.markDone();
            } else {
                const result = requester.currentStrategy.onRequestFinished(requester.message);
                if (result.finished || !requester.message.done) requester.markDone();
            }

            // Handle error responses
            if (requester.message.content.includes("API key not valid")) {
                root.addApiKeyAdvice(models[requester.message.model]);
            }

            if (requester.requestQueued) {
                requester.requestQueued = false;
                requester.makeRequest();
            }
        }
    }

    function sendUserMessage(message) {
        if (message.length === 0) return;
        root.addMessage(message, "user");
        requester.makeRequest();
        root.scheduleSessionSave(); // Keep the question even if the reply fails
    }

    function attachFile(filePath: string) {
        root.pendingFilePath = CF.FileUtils.trimFileProtocol(filePath);
    }

    function regenerate(messageIndex) {
        if (messageIndex < 0 || messageIndex >= messageIDs.length) return;
        const id = root.messageIDs[messageIndex];
        const message = root.messageByID[id];
        if (message.role !== "assistant") return;
        // Remove all messages after this one
        for (let i = root.messageIDs.length - 1; i >= messageIndex; i--) {
            root.removeMessage(i);
        }
        requester.makeRequest();
    }

    function createFunctionOutputMessage(name, output, includeOutputInChat = true) {
        return aiMessageComponent.createObject(root, {
            "role": "user",
            "content": `[[ Output of ${name} ]]${includeOutputInChat ? ("\n\n<think>\n" + output + "\n</think>") : ""}`,
            "rawContent": `[[ Output of ${name} ]]${includeOutputInChat ? ("\n\n<think>\n" + output + "\n</think>") : ""}`,
            "functionName": name,
            "functionResponse": output,
            "thinking": false,
            "done": true,
            // "visibleToUser": false,
        });
    }

    function addFunctionOutputMessage(name, output) {
        const aiMessage = createFunctionOutputMessage(name, output);
        const id = idForMessage(aiMessage);
        root.messageIDs = [...root.messageIDs, id];
        root.messageByID[id] = aiMessage;
    }

    // ------------------------------------------------- Claude CLI permission requests
    // Requests the CLI makes while it runs (a command, a file edit) are shown one at a time in the
    // reply, with the Approve/Reject buttons of a command request; the answer goes to its stdin.
    property var cliPermission: null // { requestId, input, markdown, message } on screen
    property var cliPermissionQueue: []

    function queueCliPermission(request) {
        root.cliPermissionQueue = [...root.cliPermissionQueue, Object.assign({ message: requester.message }, request)];
        if (!root.cliPermission) root.showNextCliPermission();
    }

    function showNextCliPermission() {
        if (root.cliPermissionQueue.length === 0) return;
        const [next, ...rest] = root.cliPermissionQueue;
        root.cliPermissionQueue = rest;
        root.cliPermission = next;
        next.message.content += next.markdown;
        next.message.rawContent += next.markdown;
        next.message.functionPending = true;
    }

    function answerCliPermission(allowed) {
        const request = root.cliPermission;
        if (!request) return;
        root.cliPermission = null;
        root.markCliPermissionAnswered(request, allowed);
        if (requester.running && requester.stdinEnabled)
            requester.write(requester.currentStrategy.permissionResponse(request.requestId, allowed, request.input));
        root.showNextCliPermission();
    }

    // Swaps the request's pending block (with buttons) for the answered one
    function markCliPermissionAnswered(request, allowed, note) {
        const message = request.message;
        const answered = requester.currentStrategy.formatAnsweredRequest(request.markdown, allowed, note);
        for (const key of ["content", "rawContent"]) {
            const at = message[key].lastIndexOf(request.markdown);
            if (at >= 0) message[key] = message[key].slice(0, at) + answered + message[key].slice(at + request.markdown.length);
        }
        message.functionPending = false;
    }

    // The reply ended (finished, stopped or the CLI died) with a request still open
    function clearCliPermissions() {
        if (root.cliPermission) root.markCliPermissionAnswered(root.cliPermission, false, Translation.tr("Not answered"));
        root.cliPermission = null;
        root.cliPermissionQueue = [];
    }

    function rejectCommand(message: AiMessageData) {
        if (root.cliPermission?.message === message) {
            root.answerCliPermission(false);
            return;
        }
        if (!message.functionPending) return;
        message.functionPending = false; // User decided, no more "thinking"
        addFunctionOutputMessage(message.functionName, Translation.tr("Command rejected by user"))
    }

    function approveCommand(message: AiMessageData) {
        if (root.cliPermission?.message === message) {
            root.answerCliPermission(true);
            return;
        }
        if (!message.functionPending) return;
        message.functionPending = false; // User decided, no more "thinking"

        const responseMessage = createFunctionOutputMessage(message.functionName, "", false);
        const id = idForMessage(responseMessage);
        root.messageIDs = [...root.messageIDs, id];
        root.messageByID[id] = responseMessage;

        commandExecutionProc.message = responseMessage;
        commandExecutionProc.baseMessageContent = responseMessage.content;
        commandExecutionProc.shellCommand = message.functionCall.args.command;
        commandExecutionProc.stopped = false;
        commandExecutionProc.running = true; // Start the command execution
    }

    Process {
        id: commandExecutionProc
        property string shellCommand: ""
        property AiMessageData message
        property string baseMessageContent: ""
        property bool stopped: false
        command: ["bash", "-c", shellCommand]
        stdout: SplitParser {
            onRead: (output) => {
                commandExecutionProc.message.functionResponse += output + "\n\n";
                const updatedContent = commandExecutionProc.baseMessageContent + `\n\n<think>\n<tt>${commandExecutionProc.message.functionResponse}</tt>\n</think>`;
                commandExecutionProc.message.rawContent = updatedContent;
                commandExecutionProc.message.content = updatedContent;
            }
        }
        onExited: (exitCode, exitStatus) => {
            if (commandExecutionProc.stopped) {
                commandExecutionProc.stopped = false;
                commandExecutionProc.message.functionResponse += `[[ Command stopped by user ]]\n`;
                return; // Don't continue: the user stopped it
            }
            commandExecutionProc.message.functionResponse += `[[ Command exited with code ${exitCode} (${exitStatus}) ]]\n`;
            requester.makeRequest(); // Continue
        }
    }

    // web_search / fetch_url: run the script, show its output in a collapsed block, then continue the turn
    function runWebTool(name, argument) {
        const responseMessage = createFunctionOutputMessage(name, "", false);
        const status = name === "web_search" ? Translation.tr("Searching: %1").arg(argument) : Translation.tr("Reading: %1").arg(argument);
        responseMessage.content = `${responseMessage.content}\n\n${status}`;
        const id = idForMessage(responseMessage);
        root.messageIDs = [...root.messageIDs, id];
        root.messageByID[id] = responseMessage;

        webToolProc.message = responseMessage;
        webToolProc.toolName = name;
        webToolProc.stopped = false;
        webToolProc.environment = {
            "SEARXNG_URL": root.searxngUrl,
            "WEB_MAX_RESULTS": String(Config.options?.ai?.webSearch?.maxResults ?? 6),
            "WEB_MAX_CHARS": String(Config.options?.ai?.webSearch?.maxPageChars ?? 12000),
        };
        webToolProc.command = ["python3", CF.FileUtils.trimFileProtocol(`${Directories.scriptPath}/ai/web_tools.py`), name === "web_search" ? "search" : "fetch", argument];
        webToolProc.running = true;
    }

    Process {
        id: webToolProc
        property AiMessageData message
        property string toolName: ""
        property bool stopped: false
        stdout: StdioCollector { id: webToolOutput }
        stderr: StdioCollector { id: webToolErrors }
        onExited: (exitCode, exitStatus) => {
            let output = webToolOutput.text.trim();
            if (exitCode !== 0 || output.length === 0) {
                const error = webToolErrors.text.trim() || output || Translation.tr("No output");
                output = `Error: ${error}`;
            }
            if (webToolProc.stopped) output += "\n[[ Stopped by user ]]";
            const content = `[[ Output of ${webToolProc.toolName} ]]\n\n<think>\n${output}\n</think>`;
            webToolProc.message.functionResponse = output;
            webToolProc.message.rawContent = content;
            webToolProc.message.content = content;
            if (webToolProc.stopped) {
                webToolProc.stopped = false;
                return; // Don't continue: the user stopped it
            }
            requester.makeRequest(); // Continue with the results
        }
    }

    function handleFunctionCall(name, args: var, message: AiMessageData) {
        if (name === "switch_to_search_mode") {
            const modelId = root.currentModelId;
            root.geminiSearchTurn = true;
            root.postResponseHook = () => { root.geminiSearchTurn = false; }
            addFunctionOutputMessage(name, Translation.tr("Switched to search mode. Continue with the user's request."))
            requester.makeRequest();
        } else if (name === "web_search" || name === "fetch_url") {
            const argument = String((name === "web_search" ? args?.query : args?.url) ?? "").trim();
            if (argument.length === 0) {
                addFunctionOutputMessage(name, Translation.tr("Invalid arguments. Must provide `%1`.").arg(name === "web_search" ? "query" : "url"));
                requester.makeRequest(); // Let the model try again
                return;
            }
            root.runWebTool(name, argument);
        } else if (name === "get_shell_config") {
            const configJson = CF.ObjectUtils.toPlainObject(Config.options)
            addFunctionOutputMessage(name, JSON.stringify(configJson));
            requester.makeRequest();
        } else if (name === "set_shell_config") {
            if (!args.key || !args.value) {
                addFunctionOutputMessage(name, Translation.tr("Invalid arguments. Must provide `key` and `value`."));
                return;
            }
            const key = args.key;
            const value = args.value;
            Config.setNestedValue(key, value);
            addFunctionOutputMessage(name, Translation.tr("Set %1 to %2").arg(key).arg(value));
            requester.makeRequest(); // Let the model confirm
        } else if (name === "run_shell_command") {
            if (!args.command || args.command.length === 0) {
                addFunctionOutputMessage(name, Translation.tr("Invalid arguments. Must provide `command`."));
                return;
            }
            const contentToAppend = `\n\n**Command execution request**\n\n\`\`\`command\n${args.command}\n\`\`\``;
            message.rawContent += contentToAppend;
            message.content += contentToAppend;
            message.functionPending = true; // Use thinking to indicate the command is waiting for approval
        }
        else root.addMessage(Translation.tr("Unknown function call: %1").arg(name), "assistant");
    }

    function chatToJson() {
        return root.messageIDs.map(id => {
            const message = root.messageByID[id]
            return ({
                "role": message.role,
                "rawContent": message.rawContent,
                "fileMimeType": message.fileMimeType,
                "fileUri": message.fileUri,
                "localFilePath": message.localFilePath,
                "model": message.model,
                "thinking": false,
                "done": true,
                "annotations": message.annotations,
                "annotationSources": message.annotationSources,
                "functionName": message.functionName,
                "functionCall": message.functionCall,
                "functionResponse": message.functionResponse,
                "visibleToUser": message.visibleToUser,
            })
        })
    }

    FileView {
        id: chatSaveFile
        property string chatName: ""
        path: chatName.length > 0 ? `${Directories.aiChats}/${chatName}.json` : ""
        blockLoading: true // Prevent race conditions
    }

    /**
     * Saves chat to a JSON list of message objects.
     * @param chatName name of the chat
     */
    function saveChat(chatName) {
        chatSaveFile.chatName = chatName.trim()
        const saveContent = JSON.stringify(root.chatToJson())
        chatSaveFile.setText(saveContent)
        getSavedChats.running = true;
    }

    /**
     * Loads chat from a JSON list of message objects.
     * @param chatName name of the chat
     */
    function loadChat(chatName) {
        root.flushSessionSave();
        try {
            chatSaveFile.chatName = chatName.trim()
            chatSaveFile.reload()
            const saveContent = chatSaveFile.text()
            // console.log(saveContent)
            const saveData = JSON.parse(saveContent)
            root.clearMessages()
            root.messageIDs = saveData.map((_, i) => {
                return i
            })
            // console.log(JSON.stringify(messageIDs))
            for (let i = 0; i < saveData.length; i++) {
                const message = saveData[i];
                root.messageByID[i] = root.aiMessageComponent.createObject(root, {
                    "role": message.role,
                    "rawContent": message.rawContent,
                    "content": message.rawContent,
                    "fileMimeType": message.fileMimeType,
                    "fileUri": message.fileUri,
                    "localFilePath": message.localFilePath,
                    "model": message.model,
                    "thinking": message.thinking,
                    "done": message.done,
                    "annotations": message.annotations,
                    "annotationSources": message.annotationSources,
                    "functionName": message.functionName,
                    "functionCall": message.functionCall,
                    "functionResponse": message.functionResponse,
                    "visibleToUser": message.visibleToUser,
                });
            }
            // Continue it as a new session
            root.currentSessionId = "";
            root.currentSessionTitle = chatName.trim();
            root.currentSessionTitleSource = "user";
            root.currentSessionCreated = 0;
            root.scheduleSessionSave();
        } catch (e) {
            console.log("[AI] Could not load chat: ", e);
        } finally {
            getSavedChats.running = true;
        }
    }
}
