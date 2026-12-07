import QtQuick
import qs.modules.common
import qs.modules.common.functions as CF

/**
 * Talks to Ollama's native /api/chat instead of its OpenAI-compatible endpoint, which can't set the
 * context length, keep-alive or thinking level, and drops images.
 *
 * - `ai.ollama` in the config: contextLength (num_ctx), keepAlive, think (off, low, medium, high).
 * - Tool calls use the OpenAI-style function list. Tools and thinking are only sent to models whose
 *   capabilities (from /api/tags) include them, since Ollama rejects them otherwise.
 * - Attached images are sent base64-encoded. The request script builds the body on stdin, so big
 *   images don't hit the argument length limit. Other file types (SVG too) are skipped with a notice.
 */
ApiStrategy {
    id: root

    readonly property string imagePlaceholderPrefix: "__QS_OLLAMA_IMAGES_"
    readonly property string imagePlaceholderSuffix: "__"
    // Image types Ollama can decode (no SVG)
    readonly property string imageMimePattern: "image/png|image/jpeg|image/webp|image/gif|image/bmp"

    // Response parsing state
    property bool inThink: false
    property bool sawDone: false
    property bool sawOutput: false

    function buildEndpoint(model: AiModel): string { return model.endpoint; }
    function buildAuthorizationHeader(apiKeyEnvVarName: string): string { return ""; }

    function reset() {
        root.inThink = false;
        root.sawDone = false;
        root.sawOutput = false;
    }

    function quote(text) {
        return `'${CF.StringUtils.shellSingleQuoteEscape(String(text))}'`;
    }

    function hasCapability(model, capability) {
        return (model.capabilities ?? []).includes(capability);
    }

    // What's sent back as the assistant's turn: no thinking, no function call marker (sent as tool_calls)
    function cleanAssistantContent(text) {
        let content = String(text ?? "").replace(/<think>[\s\S]*?<\/think>/g, "");
        const functionMarker = content.indexOf("\n\n[[ Function: ");
        if (functionMarker !== -1) content = content.slice(0, functionMarker);
        return content.trim();
    }

    /**
     * Chat messages -> Ollama messages. Attached files are kept with the user turn they belong to
     * (the shell stores them on the following assistant message). Returns the messages with image
     * placeholders, and the file lists the placeholders stand for.
     */
    function buildMessages(messages, systemPrompt, filePath) {
        const result = [{ role: "system", content: systemPrompt }];
        let lastUser = null;
        for (const message of messages) {
            if (message.role === "assistant") {
                if (message.localFilePath && lastUser) lastUser.files.push(message.localFilePath);
                const entry = { role: "assistant", content: root.cleanAssistantContent(message.rawContent) };
                if (message.functionName && message.functionName.length > 0 && message.functionCall)
                    entry.tool_calls = [{ "function": { name: message.functionName, arguments: message.functionCall.args ?? {} } }];
                if (entry.content.length === 0 && !entry.tool_calls) continue;
                result.push(entry);
                lastUser = null;
            } else if (message.role === "user") {
                if (message.functionName && message.functionName.length > 0) {
                    result.push({ role: "tool", tool_name: message.functionName, content: String(message.functionResponse ?? "") });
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

        const imageGroups = [];
        for (const entry of result) {
            if (!entry.files) continue;
            if (entry.files.length > 0) {
                entry.images = `${root.imagePlaceholderPrefix}${imageGroups.length}${root.imagePlaceholderSuffix}`;
                imageGroups.push(entry.files);
            }
            delete entry.files;
        }
        return { messages: result, imageGroups: imageGroups };
    }

    function buildBody(model, built, temperature, tools) {
        const options = Config.options?.ai?.ollama ?? {};
        const body = {
            "model": model.model,
            "messages": built.messages,
            "stream": true,
            "options": { "temperature": temperature },
        };
        if ((options.contextLength ?? 0) > 0) body.options.num_ctx = options.contextLength;
        if ((options.keepAlive ?? "").length > 0) {
            // A bare number is seconds; Ollama only takes it as a number, not as a string
            body.keep_alive = /^-?\d+$/.test(options.keepAlive) ? parseInt(options.keepAlive) : options.keepAlive;
        }
        const think = options.think ?? "";
        if (think.length > 0 && root.hasCapability(model, "thinking")) body.think = think === "off" ? false : think;
        if (tools.length > 0 && root.hasCapability(model, "tools")) body.tools = tools;
        return model.extraParams ? Object.assign(body, model.extraParams) : body;
    }

    function buildRequestData(model: AiModel, messages, systemPrompt: string, temperature: real, tools: list<var>, filePath: string) {
        return root.buildBody(model, root.buildMessages(messages, systemPrompt, filePath), temperature, tools);
    }

    function noticeLine(text) {
        return root.quote(JSON.stringify({ qs_notice: text }));
    }

    function buildRequestScript(model: AiModel, messages, systemPrompt: string, toolNames: var, filePath: string, temperature: real, tools: list<var>): string {
        const built = root.buildMessages(messages, systemPrompt, filePath);
        const json = JSON.stringify(root.buildBody(model, built, temperature, tools ?? []));

        let script = "";
        // Prints the images among the given files as a JSON array of base64 strings
        script += 'qs_images() {\n'
            + '    local sep="" f\n'
            + '    printf "["\n'
            + '    for f in "$@"; do\n'
            + '        [ -r "$f" ] || continue\n'
            + '        case "$(file -b --mime-type -- "$f" 2>/dev/null)" in\n'
            + `            ${root.imageMimePattern}) printf '%s"' "$sep"; base64 -w0 -- "$f"; printf '"'; sep="," ;;\n`
            + '        esac\n'
            + '    done\n'
            + '    printf "]"\n'
            + '}\n';

        // Notices shown above the reply
        if ((tools ?? []).length > 0 && !root.hasCapability(model, "tools"))
            script += `printf '%s\\n' ${root.noticeLine(`${model.name} doesn't support tools, so it runs without them.`)}\n`;
        if (filePath && filePath.length > 0) {
            const fileName = filePath.split("/").pop();
            script += `case "$(file -b --mime-type -- ${root.quote(filePath)} 2>/dev/null)" in ${root.imageMimePattern}) ;; *) printf '%s\\n' ${root.noticeLine(`${fileName} wasn't sent: Ollama models only take PNG, JPEG, WebP, GIF and BMP images.`)} ;; esac\n`;
            if (!root.hasCapability(model, "vision"))
                script += `printf '%s\\n' ${root.noticeLine(`${model.name} can't see images.`)}\n`;
        }

        // Body on stdin, images spliced in where the placeholders are
        const parts = json.split(new RegExp(`"${root.imagePlaceholderPrefix}(\\d+)${root.imagePlaceholderSuffix}"`));
        script += "{\n";
        for (let i = 0; i < parts.length; i++) {
            if (i % 2 === 0) script += `    printf '%s' ${root.quote(parts[i])}\n`;
            else script += `    qs_images ${built.imageGroups[parseInt(parts[i])].map(file => root.quote(file)).join(" ")}\n`;
        }
        script += `} | curl --no-buffer -sS ${root.quote(root.buildEndpoint(model))} -H 'Content-Type: application/json' --data-binary @- 2>&1\n`;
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

    function parseResponseLine(line, message) {
        let data;
        try {
            data = JSON.parse(line);
        } catch (e) {
            // curl errors (stderr is merged into stdout)
            root.closeThink(message);
            let error = line.trim();
            if (/Failed to connect|Could not resolve/.test(error)) error += "\n\nIs Ollama running?";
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

        const result = {};
        const chunk = data.message ?? {};
        if (chunk.thinking && chunk.thinking.length > 0) {
            root.openThink(message);
            root.append(message, chunk.thinking);
            root.sawOutput = true;
        }
        if (chunk.content && chunk.content.length > 0) {
            root.closeThink(message);
            root.append(message, chunk.content);
            root.sawOutput = true;
        }
        if (chunk.tool_calls && chunk.tool_calls.length > 0) {
            // The shell handles one function call per turn
            const call = chunk.tool_calls[0]["function"] ?? {};
            const args = typeof call.arguments === "string" ? JSON.parse(call.arguments || "{}") : (call.arguments ?? {});
            root.closeThink(message);
            root.append(message, `\n\n[[ Function: ${call.name}(${JSON.stringify(args, null, 2)}) ]]\n`);
            message.functionName = call.name;
            result.functionCall = { name: call.name, args: args };
            root.sawOutput = true;
        }

        if (data.done) {
            root.sawDone = true;
            root.closeThink(message);
            if (data.done_reason === "length")
                root.append(message, "\n\n*The reply hit the length limit and was cut off.*");
            const input = data.prompt_eval_count ?? 0;
            const output = data.eval_count ?? 0;
            result.finished = true;
            result.tokenUsage = { input: input, output: output, total: input + output };
        }
        return result;
    }

    function onRequestFinished(message) {
        root.closeThink(message);
        if (!root.sawDone && !root.sawOutput)
            root.append(message, "\n\n**Error**: Ollama ended the request without a reply");
        return {};
    }
}
