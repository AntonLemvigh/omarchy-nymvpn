import QtQuick
import QtQuick.Shapes
import qs.Commons
import qs.Ui

// The Nym mark, drawn from the same path the NymVPN clients ship
// (nym-vpn-apple/.../nLogo.imageset/Vector.svg), on a 12×12 grid.
//
// The path is scaled numerically rather than by putting a transform on the
// Shape: the mark's corners are cubic curves, and triangulating them at 12
// units before scaling up leaves visible facets in a bar-sized icon.
Item {
  id: root

  property real iconSize: Style.font.icon
  property color color: Color.foreground
  property color badgeColor: Color.urgent
  property bool warning: false

  width: iconSize
  height: iconSize
  implicitWidth: iconSize
  implicitHeight: iconSize

  readonly property string sourcePath: "M8.74074 10.805L6.22222 1.3444C6.02469 0.547718 5.33333 0 4.54321 0H1.77778C0.790123 0 0 0.79668 0 1.79253V11.9502H2.96296V1.19502C2.96296 1.04564 3.16049 0.995851 3.20988 1.19502L5.7284 10.6556C5.92593 11.4523 6.61728 12 7.45679 12H10.2222C11.2099 12 12 11.2033 12 10.2075V0H9.03704V10.7552C9.03704 10.9046 8.83951 10.9544 8.79012 10.7552L8.74074 10.805Z"

  readonly property string scaledPath: {
    var factor = root.iconSize / 12
    return sourcePath.replace(/-?\d*\.?\d+/g, function(number) {
      return (parseFloat(number) * factor).toFixed(3)
    })
  }

  Shape {
    anchors.fill: parent
    antialiasing: true
    layer.enabled: true
    layer.samples: 4

    ShapePath {
      fillColor: root.color
      strokeWidth: 0
      strokeColor: "transparent"
      PathSvg { path: root.scaledPath }
    }
  }

  BorderSurface {
    visible: root.warning
    width: Math.max(7, parent.width * 0.42)
    height: width
    radius: width / 2
    color: root.badgeColor
    anchors.right: parent.right
    anchors.bottom: parent.bottom
    borderSpec: Border.flat(Color.popups.background, 1)

    Text {
      anchors.centerIn: parent
      text: "!"
      color: Color.background
      font.family: Style.font.family
      font.pixelSize: Math.max(6, parent.height * 0.72)
      font.bold: true
    }
  }
}
