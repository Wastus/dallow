// What the annotation of a field or a top-level variable names is used by the
// declaration it annotates, as it is for a class or a method.

class Converter {
  const Converter(this.convert);

  final Object convert;
}

int onlyAFieldAnnotationNamesIt(Object? json) => 1;

int onlyAVariableAnnotationNamesIt(Object? json) => 1;

// Control: no annotation names this.
int nothingNamesIt(Object? json) => 1;

class Annotated {
  Annotated(this.value);

  @Converter(onlyAFieldAnnotationNamesIt)
  final int value;
}

@Converter(onlyAVariableAnnotationNamesIt)
final int annotatedTopLevel = 1;

void useAnnotated() {
  Annotated(1).value;
  annotatedTopLevel;
}
