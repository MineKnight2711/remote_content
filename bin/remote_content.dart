import 'dart:io';

import 'package:remote_content/cli.dart';

Future<void> main(List<String> args) async {
  exitCode = await runCli(args);
}
