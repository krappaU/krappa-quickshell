import qs.services
import qs.modules.common
import qs.modules.common.functions
import Qt5Compat.GraphicalEffects
import QtQuick
import Quickshell
import Quickshell.Widgets
import Quickshell.Services.Notifications

MaterialShape { // App icon
    id: root
    property var appIcon: ""
    property var appName: "" // For a fallback icon: the app's desktop entry's
    property var summary: ""
    property var urgency: NotificationUrgency.Normal
    property bool isUrgent: urgency === NotificationUrgency.Critical
    property var image: ""
    property bool imageFailed: false // The image is gone (e.g. its notification closed): show the app icon
    onImageChanged: imageFailed = false
    // An image given as an icon name comes as image://icon/NAME, which draws a placeholder pattern when the
    // icon theme lacks NAME instead of failing: check it exists
    readonly property bool imageExists: !String(root.image).startsWith("image://icon/")
        || Quickshell.iconPath(decodeURIComponent(String(root.image).slice("image://icon/".length).split("?")[0]), true) !== ""
    readonly property bool showImage: root.image != "" && !root.imageFailed && root.imageExists
    // An app icon can be a theme icon name, a file path or a URL (e.g. the Claude desktop app sends a file
    // URL); a name the icon theme lacks falls back to the app's desktop entry icon. "" = none: a symbol is shown.
    readonly property string appIconSource: root.resolveIcon(root.appIcon) || root.resolveIcon(root.appName ? AppSearch.guessIcon(root.appName) : "")

    function resolveIcon(icon) {
        const value = String(icon ?? "");
        if (value.length === 0 || value === "undefined" || value === "image-missing") return "";
        if (value.startsWith("/")) return `file://${value}`;
        if (/^(file|image|qrc|https?):/.test(value)) return value;
        return Quickshell.iconPath(value, true);
    }
    property real materialIconScale: 0.57
    property real appIconScale: 0.8
    property real smallAppIconScale: 0.49
    property real materialIconSize: implicitSize * materialIconScale
    property real appIconSize: implicitSize * appIconScale
    property real smallAppIconSize: implicitSize * smallAppIconScale

    implicitSize: 38 * scale
    property list<var> urgentShapes: [
        MaterialShape.Shape.VerySunny,
        MaterialShape.Shape.SoftBurst,
    ]
    shape: isUrgent ? urgentShapes[Math.floor(Math.random() * urgentShapes.length)] : MaterialShape.Shape.Circle

    color: isUrgent ? Appearance.colors.colPrimaryContainer : Appearance.colors.colSecondaryContainer
    Loader {
        id: materialSymbolLoader
        active: root.appIconSource == "" && !root.showImage
        anchors.fill: parent
        sourceComponent: MaterialSymbol {
            text: {
                const defaultIcon = NotificationUtils.findSuitableMaterialSymbol("")
                const guessedIcon = NotificationUtils.findSuitableMaterialSymbol(root.summary)
                return (root.urgency == NotificationUrgency.Critical && guessedIcon === defaultIcon) ?
                    "priority_high" : guessedIcon
            }
            anchors.fill: parent
            color: isUrgent ? Appearance.colors.colOnPrimaryContainer : Appearance.colors.colOnSecondaryContainer
            iconSize: root.materialIconSize
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
        }
    }
    Loader {
        id: appIconLoader
        active: !root.showImage && root.appIconSource != ""
        anchors.centerIn: parent
        sourceComponent: IconImage {
            id: appIconImage
            implicitSize: root.appIconSize
            asynchronous: true
            source: root.appIconSource
        }
    }
    Loader {
        id: notifImageLoader
        active: root.showImage
        anchors.fill: parent
        sourceComponent: Item {
            anchors.fill: parent
            Image {
                id: notifImage
                anchors.fill: parent
                readonly property int size: parent.width

                source: root.image
                fillMode: Image.PreserveAspectCrop
                cache: false
                antialiasing: true
                asynchronous: true
                onStatusChanged: if (status === Image.Error) root.imageFailed = true

                width: size
                height: size
                sourceSize.width: size
                sourceSize.height: size

                layer.enabled: true
                layer.effect: OpacityMask {
                    maskSource: Rectangle {
                        width: notifImage.size
                        height: notifImage.size
                        radius: Appearance.rounding.full
                    }
                }
            }
            Loader {
                id: notifImageAppIconLoader
                active: root.appIconSource != ""
                anchors.bottom: parent.bottom
                anchors.right: parent.right
                sourceComponent: IconImage {
                    implicitSize: root.smallAppIconSize
                    asynchronous: true
                    source: root.appIconSource
                }
            }
        }
    }
}