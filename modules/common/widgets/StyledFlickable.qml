import QtQuick
import QtQuick.Controls
import qs.modules.common

Flickable {
    id: root
    maximumFlickVelocity: 3500
    boundsBehavior: Flickable.DragOverBounds

    property real touchpadScrollFactor: Config?.options.interactions.scrolling.touchpadScrollFactor ?? 100
    property real mouseScrollFactor: Config?.options.interactions.scrolling.mouseScrollFactor ?? 50
    property real mouseScrollDeltaThreshold: Config?.options.interactions.scrolling.mouseScrollDeltaThreshold ?? 120
    // Accumulated scroll destination so wheel deltas stack while animating
    property real scrollTargetY: 0
    readonly property bool smoothScrolling: scrollAnim.running
    // Emitted after a wheel event has moved the view (any path), to tell user scrolling from layout changes
    signal userScrolled()

    ScrollBar.vertical: StyledScrollBar {}

    // Scroll range, including the margins and origin shift a ListView has with variable-height delegates
    function minContentY() {
        return root.originY - root.topMargin;
    }
    function maxContentY() {
        return Math.max(root.minContentY(), root.originY + root.contentHeight + root.bottomMargin - root.height);
    }
    function clampContentY(y) {
        return Math.max(root.minContentY(), Math.min(y, root.maxContentY()));
    }

    // Animated scrolling for wheel steps and keys. Only these are animated: animating every contentY
    // change (a Behavior) also caught drags, flicks and positionViewAt*() and made them fight the animation.
    function smoothScrollTo(y) {
        const target = root.clampContentY(y);
        scrollAnim.stop();
        root.scrollTargetY = target;
        scrollAnim.from = root.contentY;
        scrollAnim.to = target;
        scrollAnim.start();
    }
    function smoothScrollBy(dy) {
        root.smoothScrollTo((scrollAnim.running ? root.scrollTargetY : root.contentY) + dy);
    }

    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.NoButton
        onWheel: function(wheelEvent) {
            Qt.callLater(root.userScrolled);
            // The angleDelta.y of a touchpad is usually small and continuous,
            // while that of a mouse wheel is typically in multiples of ±120.
            const angle = wheelEvent.angleDelta.y;
            const steps = angle / root.mouseScrollDeltaThreshold;
            if (Math.abs(angle) >= root.mouseScrollDeltaThreshold) {
                root.smoothScrollBy(-steps * root.mouseScrollFactor);
            } else if (Config?.options.interactions.scrolling.fasterTouchpadScroll) {
                // Touchpad events come continuously: follow them directly, animating them only adds lag
                scrollAnim.stop();
                root.contentY = root.clampContentY(root.contentY - steps * root.touchpadScrollFactor);
            } else {
                wheelEvent.accepted = false; // Flickable's own touchpad scrolling (1:1, kinetic)
                return;
            }
            wheelEvent.accepted = true;
        }
    }

    NumberAnimation {
        id: scrollAnim
        target: root
        property: "contentY"
        duration: Appearance.animation.scroll.duration
        easing.type: Appearance.animation.scroll.type
        easing.bezierCurve: Appearance.animation.scroll.bezierCurve
    }

    // The user grabbing the view takes over from a running scroll animation
    onMovementStarted: scrollAnim.stop()

    // Keep target synced when not animating (e.g., drag/flick or programmatic changes)
    onContentYChanged: {
        if (!scrollAnim.running) {
            root.scrollTargetY = root.contentY;
        }
    }

}
