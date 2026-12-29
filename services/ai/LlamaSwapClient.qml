import QtQuick
import Quickshell
import qs.modules.common

/**
 * Small llama-swap HTTP client for model discovery. The host is `ai.llamaSwap.host`, else
 * $LLAMA_SWAP_HOST, else http://localhost:8080 (llama-swap's default listen port).
 */
QtObject {
    id: root

    readonly property string host: normalizeHost((Config.options?.ai?.llamaSwap?.host ?? "") || (Quickshell.env("LLAMA_SWAP_HOST") ?? ""))
    readonly property string chatEndpoint: `${root.host}/v1/chat/completions`

    function normalizeHost(value) {
        let text = String(value ?? "").trim();
        if (text.length === 0) return "http://localhost:8080";
        const hadScheme = /^https?:\/\//.test(text);
        if (!hadScheme) text = "http://" + text;
        const match = text.match(/^(https?:\/\/)([^\/]*)(.*)$/);
        let hostPort = match[2];
        if (hostPort.length === 0 || hostPort.startsWith(":")) hostPort = "localhost" + hostPort;
        // llama-swap listens on all interfaces with 0.0.0.0, but can't be reached at that address
        hostPort = hostPort.replace(/^0\.0\.0\.0/, "127.0.0.1").replace(/^\[::\]/, "[::1]");
        if (!hadScheme && !/:\d+$/.test(hostPort)) hostPort += ":8080";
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

    /**
     * Only text chat models are listed for now: entries whose modality ends in image output
     * (image generation models) are skipped until the chat grows that. Entries without a
     * modality report are assumed to be chat models.
     */
    function isTextModel(entry) {
        const modality = String(entry.architecture?.modality ?? "");
        if (modality.length === 0) return true;
        const output = modality.split("->")[1] ?? "";
        return output.split("+").map(part => part.trim()).includes("text");
    }

    /**
     * callback(models) with [{ id, name, contextLength, modality }], or callback(null) if
     * llama-swap can't be reached.
     */
    function fetchModels(callback) {
        root.request("GET", "/v1/models", null, models => {
            if (models === null || !Array.isArray(models.data)) {
                callback(null);
                return;
            }
            const list = models.data
                .filter(entry => entry.id && root.isTextModel(entry))
                .map(entry => ({
                    id: entry.id,
                    name: String(entry.name ?? "").trim() || String(entry.id),
                    contextLength: Number(entry.context_length ?? entry.meta?.n_ctx ?? entry.meta?.llamaswap?.n_ctx ?? 0),
                    modality: String(entry.architecture?.modality ?? "").trim(),
                }));
            callback(list);
        });
    }
}