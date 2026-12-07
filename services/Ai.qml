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

    // Gemini: https://ai.google.dev/gemini-api/docs/function-calling
    // OpenAI: https://platform.openai.com/docs/guides/function-calling
    property string currentTool: Config?.options.ai.tool ?? "none"
    property var tools: {
        "gemini": {
            "functions": [{"functionDeclarations": [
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
            ]}],
            "search": [{
                "google_search": {}
            }],
            "none": []
        },
        "openai": {
            "functions": root.openAiFunctionTools,
            "search": [],
            "none": [],
        },
        "mistral": {
            "functions": root.openAiFunctionTools,
            "search": [],
            "none": [],
        },
        "ollama": {
            "functions": root.openAiFunctionTools,
            "none": [],
        },
        // Claude Code CLI: "search" enables its WebSearch/WebFetch tools (see ClaudeCliStrategy)
        "claude-cli": {
            "search": [],
            "none": [],
        },
    }
    property list<var> availableTools: Object.keys(root.tools?.[models[currentModelId]?.api_format] || {})
    property var toolDescriptions: {
        "functions": Translation.tr("Commands, edit configs, search.\nTakes an extra turn to switch to search mode if that's needed"),
        "search": Translation.tr("Gives the model search capabilities (immediately)"),
        "none": Translation.tr("Disable tools")
    }

    // Model properties:
    // - name: Name of the model
    // - icon: Icon name of the model
    // - description: Description of the model
    // - endpoint: Endpoint of the model
    // - model: Model name of the model
    // - requires_key: Whether the model requires an API key
    // - key_id: The identifier of the API key. Use the same identifier for models that can be accessed with the same key.
    // - key_get_link: Link to get an API key
    // - key_get_description: Description of pricing and how to get an API key
    // - api_format: The API format of the model. Can be "openai" or "gemini". Default is "openai".
    // - extraParams: Extra parameters to be passed to the model. This is a JSON object.
    property var models: Config.options.policies.ai === 2 ? {} : {
        "gemini-2.0-flash": aiModelComponent.createObject(this, {
            "name": "Gemini 2.0 Flash",
            "icon": "google-gemini-symbolic",
            "description": Translation.tr("Online | Google's model\nFast, can perform searches for up-to-date information"),
            "homepage": "https://aistudio.google.com",
            "endpoint": "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.0-flash:streamGenerateContent",
            "model": "gemini-2.0-flash",
            "requires_key": true,
            "key_id": "gemini",
            "key_get_link": "https://aistudio.google.com/app/apikey",
            "key_get_description": Translation.tr("**Pricing**: free. Data used for training.\n\n**Instructions**: Log into Google account, allow AI Studio to create Google Cloud project or whatever it asks, go back and click Get API key"),
            "api_format": "gemini",
        }),
        "gemini-2.5-flash": aiModelComponent.createObject(this, {
            "name": "Gemini 2.5 Flash",
            "icon": "google-gemini-symbolic",
            "description": Translation.tr("Online | Google's model\nNewer model that's slower than its predecessor but should deliver higher quality answers"),
            "homepage": "https://aistudio.google.com",
            "endpoint": "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:streamGenerateContent",
            "model": "gemini-2.5-flash",
            "requires_key": true,
            "key_id": "gemini",
            "key_get_link": "https://aistudio.google.com/app/apikey",
            "key_get_description": Translation.tr("**Pricing**: free. Data used for training.\n\n**Instructions**: Log into Google account, allow AI Studio to create Google Cloud project or whatever it asks, go back and click Get API key"),
            "api_format": "gemini",
        }),
        "gemini-2.5-flash-pro": aiModelComponent.createObject(this, {
            "name": "Gemini 2.5 Pro",
            "icon": "google-gemini-symbolic",
            "description": Translation.tr("Online | Google's model\nGoogle's state-of-the-art multipurpose model that excels at coding and complex reasoning tasks."),
            "homepage": "https://aistudio.google.com",
            "endpoint": "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-pro:streamGenerateContent",
            "model": "gemini-2.5-pro",
            "requires_key": true,
            "key_id": "gemini",
            "key_get_link": "https://aistudio.google.com/app/apikey",
            "key_get_description": Translation.tr("**Pricing**: free. Data used for training.\n\n**Instructions**: Log into Google account, allow AI Studio to create Google Cloud project or whatever it asks, go back and click Get API key"),
            "api_format": "gemini",
        }),
        "gemini-2.5-flash-lite": aiModelComponent.createObject(this, {
            "name": "Gemini 2.5 Flash-Lite",
            "icon": "google-gemini-symbolic",
            "description": Translation.tr("Online | Google's model\nA Gemini 2.5 Flash model optimized for cost-efficiency and high throughput."),
            "homepage": "https://aistudio.google.com",
            "endpoint": "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash-lite:streamGenerateContent",
            "model": "gemini-2.5-flash-lite",
            "requires_key": true,
            "key_id": "gemini",
            "key_get_link": "https://aistudio.google.com/app/apikey",
            "key_get_description": Translation.tr("**Pricing**: free. Data used for training.\n\n**Instructions**: Log into Google account, allow AI Studio to create Google Cloud project or whatever it asks, go back and click Get API key"),
            "api_format": "gemini",
        }),
        "mistral-medium-3": aiModelComponent.createObject(this, {
            "name": "Mistral Medium 3",
            "icon": "mistral-symbolic",
            "description": Translation.tr("Online | %1's model | Delivers fast, responsive and well-formatted answers. Disadvantages: not very eager to do stuff; might make up unknown function calls").arg("Mistral"),
            "homepage": "https://mistral.ai/news/mistral-medium-3",
            "endpoint": "https://api.mistral.ai/v1/chat/completions",
            "model": "mistral-medium-2505",
            "requires_key": true,
            "key_id": "mistral",
            "key_get_link": "https://console.mistral.ai/api-keys",
            "key_get_description": Translation.tr("**Instructions**: Log into Mistral account, go to Keys on the sidebar, click Create new key"),
            "api_format": "mistral",
        }),
        "github-gpt-5-nano": aiModelComponent.createObject(this, {
            "name": "GPT-5 Nano (GH Models)",
            "icon": "github-symbolic",
            "api_format": "openai",
            "description": Translation.tr("Online via %1 | %2's model").arg("GitHub Models").arg("OpenAI"),
            "homepage": "https://github.com/marketplace/models",
            "endpoint": "https://models.inference.ai.azure.com/chat/completions",
            "model": "gpt-5-nano",
            "requires_key": true,
            "key_id": "github",
            "key_get_link": "https://github.com/settings/tokens",
            "key_get_description": Translation.tr("**Pricing**: Free tier available with limited rates. See https://docs.github.com/en/billing/concepts/product-billing/github-models\n\n**Instructions**: Generate a GitHub personal access token with Models permission, then set as API key here\n\n**Note**: To use this you will have to set the temperature parameter to 1"),
        }),
        "openrouter-deepseek-r1": aiModelComponent.createObject(this, {
            "name": "DeepSeek R1",
            "icon": "deepseek-symbolic",
            "description": Translation.tr("Online via %1 | %2's model").arg("OpenRouter").arg("DeepSeek"),
            "homepage": "https://openrouter.ai/deepseek/deepseek-r1:free",
            "endpoint": "https://openrouter.ai/api/v1/chat/completions",
            "model": "deepseek/deepseek-r1:free",
            "requires_key": true,
            "key_id": "openrouter",
            "key_get_link": "https://openrouter.ai/settings/keys",
            "key_get_description": Translation.tr("**Pricing**: free. Data use policy varies depending on your OpenRouter account settings.\n\n**Instructions**: Log into OpenRouter account, go to Keys on the topright menu, click Create API Key"),
        }),
    }
    property var modelList: Object.keys(root.models)
    property var currentModelId: Persistent.states?.ai?.model || modelList[0]
    property var currentModel: models[currentModelId] || models[modelList[0]]

    property var apiStrategies: {
        "openai": openaiApiStrategy.createObject(this),
        "gemini": geminiApiStrategy.createObject(this),
        "mistral": mistralApiStrategy.createObject(this),
        "ollama": ollamaApiStrategy.createObject(this),
        "claude-cli": claudeCliStrategy.createObject(this),
    }
    property ApiStrategy currentApiStrategy: apiStrategies[models[currentModelId]?.api_format || "openai"]
    property string requestScriptFilePath: "/tmp/quickshell/ai/request.sh"
    property string pendingFilePath: ""

    Component.onCompleted: {
        setModel(currentModelId, false, false); // Do necessary setup for model
        if (Config.ready) {
            findClaudeCli.running = true;
            root.refreshOllamaModels();
        }
    }

    Connections {
        target: Config
        function onReadyChanged() {
            if (Config.ready) {
                findClaudeCli.running = true;
                root.refreshOllamaModels();
            }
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
            onStreamFinished: root.addClaudeCliModels(text.trim())
        }
    }

    function addClaudeCliModels(cliPath) {
        const options = Config.options?.ai?.claudeCli;
        if (!cliPath || !options?.enable || Config.options.policies.ai !== 1) return;
        for (const alias of options.models ?? []) {
            const id = root.safeModelName(`claude-cli-${alias}`).toLowerCase();
            if (root.models[id]) continue;
            const prettyAlias = String(alias).charAt(0).toUpperCase() + String(alias).slice(1);
            root.addModel(id, {
                "name": `Claude ${prettyAlias} (CLI)`,
                "icon": "spark-symbolic",
                "description": Translation.tr("Claude Code CLI | Uses your Claude subscription login, no API key needed.\nModel alias: %1. Temperature isn't used.").arg(alias),
                "homepage": "https://claude.com/claude-code",
                "endpoint": cliPath,
                "model": alias,
                "requires_key": false,
                "api_format": "claude-cli",
            });
        }
        root.updateDefaultModel();
    }

    function guessModelLogo(model) {
        if (model.includes("llama")) return "ollama-symbolic";
        if (model.includes("gemma")) return "google-gemini-symbolic";
        if (model.includes("deepseek")) return "deepseek-symbolic";
        if (/^phi\d*:/i.test(model)) return "microsoft-symbolic";
        return "ollama-symbolic";
    }

    function loadExtraModels() {
        if (!Config.ready) return;
        (Config?.options.ai?.extraModels ?? []).forEach(model => {
            const safeModelName = root.safeModelName(model["model"]);
            // Only add if it doesn't already exist
            if (!root.models[safeModelName]) {
                root.addModel(safeModelName, model);
            }
        });
        root.updateDefaultModel()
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

    function addModel(modelName, data) {
        root.models[modelName] = aiModelComponent.createObject(this, data);
    }

    OllamaClient {
        id: ollamaClient
    }
    property var ollamaModelIds: []
    property bool ollamaRefreshing: false

    function describeOllamaModel(info) {
        const details = [info.parameterSize, info.quantization].filter(text => text.length > 0);
        const capabilities = (info.capabilities ?? []).filter(capability => capability !== "completion");
        if (capabilities.length > 0) details.push(capabilities.join(", "));
        if (info.contextLength > 0) details.push(Translation.tr("up to %1 tokens of context").arg(info.contextLength));
        return Translation.tr("Local Ollama model | %1").arg(info.name) + (details.length > 0 ? `\n${details.join(" · ")}` : "");
    }

    /**
     * Syncs the Ollama models with what the Ollama server has: adds new ones, updates existing ones
     * and removes deleted ones (except the selected one). Runs at startup and when the sidebar opens.
     */
    function refreshOllamaModels(feedback = false) {
        if (root.ollamaRefreshing) return;
        root.ollamaRefreshing = true;
        ollamaClient.fetchModels(list => {
            root.ollamaRefreshing = false;
            if (list === null) {
                if (feedback) root.addMessage(Translation.tr("Couldn't reach Ollama at %1").arg(ollamaClient.host), root.interfaceRole);
                root.loadExtraModels();
                return;
            }
            const ids = [];
            let added = 0;
            for (const info of list) {
                const id = root.safeModelName(info.name);
                const data = {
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
                const existing = root.models[id];
                if (existing && root.ollamaModelIds.includes(id)) {
                    for (const key in data) existing[key] = data[key];
                } else if (!existing) {
                    root.addModel(id, data);
                    added++;
                } else {
                    continue; // An extra model with the same name: keep it
                }
                ids.push(id);
            }
            const removed = root.ollamaModelIds.filter(id => !ids.includes(id) && id !== root.currentModelId);
            for (const id of removed) {
                root.models[id].destroy();
                delete root.models[id];
            }
            root.ollamaModelIds = [...ids, ...root.ollamaModelIds.filter(id => !ids.includes(id) && !removed.includes(id))];
            root.loadExtraModels();
            if (feedback) root.addMessage(Translation.tr("Ollama at %1: %2 models (%3 new, %4 removed)")
                .arg(ollamaClient.host).arg(ids.length).arg(added).arg(removed.length), root.interfaceRole);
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

    function updateDefaultModel() {
        root.models = Object.assign({}, root.models); // Notify bindings that read models[...]
        root.modelList = Object.keys(root.models);

        if (root.modelList.includes(root.currentModelId)) {
            root.setModel(root.currentModelId, false, false);
        }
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
            if (Config.options.policies.ai === 2 && model.api_format !== "ollama" && !model.endpoint.includes("localhost")) {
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

    function setTool(tool) {
        if (!root.tools[models[currentModelId]?.api_format] || !(tool in root.tools[models[currentModelId]?.api_format])) {
            root.addMessage(Translation.tr("Invalid tool. Supported tools:\n- %1").arg(root.availableTools.join("\n- ")), root.interfaceRole);
            return false;
        }
        Config.options.ai.tool = tool;
        return true;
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

        function markDone() {
            requester.message.done = true;
            const model = root.models[requester.message.model];
            if (model?.api_format === "ollama") root.checkOllamaContext(model);
            if (root.postResponseHook) {
                root.postResponseHook();
                root.postResponseHook = null; // Reset hook after use
            }
            root.saveChat("lastSession")
            root.responseFinished()
        }

        function makeRequest() {
            if (requester.running) {
                requester.requestQueued = true;
                return;
            }
            const model = models[currentModelId];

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
            const requestTools = root.tools[model.api_format]?.[root.currentTool] ?? [];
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
            let scriptRequestContent = requester.currentStrategy.buildRequestScript(model, filteredMessageArray, root.systemPrompt, root.currentTool, attachedFilePath, root.temperature, requestTools)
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
                    if (result.finished) {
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

    function rejectCommand(message: AiMessageData) {
        if (!message.functionPending) return;
        message.functionPending = false; // User decided, no more "thinking"
        addFunctionOutputMessage(message.functionName, Translation.tr("Command rejected by user"))
    }

    function approveCommand(message: AiMessageData) {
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

    function handleFunctionCall(name, args: var, message: AiMessageData) {
        if (name === "switch_to_search_mode") {
            const modelId = root.currentModelId;
            root.currentTool = "search"
            root.postResponseHook = () => { root.currentTool = "functions" }
            addFunctionOutputMessage(name, Translation.tr("Switched to search mode. Continue with the user's request."))
            requester.makeRequest();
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
        } catch (e) {
            console.log("[AI] Could not load chat: ", e);
        } finally {
            getSavedChats.running = true;
        }
    }
}
