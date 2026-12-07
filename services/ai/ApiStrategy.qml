import QtQuick

QtObject {
    function buildEndpoint(model: AiModel): string { throw new Error("Not implemented") }
    function buildRequestData(model: AiModel, messages, systemPrompt: string, temperature: real, tools: list<var>, filePath: string) { throw new Error("Not implemented") }
    function buildAuthorizationHeader(apiKeyEnvVarName: string): string { throw new Error("Not implemented") }
    function parseResponseLine(line: string, message: AiMessageData) { throw new Error("Not implemented") }
    function onRequestFinished(message: AiMessageData): var { return {} } // Default: no special handling
    function reset() { } // Reset any internal state if needed
    function buildScriptFileSetup(filePath) { return "" } // Default: no setup
    function finalizeScriptContent(scriptContent: string): string { return scriptContent } // Optionally modify/finalize script
    // Non-empty result replaces the curl request in the script (for backends that aren't HTTP APIs, e.g. a CLI).
    // toolNames: the tool toggles that are on for this model (Ai.activeTools); tools: the request's tool definitions
    function buildRequestScript(model: AiModel, messages, systemPrompt: string, toolNames: var, filePath: string, temperature: real, tools: list<var>): string { return "" }
    // Non-empty: written to the request process's stdin, which is then kept open (see Ai.answerCliPermission)
    function requestStdin(): string { return "" }
}
