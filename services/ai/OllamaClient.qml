import QtQuick
import Quickshell
import qs.modules.common

/**
 * Small Ollama HTTP client for model discovery and status. The host is `ai.ollama.host`, else
 * $OLLAMA_HOST (same forms Ollama accepts: "host", "host:port", "http://host:port"), else
 * http://localhost:11434.
 */
QtObject {
    id: root

    readonly property string host: normalizeHost((Config.options?.ai?.ollama?.host ?? "") || (Quickshell.env("OLLAMA_HOST") ?? ""))
    readonly property string chatEndpoint: `${root.host}/api/chat`

    function normalizeHost(value) {
        let text = String(value ?? "").trim();
        if (text.length === 0) return "http://localhost:11434";
        const hadScheme = /^https?:\/\//.test(text);
        if (!hadScheme) text = "http://" + text;
        const match = text.match(/^(https?:\/\/)([^\/]*)(.*)$/);
        let hostPort = match[2];
        if (hostPort.length === 0 || hostPort.startsWith(":")) hostPort = "localhost" + hostPort;
        // Ollama listens on all interfaces with 0.0.0.0, but can't be reached at that address
        hostPort = hostPort.replace(/^0\.0\.0\.0/, "127.0.0.1").replace(/^\[::\]/, "[::1]");
        if (!hadScheme && !/:\d+$/.test(hostPort)) hostPort += ":11434";
        return match[1] + hostPort + match[3].replace(/\/+$/, "");
    }

    // callback(json) on success, callback(null) on any failure
    function request(method, path, body, callback) {
        const xhr = new XMLHttpRequest();
        xhr.onreadystatechange = () => {
            if (xhr.readyState !== XMLHttpRequest.DONE) return;
            let json = null;
            if (xhr.status === 200) {
                try { json = JSON.parse(xhr.responseText); } catch (e) {}
            }
            callback(json);
        };
        xhr.open(method, `${root.host}${path}`);
        if (body) {
            xhr.setRequestHeader("Content-Type", "application/json");
            xhr.send(JSON.stringify(body));
        } else {
            xhr.send();
        }
    }

    function describe(entry) {
        return {
            name: entry.name,
            capabilities: entry.capabilities,
            contextLength: entry.details?.context_length ?? 0,
            parameterSize: entry.details?.parameter_size ?? "",
            quantization: entry.details?.quantization_level ?? "",
            family: entry.details?.family ?? "",
        };
    }

    /**
     * callback(models) with [{ name, capabilities, contextLength, parameterSize, quantization, family }],
     * or callback(null) if Ollama can't be reached. Older Ollama versions don't list capabilities
     * in /api/tags, so those come from /api/show.
     */
    function fetchModels(callback) {
        root.request("GET", "/api/tags", null, tags => {
            if (!tags) {
                callback(null);
                return;
            }
            const models = (tags.models ?? []).map(entry => root.describe(entry));
            const missing = models.filter(model => !Array.isArray(model.capabilities));
            if (missing.length === 0) {
                callback(models);
                return;
            }
            let pending = missing.length;
            for (const model of missing) {
                root.request("POST", "/api/show", { model: model.name }, info => {
                    model.capabilities = info?.capabilities ?? ["completion"];
                    for (const [key, value] of Object.entries(info?.model_info ?? {})) {
                        if (key.endsWith(".context_length") && model.contextLength === 0) model.contextLength = value;
                    }
                    if (--pending === 0) callback(models);
                });
            }
        });
    }

    // callback(n): context length the loaded model was started with, or 0 if it isn't loaded
    function fetchLoadedContextLength(modelName, callback) {
        root.request("GET", "/api/ps", null, status => {
            const loaded = (status?.models ?? []).find(model => model.name === modelName || model.model === modelName);
            callback(loaded?.context_length ?? 0);
        });
    }
}
