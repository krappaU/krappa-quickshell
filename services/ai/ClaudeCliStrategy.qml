import QtQuick
import qs.modules.common
import qs.modules.common.functions as CF

/**
 * Runs the local Claude Code CLI (`claude -p`) instead of calling an HTTP API, so a Claude
 * subscription login can be used without an API key.
 *
 * - The model's `endpoint` holds the path of the `claude` binary and `model` the model alias
 *   (sonnet, opus, haiku, ...). The effort level is `ai.claudeCli.effort`, read on each request.
 * - Requests are stateless: earlier turns are sent in the prompt inside <conversation_history>,
 *   so regenerating, deleting messages and loading saved chats work as with the HTTP models.
 * - No tools by default. The search toggle enables the CLI's WebSearch/WebFetch, and attached
 *   files are readable through Read, limited to exactly those paths.
 * - Settings files (and their hooks), MCP servers, slash commands and session saving are off.
 */
ApiStrategy {
    id: root

    readonly property string workingDirectory: "/tmp/quickshell/ai/claude-cli"
    readonly property string historyNote: "\n\nThis chat is relayed through a stateless interface: the earlier turns of the conversation are included in the user's message inside <conversation_history> tags. Reply only to the latest message, and don't mention the tags."

    // Response parsing state
    property bool inThink: false
    property bool streamedSinceMessageStart: false
    property var blocks: ({})
    property var diagnostics: [] // Non-JSON output (stderr), shown only if no proper result arrives
    property bool sawResult: false

    function buildEndpoint(model: AiModel): string { return model.endpoint; }
    function buildRequestData(model: AiModel, messages, systemPrompt: string, temperature: real, tools: list<var>, filePath: string) { return {}; }
    function buildAuthorizationHeader(apiKeyEnvVarName: string): string { return ""; }

    function reset() {
        root.inThink = false;
        root.streamedSinceMessageStart = false;
        root.blocks = {};
        root.diagnostics = [];
        root.sawResult = false;
    }

    // ------------------------------------------------------------------ request
    function quote(text) {
        return `'${CF.StringUtils.shellSingleQuoteEscape(text)}'`;
    }

    function stripThinking(text) {
        return String(text ?? "").replace(/<think>[\s\S]*?<\/think>/g, "").trim();
    }

    /**
     * Turns the chat into one prompt. Attached files are kept with the user turn they belong
     * to (the shell stores them on the following assistant message).
     */
    function buildPrompt(messages, filePath) {
        const turns = [];
        for (const message of messages) {
            if (message.role === "assistant") {
                if (message.localFilePath && turns.length > 0 && turns[turns.length - 1].role === "user")
                    turns[turns.length - 1].files.push(message.localFilePath);
                const text = root.stripThinking(message.rawContent);
                if (text.length > 0) turns.push({ role: "assistant", text: text, files: [] });
            } else if (message.role === "user") {
                turns.push({ role: "user", text: String(message.rawContent ?? ""), files: [] });
            }
        }
        if (filePath && filePath.length > 0) {
            if (turns.length > 0 && turns[turns.length - 1].role === "user") turns[turns.length - 1].files.push(filePath);
            else turns.push({ role: "user", text: "", files: [filePath] });
        }

        const render = turn => turn.text + turn.files.map(f => `\n\n[Attached file: ${f} (use the Read tool to view it)]`).join("");
        const last = turns.length > 0 && turns[turns.length - 1].role === "user" ? turns.pop() : null;
        const files = [...turns, ...(last ? [last] : [])].reduce((all, turn) => all.concat(turn.files), []);

        if (turns.length === 0) return { prompt: last ? render(last) : "", files: files, hasHistory: false };

        const history = turns.map(turn => `<${turn.role}>\n${render(turn)}\n</${turn.role}>`).join("\n");
        const current = last ? render(last) : "Continue.";
        return {
            prompt: `<conversation_history>\n${history}\n</conversation_history>\n\n${current}`,
            files: files,
            hasHistory: true,
        };
    }

    function buildRequestScript(model: AiModel, messages, systemPrompt: string, toolNames: var, filePath: string): string {
        const built = root.buildPrompt(messages, filePath);

        const tools = [];
        const allowed = [];
        if ((toolNames ?? []).includes("search")) {
            tools.push("WebSearch", "WebFetch");
            allowed.push("WebSearch", "WebFetch");
        }
        if (built.files.length > 0) {
            tools.push("Read");
            // "//" prefix = absolute path in permission rules
            for (const file of built.files) allowed.push(`Read(/${file.startsWith("/") ? file : "/" + file})`);
        }

        const args = [
            model.endpoint, "-p",
            "--output-format", "stream-json", "--verbose", "--include-partial-messages",
            "--no-session-persistence",
            "--setting-sources", "",
            "--strict-mcp-config",
            "--disable-slash-commands",
            "--model", model.model,
            "--tools", tools.join(","),
            "--system-prompt", systemPrompt + (built.hasHistory ? root.historyNote : ""),
        ];
        if (allowed.length > 0) args.push("--allowedTools", allowed.join(","));
        const effort = Config.options?.ai?.claudeCli?.effort ?? "";
        if (effort.length > 0) args.push("--effort", effort);

        return `mkdir -p ${root.quote(root.workingDirectory)} && cd ${root.quote(root.workingDirectory)} || exit 1\n`
            + `printf '%s' ${root.quote(built.prompt)} | ${args.map(arg => root.quote(arg)).join(" ")} 2>&1\n`;
    }

    // ----------------------------------------------------------------- response
    function append(message, text) {
        message.content += text;
        message.rawContent += text;
    }

    function openThink(message) {
        if (root.inThink) return;
        root.inThink = true;
        root.append(message, "\n\n<think>\n\n");
    }

    function closeThink(message) {
        if (!root.inThink) return;
        root.inThink = false;
        root.append(message, "\n\n</think>\n\n");
    }

    function describeTool(name, inputJson) {
        let input = {};
        try { input = JSON.parse(inputJson || "{}"); } catch (e) {}
        if (name === "WebSearch") return `Searching the web: ${input.query ?? ""}`;
        if (name === "WebFetch") return `Reading ${input.url ?? "a web page"}`;
        if (name === "Read") return `Reading ${String(input.file_path ?? "the attached file").split("/").pop()}`;
        return `Using ${name}`;
    }

    function parseResponseLine(line, message) {
        let data;
        try {
            data = JSON.parse(line);
        } catch (e) {
            // Not stream-json: CLI diagnostics and errors (stderr is merged into stdout)
            root.diagnostics.push(line);
            return {};
        }

        if (data.type === "stream_event") {
            const event = data.event ?? {};
            if (event.type === "message_start") {
                root.streamedSinceMessageStart = false;
                root.blocks = {};
            } else if (event.type === "content_block_start") {
                const block = event.content_block ?? {};
                if (block.type === "thinking") root.openThink(message);
                else if (block.type === "text") root.closeThink(message);
                else if (block.type === "tool_use" || block.type === "server_tool_use")
                    root.blocks[event.index] = { name: block.name, json: "" };
            } else if (event.type === "content_block_delta") {
                const delta = event.delta ?? {};
                root.streamedSinceMessageStart = true;
                if (delta.type === "text_delta") {
                    root.closeThink(message);
                    root.append(message, delta.text ?? "");
                } else if (delta.type === "thinking_delta") {
                    root.openThink(message);
                    root.append(message, delta.thinking ?? "");
                } else if (delta.type === "input_json_delta" && root.blocks[event.index]) {
                    root.blocks[event.index].json += delta.partial_json ?? "";
                }
            } else if (event.type === "content_block_stop" && root.blocks[event.index]) {
                const block = root.blocks[event.index];
                root.openThink(message);
                root.append(message, `\n\n*${root.describeTool(block.name, block.json)}*\n\n`);
                delete root.blocks[event.index];
            }
            return {};
        }

        if (data.type === "assistant") {
            // Messages the CLI makes up itself (e.g. login or limit errors) aren't streamed
            if (!root.streamedSinceMessageStart) {
                for (const block of data.message?.content ?? []) {
                    if (block.type === "text" && block.text) {
                        root.closeThink(message);
                        root.append(message, block.text);
                    }
                }
            }
            root.streamedSinceMessageStart = true;
            return {};
        }

        if (data.type === "rate_limit_event") {
            return { rateLimit: data.rate_limit_info ?? null };
        }

        if (data.type === "result") {
            root.sawResult = true;
            root.closeThink(message);
            if (data.is_error || (data.subtype && data.subtype !== "success")) {
                const error = data.result || (data.errors ?? []).join("\n") || data.subtype;
                if (error && !message.content.includes(error)) root.append(message, `\n\n**Error**: ${error}`);
            }
            const usage = data.usage ?? {};
            const input = (usage.input_tokens ?? 0) + (usage.cache_read_input_tokens ?? 0) + (usage.cache_creation_input_tokens ?? 0);
            const output = usage.output_tokens ?? 0;
            return {
                finished: true,
                tokenUsage: { input: input, output: output, total: input + output },
                cost: data.total_cost_usd,
            };
        }

        return {};
    }

    function onRequestFinished(message) {
        root.closeThink(message);
        if (!root.sawResult) {
            // The CLI died or couldn't start: show what it printed
            const output = root.diagnostics.join("\n").trim();
            root.append(message, `\n\n**Error**: ${output.length > 0 ? output : "the Claude CLI exited without a response"}`);
        }
        return {};
    }
}
