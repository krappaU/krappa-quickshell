import QtQuick
import qs.modules.common
import qs.modules.common.functions as CF

/**
 * Talks to a llama-swap server's OpenAI-compatible /v1/chat/completions. Text output models only:
 * image generation models are not listed (see LlamaSwapClient), while vision models (a modality
 * like "text+image->text") are shown and do receive attached images.
 *
 * - Tool calls use the OpenAI-style function list. llama-swap streams the arguments in fragments,
 *   so they are accumulated per call and the call is emitted when the stream says it's done.
 * - Reasoning arrives as `reasoning_content` and is shown as a think block.
 * - Attached images are sent as OpenAI `image_url` data URLs, base64-encoded by the request
 *   script, so big images don't hit the argument length limit. Only PNG and JPEG, which is what
 *   llama.cpp can decode; other types are skipped with a notice.
 */
ApiStrategy {
    id: root

    readonly property string imagePlaceholderPrefix: "__QS_LLAMASWAP_IMAGES_"
    readonly property string imagePlaceholderSuffix: "__"
    // Image types llama.cpp's backends can decode
    readonly property string imageMimePattern: "image/png|image/jpeg"

    // Response parsing state
    property bool inThink: false
    property var pendingToolCall: null // { id, name, arguments } accumulated across chunks
    property bool toolCallEmitted: false
    property bool sawOutput: false

    function buildEndpoint(model: AiModel): string { return model.endpoint; }
    function buildAuthorizationHeader(apiKeyEnvVarName: string): string { return ""; }

    function reset() {
        root.inThink = false;
        root.pendingToolCall = null;
        root.toolCallEmitted = false;
        root.sawOutput = false;
    }

    function quote(text) {
        return `'${CF.StringUtils.shellSingleQuoteEscape(String(text))}'`;
    }

    // What's sent back as the assistant's turn: no thinking, no function call marker (sent as tool_calls)
    function cleanAssistantContent(text) {
        let content = String(text ?? "").replace(/<think>[\s\S]*?<\/think>/g, "");
        const functionMarker = content.indexOf("\n\n[[ Function: ");
        if (functionMarker !== -1) content = content.slice(0, functionMarker);
        return content.trim();
    }

    /**
     * Chat messages -> OpenAI messages. Attached files are kept with the user turn they belong to
     * (the shell stores them on the following assistant message) and become `image_url` content
     * parts with placeholders; the request script splices the base64 data URLs in. Returns the
     * messages and the file list the placeholders stand for.
     */
    function buildMessages(messages, systemPrompt, filePath) {
        const result = [{ role: "system", content: systemPrompt }];
        const imageFiles = [];
        let lastUser = null;
        let toolCallId = null;
        for (const message of messages) {
            if (message.role === "assistant") {
                if (message.localFilePath && lastUser) lastUser.files.push(message.localFilePath);
                const entry = { role: "assistant", content: root.cleanAssistantContent(message.rawContent) };
                if (message.functionName && message.functionName.length > 0 && message.functionCall) {
                    entry.tool_calls = [{ id: `call_${result.length}`, function: { name: message.functionName, arguments: JSON.stringify(message.functionCall.args ?? {}) } }];
                    toolCallId = entry.tool_calls[0].id;
                }
                if (entry.content.length === 0 && !entry.tool_calls) continue;
                result.push(entry);
                lastUser = null;
            } else if (message.role === "user") {
                if (message.functionName && message.functionName.length > 0) {
                    if (toolCallId === null) continue; // Result without the call it answers: nothing to attach it to
                    result.push({ role: "tool", tool_call_id: toolCallId, content: String(message.functionResponse ?? "") });
                    toolCallId = null;
                    lastUser = null;
                } else {
                    lastUser = { role: "user", content: String(message.rawContent ?? ""), files: [] };
                    result.push(lastUser);
                }
            }
        }
        if (filePath && filePath.length > 0) {
            if (lastUser) lastUser.files.push(filePath);
            else result.push({ role: "user", content: "", files: [filePath] });
        }
        // A tool call without its result yet
        if (toolCallId !== null) result.push({ role: "tool", tool_call_id: toolCallId, content: "" });
        for (const entry of result) {
            if (!entry.files) continue;
            const text = String(entry.content ?? "");
            const parts = [];
            if (text.length > 0) parts.push({ type: "text", text });
            for (const file of entry.files) {
                parts.push({ type: "image_url", image_url: { url: `${root.imagePlaceholderPrefix}${imageFiles.length}${root.imagePlaceholderSuffix}` } });
                imageFiles.push(file);
            }
            entry.content = parts.length > 0 ? parts : text;
            delete entry.files;
        }
        return { messages: result, imageFiles };
    }

    function buildBody(model, messages, temperature, tools) {
        const body = {
            "model": model.model,
            "messages": messages,
            "stream": true,
            "stream_options": { "include_usage": true },
            "temperature": temperature,
        };
        if (tools.length > 0) body.tools = tools;
        return model.extraParams ? Object.assign(body, model.extraParams) : body;
    }

    function buildRequestData(model, messages, systemPrompt, temperature, tools, filePath) {
        return root.buildBody(model, root.buildMessages(messages, systemPrompt, filePath).messages, temperature, tools ?? []);
    }

    function noticeLine(text) {
        return root.quote(JSON.stringify({ qs_notice: text }));
    }

    function buildRequestScript(model: AiModel, messages, systemPrompt: string, toolNames: var, filePath: string, temperature: real, tools: list<var>) {
        const built = root.buildMessages(messages, systemPrompt, filePath);
        const json = JSON.stringify(root.buildBody(model, built.messages, temperature, tools ?? []));

        let script = "";
        // Prints an image as a quoted base64 data URL, an empty string for unreadable files or
        // other types (the placeholders include their JSON quotes, which the split below
        // consumes). jq then drops the image parts whose URL is empty.
        script += 'qs_data_url() {\n'
            + '    local f mime\n'
            + '    f="$1"\n'
            + '    mime="$(file -b --mime-type -- "$f" 2>/dev/null)"\n'
            + `    case "$mime" in\n        ${root.imageMimePattern}) printf '"data:%s;base64,' "$mime"; base64 -w0 -- "$f"; printf '"' ;;\n        *) printf '""' ;;\n    esac\n`
            + '}\n';

        // Notices shown above the reply
        if (filePath && filePath.length > 0) {
            const fileName = filePath.split("/").pop();
            script += `case "$(file -b --mime-type -- ${root.quote(filePath)} 2>/dev/null)" in ${root.imageMimePattern}) ;; *) printf '%s\\n' ${root.noticeLine(`${fileName} wasn't sent: llama-swap models only take PNG and JPEG images.`)} ;; esac\n`;
            // "Can't see images" only when the server reported the modality and it has no image input
            const modalityReported = String(model.modality ?? "").length > 0;
            if (modalityReported && !model.capabilities.includes("vision"))
                script += `printf '%s\\n' ${root.noticeLine(`${model.name} can't see images.`)}\n`;
        }

        // Body on stdin, images spliced in where the placeholders are, then empty image parts
        // (unsupported types) dropped
        const parts = json.split(new RegExp(`"${root.imagePlaceholderPrefix}(\\d+)${root.imagePlaceholderSuffix}"`));
        script += "{\n";
        for (let i = 0; i < parts.length; i++) {
            if (i % 2 === 0) script += `    printf '%s' ${root.quote(parts[i])}\n`;
            else script += `    qs_data_url ${root.quote(built.imageFiles[parseInt(parts[i])])}\n`;
        }
        // The pipeline hangs off the closing brace: bash can't continue it on a later line
        let tail = "}";
        if (built.imageFiles.length > 0)
            tail += ` | jq -c '.messages |= map(.content |= (if type == "array" then map(select(.type != "image_url" or (.image_url.url != ""))) else . end))'`;
        script += tail + ` | curl --no-buffer -sS ${root.quote(root.buildEndpoint(model))} -H 'Content-Type: application/json' --data-binary @- 2>&1\n`;
        return script;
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

    // The function call is finished (finish_reason "tool_calls"): emit it into the chat
    function emitPendingToolCall(message) {
        const call = root.pendingToolCall;
        if (!call || root.toolCallEmitted) return {};
        root.toolCallEmitted = true;
        root.pendingToolCall = null;
        let args = {};
        try { args = JSON.parse(call.arguments || "{}"); } catch (e) {}
        root.closeThink(message);
        root.append(message, `\n\n[[ Function: ${call.name}(${JSON.stringify(args, null, 2)}) ]]\n`);
        message.functionName = call.name;
        root.sawOutput = true;
        return { functionCall: { name: call.name, args: args } };
    }

    function parseResponseLine(line, message) {
        const trimmed = line.trim();
        if (trimmed.length === 0 || trimmed.startsWith(":")) return {}; // keep-alive
        if (trimmed === "data: [DONE]" || trimmed === "[DONE]") return { finished: true };

        let data;
        try {
            data = JSON.parse(trimmed.startsWith("data:") ? trimmed.slice(5).trim() : trimmed);
        } catch (e) {
            // curl errors (stderr is merged into stdout)
            root.closeThink(message);
            let error = line.trim();
            if (/Failed to connect|Could not resolve/.test(error)) error += "\n\nIs llama-swap running?";
            root.append(message, `\n\n**Error**: ${error}`);
            root.sawOutput = true;
            return {};
        }

        if (data.qs_notice) {
            root.append(message, `*${data.qs_notice}*\n\n`);
            return {};
        }

        if (data.error) {
            root.closeThink(message);
            root.append(message, `\n\n**Error**: ${typeof data.error === "string" ? data.error : JSON.stringify(data.error)}`);
            root.sawOutput = true;
            return { finished: true };
        }

        if (data === "[DONE]") return { finished: true };

        const delta = data.choices?.[0]?.delta ?? {};
        const result = {};

        if (delta.reasoning_content && delta.reasoning_content.length > 0) {
            root.openThink(message);
            root.append(message, delta.reasoning_content);
            root.sawOutput = true;
        }
        if (delta.content && delta.content.length > 0) {
            root.closeThink(message);
            root.append(message, delta.content);
            root.sawOutput = true;
        }
        // Function calls stream in fragments: collect them until the finish
        if (Array.isArray(delta.tool_calls)) {
            for (const fragment of delta.tool_calls) {
                if (!root.pendingToolCall || fragment.index === undefined || fragment.index === root.pendingToolCall.index) {
                    const id = fragment.id ?? root.pendingToolCall?.id ?? `call_${Date.now()}`;
                    root.pendingToolCall = {
                        index: fragment.index ?? 0,
                        id: id,
                        name: (root.pendingToolCall?.name ?? "") + (fragment.function?.name ?? ""),
                        arguments: (root.pendingToolCall?.arguments ?? "") + (fragment.function?.arguments ?? ""),
                    };
                }
                root.sawOutput = true;
            }
        }

        const finishReason = data.choices?.[0]?.finish_reason;
        if (finishReason === "tool_calls") {
            const emit = root.emitPendingToolCall(message);
            if (emit.functionCall) result.functionCall = emit.functionCall;
        }

        if (data.usage) {
            result.tokenUsage = {
                input: data.usage.prompt_tokens ?? -1,
                output: data.usage.completion_tokens ?? -1,
                total: data.usage.total_tokens ?? -1,
            };
        }
        if (finishReason === "stop") {
            root.closeThink(message);
            result.finished = true;
        }
        if (finishReason === "length") {
            root.closeThink(message);
            root.append(message, "\n\n*The reply hit the length limit and was cut off.*");
            result.finished = true;
        }
        return result;
    }

    function onRequestFinished(message) {
        root.closeThink(message);
        if (!root.sawOutput)
            root.append(message, "\n\n**Error**: The server ended the request without a reply");
        return {};
    }
}