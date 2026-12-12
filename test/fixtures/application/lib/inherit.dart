abstract class Shape {
  double area();
  String get name => 'shape';
}

class Circle extends Shape {
  @override
  double area() => 1;

  @override
  String get name => 'circle';
}
