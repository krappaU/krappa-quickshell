import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets

ContentPage {
    forceWidth: true

    ContentSection {
        icon: "neurology"
        title: Translation.tr("AI")

        MaterialTextArea {
            Layout.fillWidth: true
            placeholderText: Translation.tr("System prompt")
            text: Config.options.ai.systemPrompt
            wrapMode: TextEdit.Wrap
            onTextChanged: {
                Qt.callLater(() => {
                    Config.options.ai.systemPrompt = text;
                });
            }
        }

        ConfigSwitch {
            buttonIcon: "terminal"
            text: Translation.tr("Claude Code CLI models")
            checked: Config.options.ai.claudeCli.enable
            onCheckedChanged: {
                Config.options.ai.claudeCli.enable = checked;
            }
            StyledToolTip {
                text: Translation.tr("Adds Claude models that run through the local `claude` CLI with its own login,\nso a Claude subscription works without an API key.")
            }
        }

        ContentSubsection {
            title: Translation.tr("Claude CLI effort")
            tooltip: Translation.tr("How much the Claude CLI models think. Also settable with /effort in the sidebar.")
            ConfigSelectionArray {
                currentValue: Config.options.ai.claudeCli.effort
                onSelected: newValue => {
                    Config.options.ai.claudeCli.effort = newValue;
                }
                options: [
                    { displayName: Translation.tr("Default"), icon: "auto_mode", value: "" },
                    { displayName: Translation.tr("Low"), icon: "signal_cellular_1_bar", value: "low" },
                    { displayName: Translation.tr("Medium"), icon: "signal_cellular_2_bar", value: "medium" },
                    { displayName: Translation.tr("High"), icon: "signal_cellular_3_bar", value: "high" },
                    { displayName: Translation.tr("Extra high"), icon: "signal_cellular_4_bar", value: "xhigh" },
                    { displayName: Translation.tr("Max"), icon: "bolt", value: "max" }
                ]
            }
        }

        ContentSubsection {
            title: Translation.tr("Tools")
            tooltip: Translation.tr("Also switchable from the sidebar's input box, or with /tool")

            ConfigSwitch {
                buttonIcon: "terminal"
                text: Translation.tr("Functions: shell config and commands")
                checked: Config.options.ai.tools.includes("functions")
                onCheckedChanged: {
                    const others = Config.options.ai.tools.filter(name => name !== "functions");
                    if (checked !== Config.options.ai.tools.includes("functions")) Config.options.ai.tools = checked ? [...others, "functions"] : others;
                }
                StyledToolTip {
                    text: Translation.tr("Lets models read and change the shell config, and run commands (each command asks first)")
                }
            }

            ConfigSwitch {
                buttonIcon: "travel_explore"
                text: Translation.tr("Web search")
                checked: Config.options.ai.tools.includes("search")
                onCheckedChanged: {
                    const others = Config.options.ai.tools.filter(name => name !== "search");
                    if (checked !== Config.options.ai.tools.includes("search")) Config.options.ai.tools = checked ? [...others, "search"] : others;
                }
                StyledToolTip {
                    text: Translation.tr("Gemini uses Google Search and Claude CLI models their own web search.\nOllama, llama-swap and Mistral models search through SearXNG (below).")
                }
            }

            MaterialTextArea {
                Layout.fillWidth: true
                placeholderText: Translation.tr("SearXNG address for web search, e.g. http://127.0.0.1:8081")
                text: Config.options.ai.webSearch.searxngUrl
                wrapMode: TextEdit.NoWrap
                onTextChanged: {
                    Config.options.ai.webSearch.searxngUrl = text.trim();
                }
            }
        }

        ContentSubsection {
            title: Translation.tr("llama-swap")
            tooltip: Translation.tr("Text chat models are listed from the llama-swap server, refreshed each time the sidebar opens or with /refresh. Image generation models aren't listed yet.")

            ConfigSwitch {
                buttonIcon: "power_settings_new"
                text: Translation.tr("Enable llama-swap models")
                checked: Config.options.ai.llamaSwap.enable
                onCheckedChanged: {
                    Config.options.ai.llamaSwap.enable = checked;
                }
                StyledToolTip {
                    text: Translation.tr("When off, the server isn't contacted and its models are removed from the list")
                }
            }

            MaterialTextArea {
                Layout.fillWidth: true
                placeholderText: Translation.tr("llama-swap address (empty: $LLAMA_SWAP_HOST, else localhost:8080)")
                text: Config.options.ai.llamaSwap.host
                wrapMode: TextEdit.NoWrap
                onTextChanged: {
                    Config.options.ai.llamaSwap.host = text.trim();
                }
            }
        }

        ContentSubsection {
            title: Translation.tr("Ollama")
            tooltip: Translation.tr("Local models are listed from the Ollama server, refreshed each time the sidebar opens or with /refresh")

            ConfigSwitch {
                buttonIcon: "power_settings_new"
                text: Translation.tr("Enable Ollama models")
                checked: Config.options.ai.ollama.enable
                onCheckedChanged: {
                    Config.options.ai.ollama.enable = checked;
                }
                StyledToolTip {
                    text: Translation.tr("When off, the server isn't contacted and its models are removed from the list")
                }
            }

            MaterialTextArea {
                Layout.fillWidth: true
                placeholderText: Translation.tr("Ollama address (empty: $OLLAMA_HOST, else localhost:11434)")
                text: Config.options.ai.ollama.host
                wrapMode: TextEdit.NoWrap
                onTextChanged: {
                    Config.options.ai.ollama.host = text.trim();
                }
            }

            ConfigSpinBox {
                icon: "width_full"
                text: Translation.tr("Context length (tokens, 0 = Ollama's default)")
                value: Config.options.ai.ollama.contextLength
                from: 0
                to: 1048576
                stepSize: 4096
                onValueChanged: {
                    Config.options.ai.ollama.contextLength = value;
                }
                StyledToolTip {
                    text: Translation.tr("More context remembers longer chats but needs more VRAM.\nThe model reloads when this changes.")
                }
            }

            MaterialTextArea {
                Layout.fillWidth: true
                placeholderText: Translation.tr("Keep loaded for (e.g. 10m, 1h, -1 = forever; empty = Ollama's default)")
                text: Config.options.ai.ollama.keepAlive
                wrapMode: TextEdit.NoWrap
                onTextChanged: {
                    Config.options.ai.ollama.keepAlive = text.trim();
                }
            }

            ConfigSelectionArray {
                currentValue: Config.options.ai.ollama.think
                onSelected: newValue => {
                    Config.options.ai.ollama.think = newValue;
                }
                options: [
                    { displayName: Translation.tr("Model default"), icon: "auto_mode", value: "" },
                    { displayName: Translation.tr("No thinking"), icon: "block", value: "off" },
                    { displayName: Translation.tr("Low"), icon: "signal_cellular_1_bar", value: "low" },
                    { displayName: Translation.tr("Medium"), icon: "signal_cellular_2_bar", value: "medium" },
                    { displayName: Translation.tr("High"), icon: "signal_cellular_4_bar", value: "high" }
                ]
            }
        }
    }

    ContentSection {
        icon: "music_cast"
        title: Translation.tr("Music Recognition")

        ConfigSpinBox {
            icon: "timer_off"
            text: Translation.tr("Total duration timeout (s)")
            value: Config.options.musicRecognition.timeout
            from: 10
            to: 100
            stepSize: 2
            onValueChanged: {
                Config.options.musicRecognition.timeout = value;
            }
        }
        ConfigSpinBox {
            icon: "av_timer"
            text: Translation.tr("Polling interval (s)")
            value: Config.options.musicRecognition.interval
            from: 2
            to: 10
            stepSize: 1
            onValueChanged: {
                Config.options.musicRecognition.interval = value;
            }
        }
    }

    ContentSection {
        icon: "cell_tower"
        title: Translation.tr("Networking")

        MaterialTextArea {
            Layout.fillWidth: true
            placeholderText: Translation.tr("User agent (for services that require it)")
            text: Config.options.networking.userAgent
            wrapMode: TextEdit.Wrap
            onTextChanged: {
                Config.options.networking.userAgent = text;
            }
        }
    }

    ContentSection {
        icon: "memory"
        title: Translation.tr("Resources")

        ConfigSpinBox {
            icon: "av_timer"
            text: Translation.tr("Polling interval (ms)")
            value: Config.options.resources.updateInterval
            from: 100
            to: 10000
            stepSize: 100
            onValueChanged: {
                Config.options.resources.updateInterval = value;
            }
        }
        
    }

    ContentSection {
        icon: "file_open"
        title: Translation.tr("Save paths")

        MaterialTextArea {
            Layout.fillWidth: true
            placeholderText: Translation.tr("Video Recording Path")
            text: Config.options.screenRecord.savePath
            wrapMode: TextEdit.Wrap
            onTextChanged: {
                Config.options.screenRecord.savePath = text;
            }
        }
        
        MaterialTextArea {
            Layout.fillWidth: true
            placeholderText: Translation.tr("Screenshot Path (leave empty to just copy)")
            text: Config.options.screenSnip.savePath
            wrapMode: TextEdit.Wrap
            onTextChanged: {
                Config.options.screenSnip.savePath = text;
            }
        }
    }

    ContentSection {
        icon: "search"
        title: Translation.tr("Search")

        ConfigSwitch {
            text: Translation.tr("Use Levenshtein distance-based algorithm instead of fuzzy")
            checked: Config.options.search.sloppy
            onCheckedChanged: {
                Config.options.search.sloppy = checked;
            }
            StyledToolTip {
                text: Translation.tr("Could be better if you make a ton of typos,\nbut results can be weird and might not work with acronyms\n(e.g. \"GIMP\" might not give you the paint program)")
            }
        }

        ContentSubsection {
            title: Translation.tr("Prefixes")
            ConfigRow {
                uniform: true
                MaterialTextArea {
                    Layout.fillWidth: true
                    placeholderText: Translation.tr("Action")
                    text: Config.options.search.prefix.action
                    wrapMode: TextEdit.Wrap
                    onTextChanged: {
                        Config.options.search.prefix.action = text;
                    }
                }
                MaterialTextArea {
                    Layout.fillWidth: true
                    placeholderText: Translation.tr("Clipboard")
                    text: Config.options.search.prefix.clipboard
                    wrapMode: TextEdit.Wrap
                    onTextChanged: {
                        Config.options.search.prefix.clipboard = text;
                    }
                }
                MaterialTextArea {
                    Layout.fillWidth: true
                    placeholderText: Translation.tr("Emojis")
                    text: Config.options.search.prefix.emojis
                    wrapMode: TextEdit.Wrap
                    onTextChanged: {
                        Config.options.search.prefix.emojis = text;
                    }
                }
            }

            ConfigRow {
                uniform: true
                MaterialTextArea {
                    Layout.fillWidth: true
                    placeholderText: Translation.tr("Math")
                    text: Config.options.search.prefix.math
                    wrapMode: TextEdit.Wrap
                    onTextChanged: {
                        Config.options.search.prefix.math = text;
                    }
                }
                MaterialTextArea {
                    Layout.fillWidth: true
                    placeholderText: Translation.tr("Shell command")
                    text: Config.options.search.prefix.shellCommand
                    wrapMode: TextEdit.Wrap
                    onTextChanged: {
                        Config.options.search.prefix.shellCommand = text;
                    }
                }
                MaterialTextArea {
                    Layout.fillWidth: true
                    placeholderText: Translation.tr("Web search")
                    text: Config.options.search.prefix.webSearch
                    wrapMode: TextEdit.Wrap
                    onTextChanged: {
                        Config.options.search.prefix.webSearch = text;
                    }
                }
            }
        }
        ContentSubsection {
            title: Translation.tr("Web search")
            MaterialTextArea {
                Layout.fillWidth: true
                placeholderText: Translation.tr("Base URL")
                text: Config.options.search.engineBaseUrl
                wrapMode: TextEdit.Wrap
                onTextChanged: {
                    Config.options.search.engineBaseUrl = text;
                }
            }
        }
    }

    ContentSection {
        icon: "weather_mix"
        title: Translation.tr("Weather")
        ConfigRow {
            ConfigSwitch {
                buttonIcon: "assistant_navigation"
                text: Translation.tr("Enable GPS based location")
                checked: Config.options.bar.weather.enableGPS
                onCheckedChanged: {
                    Config.options.bar.weather.enableGPS = checked;
                }
            }
            ConfigSwitch {
                buttonIcon: "thermometer"
                text: Translation.tr("Fahrenheit unit")
                checked: Config.options.bar.weather.useUSCS
                onCheckedChanged: {
                    Config.options.bar.weather.useUSCS = checked;
                }
                StyledToolTip {
                    text: Translation.tr("It may take a few seconds to update")
                }
            }
        }
        
        MaterialTextArea {
            Layout.fillWidth: true
            placeholderText: Translation.tr("City name")
            text: Config.options.bar.weather.city
            wrapMode: TextEdit.Wrap
            onTextChanged: {
                Config.options.bar.weather.city = text;
            }
        }
        ConfigSpinBox {
            icon: "av_timer"
            text: Translation.tr("Polling interval (m)")
            value: Config.options.bar.weather.fetchInterval
            from: 5
            to: 50
            stepSize: 5
            onValueChanged: {
                Config.options.bar.weather.fetchInterval = value;
            }
        }
    }
}
