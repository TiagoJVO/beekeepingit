import 'package:material_ui/material_ui.dart';

/// One icon for each meaning, the list of docs/brand/icons.md (D-18). A screen
/// names the meaning, never the glyph; a new meaning is added to the list
/// first.
abstract final class BrandIcons {
  // Things. The `Selected` ones are for the chosen tab or view.
  static const IconData home = Icons.home_outlined;
  static const IconData homeSelected = Icons.home;
  static const IconData apiary = Icons.hive_outlined;
  static const IconData history = Icons.history;
  static const IconData apiarySelected = Icons.hive;
  static const IconData activity = Icons.event_note_outlined;
  static const IconData activitySelected = Icons.event_note;
  static const IconData journey = Icons.route_outlined;
  static const IconData journeySelected = Icons.route;
  static const IconData todo = Icons.task_alt_outlined;
  static const IconData todoSelected = Icons.task_alt;
  static const IconData map = Icons.map_outlined;
  static const IconData mapSelected = Icons.map;
  static const IconData member = Icons.group_outlined;
  static const IconData account = Icons.account_circle_outlined;
  static const IconData stockDeclaration = Icons.fact_check_outlined;
  static const IconData twoStep = Icons.verified_user_outlined;

  // Activity types.
  static const IconData harvest = Icons.agriculture_outlined;
  static const IconData feeding = Icons.restaurant_outlined;
  static const IconData treatment = Icons.healing_outlined;
  static const IconData otherActivity = Icons.edit_note_outlined;

  // Actions.
  static const IconData create = Icons.add;
  static const IconData edit = Icons.edit_outlined;
  static const IconData delete = Icons.delete_outline;
  static const IconData search = Icons.search;
  static const IconData exportData = Icons.file_download_outlined;
  static const IconData close = Icons.close;

  // States.
  static const IconData offline = Icons.cloud_off_outlined;
  static const IconData syncing = Icons.sync;
  static const IconData synced = Icons.cloud_done_outlined;
  static const IconData waitingForSignal = Icons.hourglass_empty;
  static const IconData rejected = Icons.sync_problem_outlined;
  static const IconData replaced = Icons.swap_horiz;
  static const IconData warning = Icons.warning_amber_outlined;
  static const IconData error = Icons.error_outline;
  static const IconData youAreHere = Icons.my_location;
}
