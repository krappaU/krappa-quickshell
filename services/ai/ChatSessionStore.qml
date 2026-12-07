import QtQuick
import Quickshell
import Quickshell.Io
import qs.modules.common

/**
 * Disk storage for AI chat sessions: one JSON file per session in Directories.aiSessions,
 *   { "version": 1, "id", "title", "titleSource": "auto" | "user", "created", "updated" (ms),
 *     "model", "messages": [...] }
 * `sessions` holds every session's metadata, newest first. It's read from the files at startup
 * (no index file to get out of sync) and kept up to date by write(), rename() and remove().
 */
Scope {
    id: root

    property string directory: Directories.aiSessions
    property string legacyChatsDirectory: Directories.aiChats
    property var sessions: [] // [{ id, title, titleSource, created, updated, model, messageCount }]
    property bool loaded: false

    signal scanned()
    signal imported(int count)

    Component.onCompleted: root.scan()

    function sessionPath(id) {
        return `${root.directory}/${id}.json`;
    }

    function metadataOf(session) {
        return {
            id: session.id,
            title: session.title ?? "",
            titleSource: session.titleSource ?? "auto",
            created: session.created ?? 0,
            updated: session.updated ?? 0,
            model: session.model ?? "",
            messageCount: (session.messages ?? []).length,
        };
    }

    function upsertMetadata(metadata) {
        const others = root.sessions.filter(session => session.id !== metadata.id);
        root.sessions = [metadata, ...others].sort((a, b) => b.updated - a.updated);
    }

    // ------------------------------------------------------------------ scan
    function scan() {
        if (scanProcess.running) return;
        scanProcess.found = [];
        scanProcess.running = true;
    }

    Process {
        id: scanProcess
        property var found: []
        command: ["bash", "-c", 'mkdir -p "$1" && cd "$1" || exit 0; for f in *.json; do [ -e "$f" ] || continue; jq -c "{id, title, titleSource, created, updated, model, messageCount: ((.messages // []) | length)}" "$f" 2>/dev/null; done', "scan-sessions", root.directory]
        stdout: SplitParser {
            onRead: line => {
                try {
                    const metadata = JSON.parse(line);
                    if (metadata?.id) scanProcess.found.push(metadata);
                } catch (e) {}
            }
        }
        onExited: {
            root.sessions = scanProcess.found.sort((a, b) => (b.updated ?? 0) - (a.updated ?? 0));
            root.loaded = true;
            root.scanned();
            if (!root.legacyImportChecked) root.importLegacyChats();
        }
    }

    // ------------------------------------------------------------------ write
    // Writes are queued and coalesced per file (the latest content wins), and replace files atomically.
    property var writeQueue: []

    function write(session) {
        const text = JSON.stringify(Object.assign({ version: 1 }, session));
        root.writeQueue = [...root.writeQueue.filter(item => item.path !== root.sessionPath(session.id)), {
            path: root.sessionPath(session.id),
            text: text,
        }];
        root.upsertMetadata(root.metadataOf(session));
        root.startNextWrite();
    }

    function startNextWrite() {
        if (writeProcess.running || root.writeQueue.length === 0) return;
        const [next, ...rest] = root.writeQueue;
        root.writeQueue = rest;
        writeProcess.text = next.text;
        writeProcess.command = ["bash", "-c", 'mkdir -p "$(dirname "$1")" && cat > "$1.tmp" && mv -f "$1.tmp" "$1"', "write-session", next.path];
        writeProcess.stdinEnabled = true;
        writeProcess.running = true;
    }

    Process {
        id: writeProcess
        property string text: ""
        onRunningChanged: {
            if (running) {
                writeProcess.write(writeProcess.text);
                writeProcess.stdinEnabled = false; // Closes stdin
            }
        }
        onExited: (exitCode, exitStatus) => {
            if (exitCode !== 0) console.error("[ChatSessionStore] Could not write a session file");
            Qt.callLater(root.startNextWrite);
        }
    }

    // ------------------------------------------------------------------ read
    // callback(session) with the parsed file, or callback(null)
    property var readQueue: []

    function read(id, callback) {
        // A pending write has newer content than the file
        const pending = root.writeQueue.find(item => item.path === root.sessionPath(id));
        if (pending) {
            callback(JSON.parse(pending.text));
            return;
        }
        root.readQueue = [...root.readQueue, { id: id, callback: callback }];
        root.startNextRead();
    }

    function startNextRead() {
        if (readProcess.running || root.readQueue.length === 0) return;
        const [next, ...rest] = root.readQueue;
        root.readQueue = rest;
        readProcess.callback = next.callback;
        readProcess.command = ["cat", root.sessionPath(next.id)];
        readProcess.running = true;
    }

    Process {
        id: readProcess
        property var callback: null
        stdout: StdioCollector {
            id: readCollector
        }
        onExited: (exitCode, exitStatus) => {
            let session = null;
            if (exitCode === 0) {
                try { session = JSON.parse(readCollector.text); } catch (e) {}
            }
            const callback = readProcess.callback;
            readProcess.callback = null;
            if (callback) callback(session);
            Qt.callLater(root.startNextRead);
        }
    }

    // ------------------------------------------------------------------ edit
    function rename(id, title) {
        const metadata = root.sessions.find(session => session.id === id);
        if (!metadata) return;
        root.read(id, session => {
            if (!session) return;
            session.title = title;
            session.titleSource = "user";
            root.write(session); // Keeps `updated`, so renaming doesn't reorder the list
        });
    }

    function remove(id) {
        root.writeQueue = root.writeQueue.filter(item => item.path !== root.sessionPath(id));
        root.sessions = root.sessions.filter(session => session.id !== id);
        Quickshell.execDetached(["rm", "-f", root.sessionPath(id)]);
    }

    // ---------------------------------------------------------- legacy import
    // Chats saved before sessions existed (/save files and the auto-saved lastSession) are imported
    // once, as sessions. The originals stay, and /load still opens them.
    property bool legacyImportChecked: false
    property var importFound: []

    function importLegacyChats() {
        root.legacyImportChecked = true;
        root.importFound = [];
        importProcess.running = true;
    }

    Process {
        id: importProcess
        command: ["bash", "-c", '[ -e "$1/.imported-chats" ] && exit 0; mkdir -p "$1"; touch "$1/.imported-chats"; cd "$2" 2>/dev/null || exit 0; for f in *.json; do [ -e "$f" ] || continue; jq -c --arg name "${f%.json}" --argjson mtime "$(stat -c %Y "$f")" "{name: \\$name, mtime: \\$mtime, messages: .}" "$f" 2>/dev/null; done', "import-chats", root.directory, root.legacyChatsDirectory]
        stdout: SplitParser {
            onRead: line => {
                try {
                    const chat = JSON.parse(line);
                    if (Array.isArray(chat.messages) && chat.messages.length > 0) root.importFound.push(chat);
                } catch (e) {}
            }
        }
        onExited: {
            let count = 0;
            for (const chat of root.importFound) {
                const time = chat.mtime * 1000;
                const firstUserMessage = chat.messages.find(message => message.role === "user")?.rawContent ?? "";
                root.write({
                    id: `${Math.floor(time).toString(36)}-${chat.name.replace(/[^A-Za-z0-9_-]/g, "_")}`,
                    title: chat.name === "lastSession" ? (root.titleFor(firstUserMessage) || chat.name) : chat.name,
                    titleSource: chat.name === "lastSession" ? "auto" : "user",
                    created: time,
                    updated: time,
                    model: [...chat.messages].reverse().find(message => message.role === "assistant")?.model ?? "",
                    messages: chat.messages.filter(message => message.role !== "interface"),
                });
                count++;
            }
            root.importFound = [];
            if (count > 0) root.imported(count);
        }
    }

    // A title from the first user message: one line, cut at a word near 60 characters
    function titleFor(text) {
        let title = String(text ?? "").replace(/<think>[\s\S]*?<\/think>/g, "").replace(/[#*_`>\[\]]/g, "").replace(/\s+/g, " ").trim();
        if (title.length > 60) {
            const cut = title.slice(0, 60);
            const space = cut.lastIndexOf(" ");
            title = (space > 30 ? cut.slice(0, space) : cut).trim() + "…";
        }
        return title;
    }
}
