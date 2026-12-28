/// Writes one entry to a logbook as whichever user runs it, so a test can
/// write as each of a box's users:
///
///     write_entry <write socket> <kind> <previous, or -> < body
///
/// Prints the entry's id and exits 0, or prints why not and exits 1.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_logbook_client/is_logbook_client.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart'
    show Kind, SenderWritableKind;

Future<void> main(List<String> arguments) async {
  final [socket, kindName, previous] = arguments;
  final kind = switch (Kind.parse(kindName)) {
    final SenderWritableKind kind => kind,
    _ => _fail('$kindName is not a kind a sender writes'),
  };
  final body = await stdin.fold(
    BytesBuilder(),
    (bytes, chunk) => bytes..add(chunk),
  );
  switch (await LogbookWriter(socket)
      .write(kind, body.takeBytes(), previous: ObjectId.parse(previous))) {
    case Written(:final entry) || AlreadyRecorded(:final entry):
      stdout.writeln(entry.hex);
    case WriteRefused(:final why):
      _fail('refused $why');
    case NotTip(:final tip):
      _fail('refused not-tip $tip');
    case WriteFailed(:final why):
      _fail('failed: $why');
    case Unanswered(:final why):
      _fail('no answer: $why');
  }
}

Never _fail(String why) {
  stdout.writeln(why);
  exit(1);
}
