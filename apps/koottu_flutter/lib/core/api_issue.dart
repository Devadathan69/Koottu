class ApiIssue implements Exception {
  final String code;
  final int status;
  const ApiIssue(this.code, this.status);
  @override
  String toString() => code.replaceAll('_', ' ');
}
