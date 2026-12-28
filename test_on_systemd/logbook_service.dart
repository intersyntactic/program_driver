/// The logbook's own service, compiled here so its unit runs a released
/// is_logbook: what is_logbook's `bin/service.dart` does.
library;

import 'dart:io';

import 'package:is_logbook/run_service.dart';

Future<void> main() async =>
    exit(await runLogbookService(Platform.environment));
