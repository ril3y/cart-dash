import 'dart:io' show Directory;

import 'package:path_provider/path_provider.dart';

/// Where Cart Dash writes files for the owner to take off the unit
/// (mapping reports, recordings): the app's external files dir where the
/// platform has one (Android: `/sdcard/Android/data/<package>/files`, which
/// `adb pull` can reach), else the documents dir. path_provider answers
/// null or throws `UnsupportedError` where there is no external storage, so
/// no platform check is needed here.
Future<Directory> exportDirectory() async {
  Directory? dir;
  try {
    dir = await getExternalStorageDirectory();
  } on Object {
    dir = null;
  }
  return dir ?? await getApplicationDocumentsDirectory();
}
