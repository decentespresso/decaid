import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

typedef TasteSwell = ({
  double amount,
  double base,
  double rise,
  double spread,
  double at,
  ui.Color color,
});

class TasteSwells {
  static const int _cornerSteps = 6;
  static const int _spanSteps = 44;
  static const int _columns = 2 * _cornerSteps + _spanSteps + 1;
  static const int _rows = 4;
  static const int _stripVertices = _columns * _rows;
  static const double _feather = 0.8;
  static const double _fill = 0.86;
  static const double _unseen = 0.01;

  final ui.Size size;
  final double cornerRadius;
  final _Rail _across;
  final _Rail _down;
  final Float32List _positions = Float32List(_stripVertices * 2 * 2);
  final Int32List _colors = Int32List(_stripVertices * 2);
  final Uint16List _indices = _buildIndices();
  final ui.Paint _paint = ui.Paint();

  TasteSwells({required this.size, required this.cornerRadius})
    : _across = _Rail(size.width, cornerRadius),
      _down = _Rail(size.height, cornerRadius);

  void paint(
    ui.Canvas canvas, {
    required TasteSwell horizontal,
    required bool top,
    required TasteSwell vertical,
    required bool left,
  }) {
    if (horizontal.amount < _unseen && vertical.amount < _unseen) return;
    _write(0, _across, horizontal, (along, depth, slot) {
      _positions[slot] = along;
      _positions[slot + 1] = top ? depth : size.height - depth;
    });
    _write(_stripVertices, _down, vertical, (along, depth, slot) {
      _positions[slot] = left ? depth : size.width - depth;
      _positions[slot + 1] = along;
    });
    final mesh = ui.Vertices.raw(
      ui.VertexMode.triangles,
      _positions,
      colors: _colors,
      indices: _indices,
    );
    canvas.drawVertices(mesh, ui.BlendMode.dst, _paint);
    mesh.dispose();
  }

  void _write(
    int first,
    _Rail rail,
    TasteSwell swell,
    void Function(double along, double depth, int slot) place,
  ) {
    final visible = swell.amount >= _unseen;
    final rgb = swell.color.toARGB32() & 0xFFFFFF;
    final falloff = -1 / (2 * swell.spread * swell.spread);
    for (var i = 0; i < _columns; i++) {
      final along = rail.innerAlong[i];
      final inner = rail.innerDepth[i];
      final offset = along - swell.at;
      final depth =
          swell.base + swell.rise * math.exp(offset * offset * falloff);
      final room = ((depth - inner) / _feather).clamp(0.0, 1.0);
      final solid = visible ? (_fill * room * 255).round() << 24 | rgb : rgb;
      final vertex = first + i * _rows;
      place(rail.outerAlong[i], rail.outerDepth[i], vertex * 2);
      place(along, inner, vertex * 2 + 2);
      place(along, math.max(inner, depth - _feather), vertex * 2 + 4);
      place(along, math.max(inner, depth), vertex * 2 + 6);
      _colors[vertex] = rgb;
      _colors[vertex + 1] = solid;
      _colors[vertex + 2] = solid;
      _colors[vertex + 3] = rgb;
    }
  }

  static Uint16List _buildIndices() {
    final indices = <int>[];
    for (var strip = 0; strip < 2; strip++) {
      for (var column = 0; column < _columns - 1; column++) {
        for (var row = 0; row < _rows - 1; row++) {
          final near = strip * _stripVertices + column * _rows + row;
          final far = near + _rows;
          indices.addAll([near, near + 1, far, near + 1, far + 1, far]);
        }
      }
    }
    return Uint16List.fromList(indices);
  }
}

class _Rail {
  final Float64List outerAlong = Float64List(TasteSwells._columns);
  final Float64List outerDepth = Float64List(TasteSwells._columns);
  final Float64List innerAlong = Float64List(TasteSwells._columns);
  final Float64List innerDepth = Float64List(TasteSwells._columns);

  _Rail(double length, double radius) {
    const corner = TasteSwells._cornerSteps;
    const last = TasteSwells._columns - 1;
    final inside = radius - TasteSwells._feather;
    for (var i = 0; i <= corner; i++) {
      final angle = math.pi / 2 * i / corner;
      final along = math.cos(angle);
      final depth = math.sin(angle);
      outerAlong[i] = radius - radius * along;
      outerDepth[i] = radius - radius * depth;
      innerAlong[i] = radius - inside * along;
      innerDepth[i] = radius - inside * depth;
      for (final rail in [outerAlong, innerAlong]) {
        rail[last - i] = length - rail[i];
      }
      for (final rail in [outerDepth, innerDepth]) {
        rail[last - i] = rail[i];
      }
    }
    for (var i = 1; i < TasteSwells._spanSteps; i++) {
      final along = radius + (length - 2 * radius) * i / TasteSwells._spanSteps;
      outerAlong[corner + i] = along;
      innerAlong[corner + i] = along;
      innerDepth[corner + i] = TasteSwells._feather;
    }
  }
}
