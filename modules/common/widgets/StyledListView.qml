import qs.modules.common
import qs.modules.common.widgets
import QtQuick
import QtQuick.Controls

/**
 * A ListView with animations.
 */
ListView {
    id: root
    spacing: 5
    property real removeOvershoot: 20 // Account for gaps and bouncy animations
    property int dragIndex: -1
    property real dragDistance: 0
    property bool popin: true
    property bool animateAppearance: true
    property bool animateMovement: false
    // Accumulated scroll destination so wheel deltas stack while animating
    property real scrollTargetY: 0
    readonly property bool smoothScrolling: scrollAnim.running
    // Emitted after a wheel event has moved the view (any path), to tell user scrolling from layout changes
    signal userScrolled()

    property real touchpadScrollFactor: Config?.options.interactions.scrolling.touchpadScrollFactor ?? 100
    property real mouseScrollFactor: Config?.options.interactions.scrolling.mouseScrollFactor ?? 50
    property real mouseScrollDeltaThreshold: Config?.options.interactions.scrolling.mouseScrollDeltaThreshold ?? 120

    function resetDrag() {
        root.dragIndex = -1
        root.dragDistance = 0
    }

    maximumFlickVelocity: 3500
    boundsBehavior: Flickable.DragOverBounds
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
    function stopSmoothScroll() {
        scrollAnim.stop();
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

    add: Transition {
        animations: animateAppearance ? [
            Appearance?.animation.elementMove.numberAnimation.createObject(this, {
                properties: popin ? "opacity,scale" : "opacity",
                from: 0,
                to: 1,
            }),
        ] : []
    }

    addDisplaced: Transition {
        animations: animateAppearance ? [
            Appearance?.animation.elementMove.numberAnimation.createObject(this, {
                property: "y",
            }),
            Appearance?.animation.elementMove.numberAnimation.createObject(this, {
                properties: popin ? "opacity,scale" : "opacity",
                to: 1,
            }),
        ] : []
    }
    
    displaced: Transition {
        animations: root.animateMovement ? [
            Appearance?.animation.elementMove.numberAnimation.createObject(this, {
                property: "y",
            }),
            Appearance?.animation.elementMove.numberAnimation.createObject(this, {
                properties: "opacity,scale",
                to: 1,
            }),
        ] : []
    }

    move: Transition {
        animations: root.animateMovement ? [
            Appearance?.animation.elementMove.numberAnimation.createObject(this, {
                property: "y",
            }),
            Appearance?.animation.elementMove.numberAnimation.createObject(this, {
                properties: "opacity,scale",
                to: 1,
            }),
        ] : []
    }
    moveDisplaced: Transition {
        animations: root.animateMovement ? [
            Appearance?.animation.elementMove.numberAnimation.createObject(this, {
                property: "y",
            }),
            Appearance?.animation.elementMove.numberAnimation.createObject(this, {
                properties: "opacity,scale",
                to: 1,
            }),
        ] : []
    }

    remove: Transition {
        animations: animateAppearance ? [
            Appearance?.animation.elementMove.numberAnimation.createObject(this, {
                property: "x",
                to: root.width + root.removeOvershoot,
            }),
            Appearance?.animation.elementMove.numberAnimation.createObject(this, {
                property: "opacity",
                to: 0,
            })
        ] : []
    }

    // This is movement when something is removed, not removing animation!
    removeDisplaced: Transition { 
        animations: animateAppearance ? [
            Appearance?.animation.elementMove.numberAnimation.createObject(this, {
                property: "y",
            }),
            Appearance?.animation.elementMove.numberAnimation.createObject(this, {
                properties: "opacity,scale",
                to: 1,
            }),
        ] : []
    }
}
