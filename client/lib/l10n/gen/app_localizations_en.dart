// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appTitle => 'BeekeepingIT';

  @override
  String get appLogoLabel => 'BeekeepingIT logo';

  @override
  String get brandLogoLabel => 'BeekeepingIT by Melargil';

  @override
  String get crashMessage => 'Something went wrong.';

  @override
  String get loginPrompt => 'Sign in to manage your apiaries.';

  @override
  String get loginButton => 'Sign in';

  @override
  String get loginWithGoogleButton => 'Continue with Google';

  @override
  String get loginCreateAccountButton => 'Create account';

  @override
  String get leavingSigningOut => 'Signing out';

  @override
  String get leavingSigningIn => 'Signing you in';

  @override
  String loginActionBusy(String action) {
    return '$action, please wait';
  }

  @override
  String get loginError =>
      'Couldn\'t sign in — check your connection and try again.';

  @override
  String get loginRevocationPending =>
      'You\'re signed out on this device, but its saved access couldn\'t be cancelled on the server yet. Open the app again when you\'re online to finish.';

  @override
  String get logout => 'Sign out';

  @override
  String get apiariesTitle => 'Apiaries';

  @override
  String get apiariesEmpty =>
      'No apiaries yet. Add your first apiary to get started.';

  @override
  String get apiariesError => 'Could not load apiaries.';

  @override
  String get addApiary => 'Add apiary';

  @override
  String get actionsMenuLabel => 'Actions';

  @override
  String hiveCountValue(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$countString hives',
      one: '1 hive',
      zero: 'No hives',
    );
    return '$_temp0';
  }

  @override
  String superCountValue(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$countString supers',
      one: '1 super',
      zero: 'No supers',
    );
    return '$_temp0';
  }

  @override
  String get counterTypeHiveLabel => 'Hives';

  @override
  String get counterTypeSuperLabel => 'Supers';

  @override
  String emptyHiveCountValue(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$countString empty hives',
      one: '1 empty hive',
      zero: 'No empty hives',
    );
    return '$_temp0';
  }

  @override
  String swarmCountValue(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$countString swarms',
      one: '1 swarm',
      zero: 'No swarms',
    );
    return '$_temp0';
  }

  @override
  String get counterTypeEmptyHiveLabel => 'Empty hives';

  @override
  String get counterTypeSwarmLabel => 'Swarms';

  @override
  String get apiaryAddCounterAction => 'Add counter';

  @override
  String get apiaryAddCounterTitle => 'Add a counter';

  @override
  String get apiaryNoCountersToAdd => 'Every counter type is already here.';

  @override
  String get counterDecrementLabel => 'Decrease';

  @override
  String get counterIncrementLabel => 'Increase';

  @override
  String get newApiaryTitle => 'Add apiary';

  @override
  String get editApiaryTitle => 'Edit apiary';

  @override
  String get apiaryNameLabel => 'Name';

  @override
  String get apiaryNameRequired => 'Enter a name.';

  @override
  String get hiveCountLabel => 'Number of hives';

  @override
  String get hiveCountInvalid => 'Enter a number of 0 or more.';

  @override
  String get saveButton => 'Save';

  @override
  String get deleteApiary => 'Delete apiary';

  @override
  String get profileTitle => 'Your profile';

  @override
  String get profileOnboardingIntro =>
      'Tell us a bit about yourself to get started.';

  @override
  String get profileNameLabel => 'Name';

  @override
  String get profileNameRequired => 'Enter your name.';

  @override
  String get profileEmailLabel => 'Email';

  @override
  String get profileEmailRequired => 'Enter your email.';

  @override
  String get profileEmailInvalid => 'Enter a valid email address.';

  @override
  String get profileLocaleLabel => 'Preferred language';

  @override
  String get profileSaveButton => 'Save profile';

  @override
  String get profileSaveSuccess => 'Profile saved.';

  @override
  String get profileSaveError => 'Could not save your profile.';

  @override
  String get profileAccountEmailLabel => 'Account email';

  @override
  String get profileAccountEmailHint =>
      'This is the email you signed in with. Change it on your account page, in a new tab.';

  @override
  String get profileManageAccountButton => 'Manage account';

  @override
  String profileAccountEmailSemantics(String email) {
    return 'Account email: $email';
  }

  @override
  String get organizationTitle => 'Your organisation';

  @override
  String get organizationOnboardingIntro =>
      'Create your organisation to start managing apiaries.';

  @override
  String get organizationNameLabel => 'Organisation name';

  @override
  String get organizationNameRequired => 'Enter an organisation name.';

  @override
  String get organizationAddressLabel => 'Address (optional)';

  @override
  String get organizationSaveButton => 'Create organisation';

  @override
  String get organizationSaveSuccess => 'Organisation created.';

  @override
  String get organizationSaveError => 'Could not create your organisation.';

  @override
  String get organizationWaitingTitle => 'Join an organisation';

  @override
  String get organizationWaitingIntro =>
      'If someone is inviting you to their organisation, you don\'t need to create one. Check again once the invitation has been sent.';

  @override
  String get organizationWaitingHint =>
      'The invitation must be sent to the email you signed in with. Ask the organisation\'s admin to invite that address.';

  @override
  String get organizationWaitingCheckButton => 'Check again';

  @override
  String get organizationWaitingChecking => 'Checking for an invitation';

  @override
  String get organizationWaitingStillNone =>
      'No invitation yet. Try again in a moment, or create your own organisation.';

  @override
  String get organizationWaitingCheckError =>
      'Could not check for an invitation right now. Try again.';

  @override
  String get organizationWaitingCreateInsteadButton =>
      'Create an organisation instead';

  @override
  String get organizationJoinInsteadButton => 'I\'m waiting for an invitation';

  @override
  String get membersTitle => 'Members & invitations';

  @override
  String get membersLoadError => 'Could not load members.';

  @override
  String get membersInviteEmailLabel => 'Email to invite';

  @override
  String get membersInviteEmailRequired => 'Enter an email address.';

  @override
  String get membersInviteEmailInvalid => 'Enter a valid email address.';

  @override
  String get membersInviteButton => 'Invite';

  @override
  String get membersInviteSuccess => 'Invitation sent.';

  @override
  String get membersInviteError => 'Could not send the invitation.';

  @override
  String get membersSectionTitle => 'Members';

  @override
  String get membersEmpty => 'No members yet.';

  @override
  String get invitationsSectionTitle => 'Invitations';

  @override
  String get invitationsEmpty => 'No invitations yet.';

  @override
  String get membersRevokeButton => 'Revoke invitation';

  @override
  String get membersRevokeSuccess => 'Invitation revoked.';

  @override
  String memberNameFallback(String id) {
    return 'Member $id';
  }

  @override
  String get memberRoleAdmin => 'Admin';

  @override
  String get memberRoleUser => 'Member';

  @override
  String get memberStatusActive => 'Active';

  @override
  String get memberStatusInvited => 'Invited';

  @override
  String get memberStatusRemoved => 'Removed';

  @override
  String get invitationStatusPending => 'Pending';

  @override
  String get invitationStatusAccepted => 'Accepted';

  @override
  String get invitationStatusExpired => 'Expired';

  @override
  String get invitationStatusRevoked => 'Revoked';

  @override
  String get invitationDeliverySending => 'Sending';

  @override
  String get invitationDeliveryFailed => 'Not sent';

  @override
  String get invitationDeliveryErrorNotConfigured =>
      'Sending email is not set up yet.';

  @override
  String get invitationDeliveryErrorRejected =>
      'The email was refused. Check the address.';

  @override
  String get invitationDeliveryErrorRelayUnavailable =>
      'The email could not be sent. Try again later.';

  @override
  String get invitationDeliveryErrorRenderFailed =>
      'The invitation email could not be prepared.';

  @override
  String get invitationDeliveryErrorNeverSent =>
      'This invitation was created before invitations were emailed. Send it now.';

  @override
  String get invitationDeliveryErrorUnknown => 'The email could not be sent.';

  @override
  String get membersResendButton => 'Send the invitation again';

  @override
  String get membersResendSuccess => 'Invitation email sent.';

  @override
  String membersResendStillFailing(String reason) {
    return 'Still could not send it: $reason';
  }

  @override
  String membersInviteCreatedNotSent(String reason) {
    return 'Invitation created, but the email could not be sent: $reason';
  }

  @override
  String get membersLoadMoreButton => 'Load more';

  @override
  String get manageMembers => 'Manage members';

  @override
  String get accountTitle => 'Account settings';

  @override
  String get accountProfileSectionTitle => 'Profile';

  @override
  String get accountSecuritySectionTitle => 'Security';

  @override
  String get accountChangePasswordHint =>
      'You change your password on your account page, in a new tab.';

  @override
  String get accountChangePasswordButton => 'Change password';

  @override
  String get accountTwoStepHint =>
      'Asks for a second step when you sign in, with an authenticator app or a passkey. On your account page, in a new tab, choose Enroll, then TOTP Device for an app or WebAuthn device for a passkey. To turn it off, delete every device listed there, Static Token (the recovery codes) included.';

  @override
  String get accountTwoStepButton => 'Two-step verification';

  @override
  String get accountOrganizationSectionTitle => 'Organisation';

  @override
  String get activitiesTitle => 'Activities';

  @override
  String get homeTitle => 'Home';

  @override
  String get journeysTitle => 'Journeys';

  @override
  String get todosTitle => 'Todos';

  @override
  String get syncStatusOnline => 'Online';

  @override
  String get syncStatusOffline => 'Offline';

  @override
  String syncStatusOfflinePending(int count) {
    return 'Offline · $count';
  }

  @override
  String syncStatusSemanticLabel(String label) {
    return 'Sync status: $label. Opens sync settings.';
  }

  @override
  String offlineBannerMessage(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'No connection — changes are saved locally ($count to sync).',
      one: 'No connection — changes are saved locally (1 to sync).',
      zero: 'No connection — changes are saved locally.',
    );
    return '$_temp0';
  }

  @override
  String get apiarySaveSuccess => 'Apiary saved.';

  @override
  String get apiaryDeleteSuccess => 'Apiary deleted.';

  @override
  String get apiarySaveError => 'Could not save the apiary. Try again.';

  @override
  String get apiaryDeleteError => 'Could not delete the apiary. Try again.';

  @override
  String get apiaryLoadError => 'Could not load the apiary.';

  @override
  String get apiaryCountersLoadError => 'Could not load the counters.';

  @override
  String get apiariesSearchHint => 'Search apiaries by name';

  @override
  String get accountLicencesButton => 'Licences';

  @override
  String get licencesLoadError => 'Could not load the licences.';

  @override
  String get apiariesSearchClearAction => 'Clear search';

  @override
  String get apiariesSearchNoResults => 'No apiaries match your search.';

  @override
  String get apiariesLocationServicesDisabled =>
      'Location services are off — showing apiaries by name.';

  @override
  String get apiariesLocationPermissionDenied =>
      'Location access denied — showing apiaries by name.';

  @override
  String get apiariesLocationUnavailable =>
      'Location unavailable — showing apiaries by name.';

  @override
  String get apiariesLocationRetry => 'Try again';

  @override
  String get apiariesViewToggleLabel => 'Apiaries view';

  @override
  String get apiariesViewListAction => 'List view';

  @override
  String get apiariesViewMapAction => 'Map view';

  @override
  String get syncStatusSyncing => 'Syncing…';

  @override
  String get syncStatusWaitingForSignal => 'Waiting for better signal';

  @override
  String get syncStatusError => 'Sync error';

  @override
  String get offlineBannerErrorMessage =>
      'Some changes couldn\'t sync yet — retrying.';

  @override
  String get syncSupersededNotice =>
      'One of your offline changes was overwritten by a newer edit.';

  @override
  String get syncRejectedNotice =>
      'One of your changes was rejected and needs fixing.';

  @override
  String get syncNeedsFixTitle => 'Changes to fix';

  @override
  String get syncNeedsFixEmpty => 'No changes need fixing.';

  @override
  String get syncNeedsFixLoadError => 'Could not load the changes to fix.';

  @override
  String syncNeedsFixCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count changes need fixing',
      one: '1 change needs fixing',
    );
    return '$_temp0';
  }

  @override
  String get syncNeedsFixApiaryLabel => 'Apiary change';

  @override
  String get syncNeedsFixCounterLabel => 'Hive count change';

  @override
  String syncNeedsFixNamedCounterLabel(String type) {
    return 'Count change: $type';
  }

  @override
  String get syncNeedsFixDeclarationLabel => 'Stock declaration change';

  @override
  String get syncNeedsFixActivityLabel => 'Activity change';

  @override
  String get syncNeedsFixJourneyLabel => 'Journey change';

  @override
  String get syncNeedsFixJourneyPlanLabel => 'Journey plan change';

  @override
  String get syncNeedsFixTodoLabel => 'Todo change';

  @override
  String syncNeedsFixTitleWithName(String label, String name) {
    return '$label · $name';
  }

  @override
  String get syncNeedsFixRecordNotFound =>
      'This record is no longer on the server, so your change was not saved.';

  @override
  String get syncNeedsFixRecordDeleted =>
      'This record was deleted, so your change was not saved.';

  @override
  String get syncNeedsFixParentApiaryFirst =>
      'Fix the apiary first: it has not been saved yet.';

  @override
  String get syncNeedsFixParentJourneyFirst =>
      'Fix the journey first: it has not been saved yet.';

  @override
  String get syncNeedsFixCreateAgainAction => 'Create again';

  @override
  String get syncNeedsFixDismissTitle => 'Dismiss this change?';

  @override
  String get syncNeedsFixDismissBody =>
      'This is the only copy. It cannot be recovered.';

  @override
  String get syncNeedsFixDismissCancelAction => 'Cancel';

  @override
  String get syncNeedsFixApiaryDeleted => 'The apiary was deleted.';

  @override
  String get syncNeedsFixJourneyDeleted => 'The journey was deleted.';

  @override
  String get syncNeedsFixCreatedAgain => 'Created again.';

  @override
  String get syncNeedsFixApiaryNotRecreated =>
      'Activities, todos and journey plans are not created again.';

  @override
  String get syncNeedsFixJourneyNotRecreated =>
      'Planned apiaries and activities are not linked again.';

  @override
  String get syncNeedsFixValueUnknown => 'not available';

  @override
  String get syncNeedsFixGenericProblem =>
      'This change was rejected and needs your attention.';

  @override
  String syncNeedsFixFieldProblem(String field, String problem) {
    return '$field: $problem';
  }

  @override
  String get syncNeedsFixRuleRequired => 'this is required.';

  @override
  String get syncNeedsFixRuleInvalid => 'this value isn\'t valid.';

  @override
  String get syncNeedsFixRuleOutOfRange =>
      'this value is outside the allowed range.';

  @override
  String get syncNeedsFixRuleTooLong => 'this text is too long.';

  @override
  String get syncNeedsFixRuleNotFound =>
      'this no longer exists, or you no longer have access to it.';

  @override
  String get syncNeedsFixRuleAttributeRequired =>
      'an entry here still needs filling in.';

  @override
  String get syncNeedsFixRuleAttributeInvalid => 'an entry here isn\'t valid.';

  @override
  String get syncNeedsFixRuleAttributeTooLong => 'an entry here is too long.';

  @override
  String get syncNeedsFixRuleAttributeOutOfRange =>
      'an entry here is outside the allowed range.';

  @override
  String get syncNeedsFixRuleNonNegative => 'this must be 0 or more.';

  @override
  String get syncNeedsFixRuleCounterTooLarge => 'the highest value is 1000.';

  @override
  String get syncNeedsFixRuleLatitudeRange =>
      'this must be between -90 and 90.';

  @override
  String get syncNeedsFixRuleLongitudeRange =>
      'this must be between -180 and 180.';

  @override
  String get syncNeedsFixFieldName => 'Name';

  @override
  String get syncNeedsFixFieldTitle => 'Title';

  @override
  String get syncNeedsFixFieldDescription => 'Description';

  @override
  String get syncNeedsFixFieldNotes => 'Notes';

  @override
  String get syncNeedsFixFieldPlace => 'Place label';

  @override
  String get syncNeedsFixFieldLocation => 'Location';

  @override
  String get syncNeedsFixFieldLatitude => 'Latitude';

  @override
  String get syncNeedsFixFieldLongitude => 'Longitude';

  @override
  String get syncNeedsFixFieldHiveCount => 'Number of hives';

  @override
  String get syncNeedsFixFieldCount => 'Count';

  @override
  String get syncNeedsFixFieldCountType => 'Count type';

  @override
  String get syncNeedsFixFieldApiary => 'Apiary';

  @override
  String get syncNeedsFixFieldJourney => 'Journey';

  @override
  String get syncNeedsFixFieldAssignee => 'Assignee';

  @override
  String get syncNeedsFixFieldActivityType => 'Activity type';

  @override
  String get syncNeedsFixFieldMainActivityType => 'Main activity type';

  @override
  String get syncNeedsFixFieldDate => 'Date';

  @override
  String get syncNeedsFixFieldDueDate => 'Due date';

  @override
  String get syncNeedsFixFieldCompletedAt => 'Completed at';

  @override
  String get syncNeedsFixFieldPriority => 'Priority';

  @override
  String get syncNeedsFixFieldStatus => 'Status';

  @override
  String get syncNeedsFixFieldDetails => 'Details';

  @override
  String get syncNeedsFixFieldActivityDefaults => 'Defaults for activities';

  @override
  String get syncNeedsFixFieldDeclarationDate => 'Declaration date';

  @override
  String get syncNeedsFixFieldTotalHiveCount => 'Total hives';

  @override
  String get syncNeedsFixFieldRegistrationNumber => 'Registration number';

  @override
  String get syncNeedsFixLocalProblem =>
      'This change wasn\'t sent yet — please correct it.';

  @override
  String get syncSaveCheckGenericProblem =>
      'This can\'t be saved as it is — please check this value.';

  @override
  String get syncNeedsFixFixAction => 'Fix';

  @override
  String get syncNeedsFixDismissAction => 'Dismiss';

  @override
  String get accountSyncSectionTitle => 'Sync';

  @override
  String accountSyncStatusLabel(String status) {
    return 'Status: $status';
  }

  @override
  String accountSyncPendingCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count changes waiting to sync.',
      one: '1 change waiting to sync.',
      zero: 'Everything is synced.',
    );
    return '$_temp0';
  }

  @override
  String accountSyncNeedsFixStatus(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count changes were rejected and need fixing.',
      one: '1 change was rejected and needs fixing.',
    );
    return '$_temp0';
  }

  @override
  String get accountSyncNowButton => 'Sync now';

  @override
  String get accountSyncNowTriggered => 'Sync requested.';

  @override
  String get accountSyncNowError => 'Could not sync right now. Try again.';

  @override
  String get settingsAutoSyncLabel => 'Auto-sync';

  @override
  String get settingsAutoSyncHint =>
      'Sync automatically over a good connection. Turn off to only sync when you tap “Sync now”.';

  @override
  String get accountNotificationsSectionTitle => 'Notifications';

  @override
  String get settingsNotificationsEnabledLabel => 'Enable notifications';

  @override
  String get settingsNotificationsEnabledHint =>
      'Show in-app reminders for todos due soon or overdue, and for sync results.';

  @override
  String get settingsNotificationEventsComingSoon =>
      'Individual notification types will appear here.';

  @override
  String get notificationEventTodoDueLabel => 'Todo due-date reminders';

  @override
  String get notificationEventTodoDueHint =>
      'Notify when a todo is due soon or overdue.';

  @override
  String get notificationEventSyncFailureLabel => 'Sync failures';

  @override
  String get notificationEventSyncFailureHint =>
      'Notify when a change is rejected and needs fixing.';

  @override
  String get notificationEventSyncSuccessLabel => 'Sync completed';

  @override
  String get notificationEventSyncSuccessHint =>
      'Notify when all your changes finish syncing.';

  @override
  String get notificationEventSyncConflictLabel => 'Sync conflicts';

  @override
  String get notificationEventSyncConflictHint =>
      'Notify when an offline edit is overwritten by a newer change.';

  @override
  String get apiaryDetailTitle => 'Apiary';

  @override
  String get activityDetailTitle => 'Activity';

  @override
  String get activityDetailAttributesHeader => 'Details';

  @override
  String get activityPerformedByLabel => 'Performed by';

  @override
  String get editActivityAction => 'Edit activity';

  @override
  String get editActivityTitle => 'Edit activity';

  @override
  String apiaryLocationValue(String lat, String lon) {
    return '$lat, $lon';
  }

  @override
  String get apiaryLocationNotSet => 'No location set';

  @override
  String get apiaryNotesLabel => 'Notes';

  @override
  String get apiaryNotesHint => 'Flora, access, observations…';

  @override
  String get editApiaryAction => 'Edit apiary';

  @override
  String get apiaryMapEmpty => 'No apiaries with a location yet.';

  @override
  String get apiaryMapUserLocationLabel => 'Your location';

  @override
  String get apiaryMapLocationPermissionDenied =>
      'Location unavailable — enable location access to see your position on the map.';

  @override
  String get apiaryMapMeasureHintSelectFirst =>
      'Tap two apiaries to measure the distance between them.';

  @override
  String apiaryMapMeasureHintSelectSecond(String name) {
    return 'Selected: $name. Tap another apiary to measure.';
  }

  @override
  String apiaryMapMeasureResult(String from, String to, String distanceKm) {
    return '$from to $to: $distanceKm km';
  }

  @override
  String get apiaryMapMeasureClear => 'Clear selection';

  @override
  String get apiaryMapLayerToggleLabel => 'Map layer';

  @override
  String get apiaryMapLayerSatelliteAction => 'Satellite';

  @override
  String get apiaryMapLayerStreetsAction => 'Streets';

  @override
  String get apiaryMapAttributionEsri =>
      'Powered by Esri — Source: Esri, Maxar, Earthstar Geographics, and the GIS User Community';

  @override
  String get apiaryMapAttributionOsm => '© OpenStreetMap contributors';

  @override
  String get apiaryMapRulerToggleAction => 'Measure distance';

  @override
  String get apiaryMapMeasureFromMyLocation => 'Use my location';

  @override
  String get apiaryMapRecenterAction => 'Centre on my location';

  @override
  String apiaryMapInfoOpenTodos(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count open todos',
      one: '1 open todo',
      zero: 'No open todos',
    );
    return '$_temp0';
  }

  @override
  String get apiaryMapInfoViewApiary => 'View apiary';

  @override
  String get apiaryPlaceLabelLabel => 'Place label';

  @override
  String get apiaryPlaceLabelHint => 'e.g. Montargil';

  @override
  String get apiaryRegistrationNumberLabel => 'Registration number';

  @override
  String get apiaryRegistrationNumberHint =>
      'Only if different from the organisation\'s';

  @override
  String get apiaryRegistrationNumberInherited => 'From the organisation';

  @override
  String get organizationDetailsTitle => 'Organisation details';

  @override
  String get organizationRegistrationNumberLabel => 'Registration number';

  @override
  String get organizationRegistrationNumberHint =>
      'The beekeeper number shown at your apiaries';

  @override
  String get organizationDetailsSaved => 'Organisation details saved.';

  @override
  String get organizationDetailsNoChanges => 'No changes to save.';

  @override
  String get organizationDetailsSaveFailed =>
      'Could not save the organisation details.';

  @override
  String get organizationDetailsSaveConflict =>
      'Someone else changed these details. Reopen this screen to see the latest, then make your change again.';

  @override
  String get organizationDetailsAdminOnly =>
      'Only an organisation admin can change these.';

  @override
  String get stockDeclarationsTitle => 'Stock declarations';

  @override
  String get stockDeclarationsIntro =>
      'Optional record-keeping to help with your stock-declaration obligations. The app never files anything for you.';

  @override
  String get stockDeclarationsNoApiaries =>
      'Add an apiary, so that you can record a declaration.';

  @override
  String get stockDeclarationsEmpty => 'No declarations recorded yet.';

  @override
  String get stockDeclarationsNoRegistrationNumber => 'No registration number';

  @override
  String get stockDeclarationRecordAction => 'Record declaration';

  @override
  String get stockDeclarationSaved => 'Declaration recorded.';

  @override
  String get stockDeclarationDeleteAction => 'Delete declaration';

  @override
  String stockDeclarationSummary(String date, int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count hives',
      one: '1 hive',
    );
    return '$date — $_temp0';
  }

  @override
  String stockDeclarationApiaryCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count apiaries',
      one: '1 apiary',
      zero: 'no apiaries',
    );
    return '$_temp0';
  }

  @override
  String stockDeclarationsCurrentHiveCount(int count) {
    return 'Current hive count: $count';
  }

  @override
  String get stockDeclarationRecordDialogTitle => 'Record declaration';

  @override
  String get stockDeclarationDetailTitle => 'Declaration';

  @override
  String get stockDeclarationNotFound =>
      'This declaration is not on this device.';

  @override
  String get historyFieldBreakdown => 'Breakdown by apiary';

  @override
  String get stockDeclarationDateLabel => 'Declaration date';

  @override
  String get stockDeclarationNoteTitle => 'Note';

  @override
  String get stockDeclarationNotesLabel => 'Note (optional)';

  @override
  String get stockDeclarationNotesHint =>
      'e.g. filed on the authority\'s portal';

  @override
  String get stockDeclarationRecordDialogCancelAction => 'Cancel';

  @override
  String get stockDeclarationRecordDialogConfirmAction => 'Record';

  @override
  String stockDeclarationHiveTotal(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count hives',
      one: '1 hive',
    );
    return '$_temp0';
  }

  @override
  String get apiaryLocationSectionLabel => 'Location';

  @override
  String get apiaryUseCurrentLocationAction => 'Use current location';

  @override
  String get apiarySetOnMapAction => 'Set on map';

  @override
  String get apiaryHideMapAction => 'Hide map';

  @override
  String get apiaryLocationClearAction => 'Clear location';

  @override
  String get apiaryFormLocationPermissionDenied =>
      'Location access denied — you can still place a pin on the map.';

  @override
  String apiaryFormLocationSet(String lat, String lon) {
    return 'Location set: $lat, $lon';
  }

  @override
  String get apiaryFormLocationNotSet =>
      'No location set — tap the map to place a pin.';

  @override
  String get apiaryLocationRequired =>
      'Set the apiary\'s location before saving.';

  @override
  String get apiaryMapPickerLabel => 'Map: tap to place the apiary\'s pin';

  @override
  String get apiaryMapPickerRecenterAction => 'Recentre on the pin';

  @override
  String get apiaryMapPickerMaximizeAction => 'Maximise map';

  @override
  String get apiaryLocationPickerFullScreenTitle => 'Place the apiary\'s pin';

  @override
  String get apiaryLocationPickerConfirmAction => 'Confirm location';

  @override
  String get apiaryLocationPickerCancelAction => 'Cancel';

  @override
  String get apiaryLocationPickerFullScreenLabel =>
      'Full-screen map: tap to place the apiary\'s pin';

  @override
  String apiaryDistanceValue(String distanceKm) {
    return '$distanceKm km away';
  }

  @override
  String get deleteApiaryConfirmTitle => 'Delete apiary?';

  @override
  String deleteApiaryConfirmMessage(String name) {
    return 'This permanently deletes “$name”. This cannot be undone.';
  }

  @override
  String get deleteApiaryConfirmAction => 'Delete';

  @override
  String get deleteApiaryCancelAction => 'Cancel';

  @override
  String get activityTypeHarvestLabel => 'Honey harvest';

  @override
  String get activityTypeFeedingLabel => 'Feeding';

  @override
  String get activityTypeTreatmentLabel => 'Treatment';

  @override
  String get activityTypeGenericLabel => 'Generic';

  @override
  String get treatmentContextGeneralLabel => 'General / preventive';

  @override
  String get treatmentContextDiseaseSpecificLabel =>
      'Specific disease/condition';

  @override
  String get treatmentContextDetectionOnlyLabel =>
      'Detection only (no treatment yet)';

  @override
  String get diseaseConditionVarroosisLabel => 'Varroosis';

  @override
  String get diseaseConditionAmericanFoulbroodLabel => 'American foulbrood';

  @override
  String get diseaseConditionEuropeanFoulbroodLabel => 'European foulbrood';

  @override
  String get diseaseConditionNosemosisLabel => 'Nosemosis';

  @override
  String get diseaseConditionAcarapisosisLabel => 'Acarapisosis';

  @override
  String get diseaseConditionSmallHiveBeetleLabel =>
      'Aethina tumida (small hive beetle)';

  @override
  String get diseaseConditionTropilaelapsLabel => 'Tropilaelaps spp.';

  @override
  String get diseaseConditionOtherLabel => 'Other';

  @override
  String get treatmentTypeApivarAmitrazLabel => 'Apivar/amitraz';

  @override
  String get treatmentTypeOxalicAcidLabel => 'Oxalic acid';

  @override
  String get treatmentTypeThymolLabel => 'Thymol';

  @override
  String get treatmentTypeOtherLabel => 'Other';

  @override
  String get feedTypeSyrup11Label => '1:1 syrup';

  @override
  String get feedTypeSyrup21Label => '2:1 syrup';

  @override
  String get feedTypeCandiLabel => 'Candi (fondant)';

  @override
  String get feedTypePollenLabel => 'Pollen';

  @override
  String get newActivityTitle => 'Add activity';

  @override
  String get addActivityAction => 'Add activity';

  @override
  String get activityTypeFieldLabel => 'Activity type';

  @override
  String get activityOccurredAtLabel => 'Date';

  @override
  String get activityHoneySupersLabel => 'Honey supers harvested';

  @override
  String get activityHoneyKgLabel => 'Honey harvested (kg)';

  @override
  String get activityHivesInvolvedLabel => 'Hives involved';

  @override
  String get activityFeedTypeLabel => 'Feed type';

  @override
  String get activityFeedAmountLabel => 'Feed amount';

  @override
  String get activityTreatmentContextFieldLabel => 'Treatment context';

  @override
  String get activityTreatmentTypeLabel => 'Treatment product';

  @override
  String get activityDiseaseLabel => 'Disease / condition';

  @override
  String get activityTreatmentTypeOptionalForDetectionHint =>
      'Optional for a detection-only report';

  @override
  String get activityLotBatchLabel => 'Lot / batch identifier';

  @override
  String get activityNotesLabel => 'Notes';

  @override
  String get activityFieldRequired => 'This field is required.';

  @override
  String get activityFieldTooLong => 'This text is too long.';

  @override
  String get activityFieldInvalid => 'This value isn\'t valid.';

  @override
  String get activitySaveSuccess => 'Activity saved.';

  @override
  String get activitySaveError => 'Could not save the activity. Try again.';

  @override
  String get apiaryActivitiesEmpty =>
      'No activities logged for this apiary yet.';

  @override
  String apiaryActivitiesViewAll(int count) {
    return 'View all $count activities';
  }

  @override
  String get activitiesEmpty =>
      'No activities yet. Add your first activity with the button below.';

  @override
  String get newActivityApiaryTitle => 'Which apiary?';

  @override
  String get newActivityApiaryPrompt =>
      'Choose the apiary this activity belongs to.';

  @override
  String get newActivityNoApiaries =>
      'An activity is always recorded at an apiary, and you have none yet. Add your first apiary to get started.';

  @override
  String get activitiesFilterNoResults => 'No activities match your filters.';

  @override
  String get activitiesError => 'Could not load activities.';

  @override
  String get activityFilterTypeLabel => 'Type';

  @override
  String get activityFilterTypeAll => 'All types';

  @override
  String get activityFilterDateRangeLabel => 'Date range';

  @override
  String get activityFilterDateRangeUnset => 'Any date';

  @override
  String activityFilterDateRangeValue(String start, String end) {
    return '$start – $end';
  }

  @override
  String get activityFilterClearAction => 'Clear filters';

  @override
  String get activityPerformedByYou => 'You';

  @override
  String activityPerformedByMember(String id) {
    return 'Member $id';
  }

  @override
  String get activityPerformedByUnknown => 'Unknown';

  @override
  String activityPerformedBySemanticLabel(String who) {
    return 'Performed by: $who';
  }

  @override
  String get activityNoAttributesSummary => 'No additional details';

  @override
  String get activityHeadlineSupersLabel => 'Supers';

  @override
  String activityHeadlineHoneyKgValue(String value) {
    return '$value kg';
  }

  @override
  String get activityHeadlineFeedAmountLabel => 'Amount';

  @override
  String get activityLoadError => 'Could not load the activity.';

  @override
  String get deleteActivity => 'Delete activity';

  @override
  String get activityDeleteSuccess => 'Activity deleted.';

  @override
  String get activityDeleteError => 'Could not delete the activity. Try again.';

  @override
  String get deleteActivityConfirmTitle => 'Delete activity?';

  @override
  String get deleteActivityConfirmMessage =>
      'This permanently deletes this activity. This cannot be undone.';

  @override
  String get deleteActivityConfirmAction => 'Delete';

  @override
  String get deleteActivityCancelAction => 'Cancel';

  @override
  String get addJourney => 'Add journey';

  @override
  String get newJourneyTitle => 'Add journey';

  @override
  String get editJourneyTitle => 'Edit journey';

  @override
  String get journeysEmpty =>
      'No journeys yet. Tap “Add journey” to create one.';

  @override
  String get journeysError => 'Could not load journeys.';

  @override
  String get journeysFilterNoResults => 'No journeys match your filters.';

  @override
  String get journeyFilterTypeLabel => 'Type';

  @override
  String get journeyFilterTypeAll => 'All types';

  @override
  String get journeyFilterStatusLabel => 'Status';

  @override
  String get journeyFilterStatusAll => 'All statuses';

  @override
  String get journeyFilterDateRangeLabel => 'Date range';

  @override
  String get journeyFilterDateRangeUnset => 'Any date';

  @override
  String journeyFilterDateRangeValue(String start, String end) {
    return '$start – $end';
  }

  @override
  String get journeyFilterClearAction => 'Clear filters';

  @override
  String journeyProgressBadge(int done, int planned) {
    return '$done/$planned apiaries visited';
  }

  @override
  String get journeyNameLabel => 'Name';

  @override
  String get journeyNameRequired => 'Name is required.';

  @override
  String get journeyMainActivityTypeLabel => 'Main activity type';

  @override
  String get journeyApiariesLabel => 'Apiaries to visit';

  @override
  String get journeyApiariesNoneAvailable =>
      'No apiaries yet — add one from the Apiaries tab first.';

  @override
  String get journeyApiariesSelectAll => 'Select all';

  @override
  String get journeyApiariesClearAll => 'Clear all';

  @override
  String journeyApiariesSelectedCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count apiaries selected',
      one: '1 apiary selected',
      zero: 'No apiaries selected',
    );
    return '$_temp0';
  }

  @override
  String get journeyDefaultAttributesSectionLabel => 'Defaults for activities';

  @override
  String get journeyDefaultsNotSetOption => 'Not set';

  @override
  String get journeyLoadError => 'Could not load the journey.';

  @override
  String get journeySaveSuccess => 'Journey saved.';

  @override
  String get journeySaveError => 'Could not save the journey. Try again.';

  @override
  String get closeJourneyAction => 'Close journey';

  @override
  String get journeyCloseSuccess => 'Journey closed.';

  @override
  String get journeyCloseError => 'Could not close the journey. Try again.';

  @override
  String get closeJourneyConfirmTitle => 'Close journey?';

  @override
  String get closeJourneyConfirmMessage =>
      'It will be hidden by default when you record an activity. You can reopen it later.';

  @override
  String get closeJourneyCancelAction => 'Cancel';

  @override
  String get reopenJourneyAction => 'Reopen journey';

  @override
  String get journeyReopenSuccess => 'Journey reopened.';

  @override
  String get journeyReopenError => 'Could not reopen the journey. Try again.';

  @override
  String get journeyStatusOpenLabel => 'Open';

  @override
  String get journeyStatusClosedLabel => 'Closed';

  @override
  String journeyStatusSemanticLabel(String label) {
    return 'Status: $label';
  }

  @override
  String get deleteJourney => 'Delete journey';

  @override
  String get journeyDeleteSuccess => 'Journey deleted.';

  @override
  String get journeyDeleteError => 'Could not delete the journey. Try again.';

  @override
  String get deleteJourneyConfirmTitle => 'Delete journey?';

  @override
  String get deleteJourneyConfirmMessage =>
      'This permanently deletes this journey. This cannot be undone.';

  @override
  String get deleteJourneyConfirmAction => 'Delete';

  @override
  String get deleteJourneyCancelAction => 'Cancel';

  @override
  String get journeyAttachmentLabel => 'Journey';

  @override
  String get journeyAttachmentNone => 'No journey attached';

  @override
  String get journeyAttachmentAutoSelectedHint =>
      'Auto-selected — matches this apiary and activity type.';

  @override
  String get journeyAttachmentChangeAction => 'Change';

  @override
  String get journeyAttachmentRemoveAction => 'Remove';

  @override
  String get journeyPickerTitle => 'Choose a journey';

  @override
  String get journeyPickerError => 'Could not load journeys.';

  @override
  String get journeyPickerNoneOption => 'No journey';

  @override
  String get journeyPickerNoOpenMatches =>
      'No open journeys match this apiary and activity type yet.';

  @override
  String get journeyPickerShowHiddenToggle => 'Show hidden journeys';

  @override
  String get journeyPickerShowUnplannedToggle =>
      'Show journeys that didn\'t plan this apiary';

  @override
  String journeyPickerUnplannedOptionSemanticLabel(String name) {
    return '$name, will add this apiary to the plan';
  }

  @override
  String get journeyPickerAddsApiaryBadge => 'Adds apiary';

  @override
  String journeyPickerClosedOptionSemanticLabel(String name) {
    return '$name, closed journey';
  }

  @override
  String get journeyPickerCreateNewAction => 'Add a new journey';

  @override
  String get journeyQuickCreateTitle => 'Add journey';

  @override
  String get journeyQuickCreateCancelAction => 'Cancel';

  @override
  String get closedJourneyConfirmTitle => 'This journey is closed';

  @override
  String closedJourneyConfirmMessage(String journeyName) {
    return '\"$journeyName\" is closed. Add this activity to it anyway?';
  }

  @override
  String get closedJourneyConfirmCancelAction => 'Cancel';

  @override
  String get closedJourneyConfirmAddAction => 'Add anyway';

  @override
  String get journeyRelinkConfirmTitle => 'Change journey attachment?';

  @override
  String journeyRelinkConfirmMessage(
    String oldJourneyName,
    String newJourneyName,
  ) {
    return 'This activity will move from \"$oldJourneyName\" to \"$newJourneyName\".';
  }

  @override
  String get journeyRelinkConfirmCancelAction => 'Cancel';

  @override
  String get journeyRelinkConfirmConfirmAction => 'Confirm';

  @override
  String get journeyStatsSectionTitle => 'Journey stats';

  @override
  String get journeyStatsError => 'Could not load journey stats.';

  @override
  String get journeyStatsApiariesVisitedLabel => 'Apiaries visited';

  @override
  String journeyStatsApiariesVisitedValue(int done, int planned) {
    final intl.NumberFormat doneNumberFormat = intl.NumberFormat.decimalPattern(
      localeName,
    );
    final String doneString = doneNumberFormat.format(done);
    final intl.NumberFormat plannedNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String plannedString = plannedNumberFormat.format(planned);

    return '$doneString/$plannedString';
  }

  @override
  String get journeyStatsHivesHarvestedLabel => 'Hives harvested';

  @override
  String get journeyStatsHoneyCollectedLabel => 'Honey collected';

  @override
  String journeyStatsHoneyCollectedValue(String kg) {
    return '$kg kg';
  }

  @override
  String get journeyStatsAverageSupersLabel => 'Avg. supers/hive';

  @override
  String get journeyStatsAverageSupersNoData => 'No data yet';

  @override
  String journeyStatsMissingLabel(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$countString apiaries still missing',
      one: '1 apiary still missing',
      zero: 'All planned apiaries visited',
    );
    return '$_temp0';
  }

  @override
  String get journeyStatsHivesWorkedLabel => 'Hives worked';

  @override
  String journeyStatsHivesWorkedValue(int worked, String planned) {
    final intl.NumberFormat workedNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String workedString = workedNumberFormat.format(worked);

    return '$workedString/$planned';
  }

  @override
  String get journeyStatsHivesWorkedNoData => '—';

  @override
  String get journeyStatsMoreAction => 'More stats';

  @override
  String get journeyStatsDetailTitle => 'More stats';

  @override
  String get journeyStatsDetailFilterAll => 'All';

  @override
  String get journeyStatsDetailFilterVisited => 'Visited';

  @override
  String get journeyStatsDetailFilterNotVisited => 'Not visited';

  @override
  String get journeyStatsDetailSortLabel => 'Sort by';

  @override
  String get journeyStatsDetailSortName => 'Name';

  @override
  String get journeyStatsDetailSortKgPerHive => 'Kg/hive';

  @override
  String get journeyStatsDetailSortSupersPerHive => 'Supers/hive';

  @override
  String get journeyStatsDetailSortFeedAmount => 'Feed amount';

  @override
  String get journeyStatsDetailSortHivesInvolved => 'Hives involved';

  @override
  String get journeyStatsDetailEmpty => 'No apiaries match the current filter.';

  @override
  String get journeyStatsDetailHiveCountLabel => 'Current hives';

  @override
  String get journeyStatsDetailHoneyKgLabel => 'Honey (kg)';

  @override
  String get journeyStatsDetailSupersLabel => 'Supers';

  @override
  String get journeyStatsDetailKgPerHiveLabel => 'Kg/hive';

  @override
  String get journeyStatsDetailSupersPerHiveLabel => 'Supers/hive';

  @override
  String get journeyStatsDetailFeedAmountLabel => 'Feed amount';

  @override
  String get journeyStatsDetailHivesInvolvedLabel => 'Hives involved';

  @override
  String get journeyStatsDetailNoDataValue => '—';

  @override
  String journeyStatsDetailFeedingSummary(String amount) {
    return 'Total feed amount: $amount';
  }

  @override
  String journeyStatsDetailTreatedSummary(int treated, int planned) {
    final intl.NumberFormat treatedNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String treatedString = treatedNumberFormat.format(treated);
    final intl.NumberFormat plannedNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String plannedString = plannedNumberFormat.format(planned);

    return '$treatedString/$plannedString apiaries treated';
  }

  @override
  String get journeyDetailTitle => 'Journey';

  @override
  String get editJourneyAction => 'Edit journey';

  @override
  String journeyDetailDefaultAttributesLabel(String values) {
    return 'Defaults: $values';
  }

  @override
  String get journeyDetailApiariesTitle => 'Apiaries';

  @override
  String get journeyDetailApiaryNameUnknown => 'Unknown apiary';

  @override
  String get journeyDetailApiaryVisitedBadge => 'Visited';

  @override
  String get journeyDetailApiaryPlannedBadge => 'Planned';

  @override
  String get journeyDetailApiaryNotVisitedYet => 'Not visited yet';

  @override
  String get journeyDetailApiariesEmpty => 'No apiaries in this journey yet.';

  @override
  String get todosEmpty => 'No todos yet.';

  @override
  String get todosFilterNoResults => 'No todos match your filters.';

  @override
  String get todosError => 'Could not load todos.';

  @override
  String get todoFilterStatusLabel => 'Status';

  @override
  String get todoFilterStatusAll => 'All';

  @override
  String get todoFilterStatusOpen => 'Open';

  @override
  String get todoFilterStatusNeedsAttention => 'Needs attention';

  @override
  String get todoFilterStatusOverdue => 'Overdue';

  @override
  String get todoFilterStatusDone => 'Completed';

  @override
  String get todoFilterPriorityLabel => 'Priority';

  @override
  String get todoFilterPriorityAll => 'All priorities';

  @override
  String get todoPriorityLowLabel => 'Low';

  @override
  String get todoPriorityMediumLabel => 'Medium';

  @override
  String get todoPriorityHighLabel => 'High';

  @override
  String get todoFilterDueLabel => 'Due';

  @override
  String get todoFilterDueAny => 'Any date';

  @override
  String get todoFilterDueToday => 'Due today';

  @override
  String get todoFilterDueThisWeek => 'Due this week';

  @override
  String get todoFilterDueThisMonth => 'Due this month';

  @override
  String get todoFilterClearAction => 'Clear filters';

  @override
  String get todoSortFieldLabel => 'Sort by';

  @override
  String get todoSortFieldDueDate => 'Due date';

  @override
  String get todoSortFieldPriority => 'Priority';

  @override
  String get todoSortFieldStatus => 'Status';

  @override
  String get todoSortDirectionAscendingLabel => 'Ascending';

  @override
  String get todoSortDirectionDescendingLabel => 'Descending';

  @override
  String todoSortDirectionAction(String direction) {
    return 'Sort direction: $direction';
  }

  @override
  String todoFilterChipLabel(String label, String value) {
    return '$label: $value';
  }

  @override
  String get todoDueDateUnset => 'No due date';

  @override
  String get todoOverdueBadge => 'Overdue';

  @override
  String todoStatusSemanticLabel(String status) {
    return 'Status: $status';
  }

  @override
  String get addTodo => 'Add todo';

  @override
  String get newTodoTitle => 'Add todo';

  @override
  String get todoDetailTitle => 'Todo';

  @override
  String get editTodoTitle => 'Edit todo';

  @override
  String get editTodoAction => 'Edit todo';

  @override
  String get todoTitleLabel => 'Title';

  @override
  String get todoTitleRequired => 'Title is required.';

  @override
  String get todoDescriptionLabel => 'Description';

  @override
  String get todoDescriptionUnset => 'No description';

  @override
  String get todoDueDateFieldLabel => 'Due date';

  @override
  String get todoDueDateClearAction => 'Clear due date';

  @override
  String get todoPriorityFieldLabel => 'Priority';

  @override
  String get todoAssigneeFieldLabel => 'Assignee';

  @override
  String get todoApiaryFieldLabel => 'Apiary';

  @override
  String get todoAssigneeUnassigned => 'Unassigned';

  @override
  String todoAssigneeUnknown(String id) {
    return 'Member $id';
  }

  @override
  String get todoAssigneeNoneAvailable => 'No members available yet.';

  @override
  String get todoApiaryNone => 'No apiary';

  @override
  String get todoApiaryUnknown => 'Unknown apiary';

  @override
  String get todoDetailFieldsHeader => 'Details';

  @override
  String get todoCompletedAtLabel => 'Completed at';

  @override
  String get todoCompleteAction => 'Mark as complete';

  @override
  String get todoReopenAction => 'Reopen';

  @override
  String get todoCompleteSuccess => 'Todo marked complete.';

  @override
  String get todoCompleteError => 'Could not update the todo. Try again.';

  @override
  String get todoReopenSuccess => 'Todo reopened.';

  @override
  String get todoReopenError => 'Could not update the todo. Try again.';

  @override
  String get todoSaveSuccess => 'Todo saved.';

  @override
  String get todoSaveError => 'Could not save the todo. Try again.';

  @override
  String get todoLoadError => 'Could not load the todo.';

  @override
  String get deleteTodo => 'Delete todo';

  @override
  String get todoDeleteSuccess => 'Todo deleted.';

  @override
  String get todoDeleteError => 'Could not delete the todo. Try again.';

  @override
  String get deleteTodoConfirmTitle => 'Delete todo?';

  @override
  String get deleteTodoConfirmMessage =>
      'This permanently deletes this todo. This cannot be undone.';

  @override
  String get deleteTodoConfirmAction => 'Delete';

  @override
  String get deleteTodoCancelAction => 'Cancel';

  @override
  String get historySectionTitle => 'History';

  @override
  String get historyScreenTitle => 'History';

  @override
  String get historyEmpty => 'No changes recorded yet.';

  @override
  String get historyError => 'Could not load history.';

  @override
  String get historyViewAllAction => 'View all';

  @override
  String get historyEventCreated => 'Created';

  @override
  String get historyEventUpdated => 'Updated';

  @override
  String get historyEventDeleted => 'Deleted';

  @override
  String get historyEventSuperseded => 'Superseded';

  @override
  String get historyEventUnknown => 'Changed';

  @override
  String historyChangedFieldsValue(String fields) {
    return 'Changed: $fields';
  }

  @override
  String get historySupersededDetail =>
      'Replaced by a newer version from another device.';

  @override
  String get historyActorYou => 'You';

  @override
  String historyActorMember(String id) {
    return 'Member $id';
  }

  @override
  String get historyActorUnknown => 'Unknown';

  @override
  String historyEntrySemanticLabel(
    String event,
    String actor,
    String timestamp,
  ) {
    return '$event, $actor, $timestamp';
  }

  @override
  String get historyFieldLocation => 'Location';

  @override
  String get historyFieldActivityType => 'Activity type';

  @override
  String get historyFieldAttributes => 'Details';

  @override
  String get historyFieldApiary => 'Apiary';

  @override
  String get historyFieldStatus => 'Status';

  @override
  String get discardChangesTitle => 'Discard changes?';

  @override
  String get discardChangesMessage =>
      'You have unsaved changes. If you leave now, they will be lost.';

  @override
  String get discardChangesConfirmAction => 'Discard';

  @override
  String get discardChangesCancelAction => 'Keep editing';

  @override
  String notificationTodoDueSoon(String title) {
    return '\"$title\" is due soon.';
  }

  @override
  String notificationTodoOverdue(String title) {
    return '\"$title\" is overdue.';
  }

  @override
  String get notificationSyncCompleted => 'All your changes are synced.';

  @override
  String get homeTasksSectionTitle => 'Todos needing attention';

  @override
  String homeTasksCountLabel(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count todos need attention',
      one: '1 todo needs attention',
    );
    return '$_temp0';
  }

  @override
  String homeTasksViewAllAction(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'View all $count todos',
      one: 'View the todo',
    );
    return '$_temp0';
  }

  @override
  String homeTodoOverdueBadge(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: '$days d late',
      one: '1 d late',
    );
    return '$_temp0';
  }

  @override
  String homeTodoOverdueLabel(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: '$days days overdue',
      one: '1 day overdue',
    );
    return '$_temp0';
  }

  @override
  String get homeTodoDueSoonBadge => 'Soon';

  @override
  String get homeTodoDueSoonLabel => 'Due soon';

  @override
  String get homeJourneysSectionTitle => 'Journeys in progress';

  @override
  String homeJourneysCountLabel(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count journeys in progress',
      one: '1 journey in progress',
    );
    return '$_temp0';
  }

  @override
  String get homeJourneysViewAllAction => 'View all journeys';

  @override
  String get homeApiariesSectionTitle => 'Not visited recently';

  @override
  String homeApiariesCountLabel(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count apiaries not visited recently',
      one: '1 apiary not visited recently',
    );
    return '$_temp0';
  }

  @override
  String get homeApiaryNeverVisitedSubtitle => 'No activity recorded yet';

  @override
  String get homeApiaryNeverVisitedBadge => 'Never';

  @override
  String homeApiaryLastVisitSubtitle(String date) {
    return 'Last visit $date';
  }

  @override
  String homeApiaryStaleBadge(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: '$days d',
      one: '1 d',
    );
    return '$_temp0';
  }

  @override
  String homeApiaryStaleLabel(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: '$days days since the last visit',
      one: '1 day since the last visit',
    );
    return '$_temp0';
  }

  @override
  String get homeFirstRunMessage =>
      'Let\'s set up your first apiary.\n\nOnce you add an apiary and start recording activities, this screen shows what needs your attention.';

  @override
  String get homeFirstRunAction => 'Add your first apiary';

  @override
  String homeAllClearMessage(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'the last $days days',
      one: 'the last day',
    );
    return 'Nothing needs your attention.\n\nNo todo is overdue or due soon, no journey is open, and every apiary has been visited in $_temp0.';
  }

  @override
  String get homeUnavailableMessage =>
      'Couldn\'t read the data stored on this device.\n\nHome can\'t show what needs your attention until that\'s fixed. Try again. If it still fails, reopen the app.';

  @override
  String get homeUnavailableNotice =>
      'Some data couldn\'t be read on this device, so this may be incomplete.';

  @override
  String get toastDetailsAction => 'Details';

  @override
  String get toastDetailsCloseAction => 'Close';

  @override
  String get notFoundTitle => 'Not found';

  @override
  String get notFoundMessage =>
      'The link you followed doesn\'t lead anywhere in the app.\n\nIt may be out of date, or whatever it pointed to may have been deleted. Nothing else has changed — carry on from Home, or from any other area.';

  @override
  String get notFoundHomeAction => 'Go to Home';

  @override
  String get otherVersionTitle => 'Close the other tabs to continue';

  @override
  String get otherVersionBody =>
      'Another tab or window has a different version of BeekeepingIT open. Save what you are doing there and close it, or reload this tab. This tab then opens by itself. Changes you already saved are safe on this device.';

  @override
  String linkKeptSessionTitle(String account) {
    return 'You are signed in as $account';
  }

  @override
  String get linkKeptSessionTitleNoName => 'You are already signed in';

  @override
  String get linkKeptSessionBody =>
      'The link you opened did not change the account in use here. To use another account, sign out and then sign in with it.';

  @override
  String get linkKeptSessionUnsent =>
      'Signing out deletes from this device the changes that were not sent yet.';

  @override
  String get linkKeptSessionContinue => 'Continue';

  @override
  String get errorNetwork =>
      'No connection to the server. Check your internet connection.';

  @override
  String get errorUnauthorized => 'Your session has ended. Sign in again.';

  @override
  String get errorForbidden => 'You do not have permission to do this.';

  @override
  String get errorNotFound => 'This no longer exists.';

  @override
  String get errorConflict =>
      'It was changed in the meantime. Check the current values.';

  @override
  String get errorRateLimited => 'Too many requests. Wait a moment.';

  @override
  String get errorValidation => 'Some values were not accepted. Check them.';

  @override
  String get errorServer => 'The server had a problem. Try again later.';

  @override
  String get errorGeneric => 'Something went wrong. Try again.';

  @override
  String get errorTryAgain => 'Try again.';

  @override
  String get errorRetryAction => 'Try again';

  @override
  String get errorNotOnDevice =>
      'This record is not on this device. It may not have synced yet.';

  @override
  String get profileLoadError => 'Could not load your profile.';

  @override
  String get organizationLoadError => 'Could not load your organisation.';

  @override
  String get stockDeclarationsLoadError => 'Could not load the declarations.';

  @override
  String get todoAssigneeLoadError => 'Could not load the list of members.';

  @override
  String get fieldErrorRequired => 'Fill in this field.';

  @override
  String get fieldErrorTooLong => 'This text is too long.';

  @override
  String get fieldErrorInvalid => 'This value is not valid.';

  @override
  String get invitationAlreadyPending =>
      'That person already has a pending invitation.';

  @override
  String get invitationOrganizationGone =>
      'You may no longer belong to this organisation.';

  @override
  String get invitationGone => 'This invitation is no longer available.';

  @override
  String get invitationResendRefused =>
      'It may have been answered already, or sent too many times. If it is still pending, revoke it and invite again.';

  @override
  String get invitationRateLimited =>
      'No more invitation emails can be sent right now. Try again later.';

  @override
  String get invitationUnconfirmed =>
      'We could not confirm whether the invitation was sent. Check the list.';

  @override
  String get invitationUnconfirmedOffline =>
      'No connection to the server. We could not confirm whether the invitation was sent.';

  @override
  String get invitationAdminOnly => 'Only an admin can do this.';

  @override
  String get membersRevokeError => 'Could not revoke the invitation.';

  @override
  String get membersLoadMoreError => 'Could not load more.';

  @override
  String get membersUnknownValue => 'Unknown';

  @override
  String get organizationEmailUnconfirmed =>
      'Check that your email address is confirmed, then try again.';

  @override
  String get organizationAlreadyMember =>
      'You already belong to an organisation.';

  @override
  String get exportTitle => 'Export data';

  @override
  String get exportIntro =>
      'A copy of your organisation\'s data: apiaries and their hive counts, activities, journeys, stock declarations, and the organisation\'s name and registration number. Deleted apiaries and journeys are included, marked as deleted.';

  @override
  String get exportNotIncluded =>
      'Not included: todos, members, who did each activity, and the change history.';

  @override
  String get exportZipNote =>
      'The file is a zip. The CSV tables inside it open with a spreadsheet app.';

  @override
  String get exportFormatCsv => 'CSV: tables for a spreadsheet';

  @override
  String get exportFormatJson => 'JSON: data for other programs';

  @override
  String exportUnsent(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          '$count changes on this device are not sent yet and will not be in the file.',
      one: '1 change on this device is not sent yet and will not be in the file.',
    );
    return '$_temp0';
  }

  @override
  String get exportUnchecked =>
      'Could not check for changes on this device that have not reached the server. If there are any, they will not be in the file.';

  @override
  String exportRefused(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count changes were rejected and will not be in the file.',
      one: '1 change was rejected and will not be in the file.',
    );
    return '$_temp0';
  }

  @override
  String get exportButton => 'Export';

  @override
  String get exportBusy => 'Preparing the file';

  @override
  String get exportSaveButton => 'Save file';

  @override
  String exportReady(String name) {
    return 'The file $name is ready.';
  }

  @override
  String get exportCheckFile =>
      'Check that the file is there, for example in Downloads or Files.';

  @override
  String get exportFailed => 'Could not export.';

  @override
  String get exportOrganizationChanged =>
      'Your organisation changed, so nothing was exported.';

  @override
  String get exportSaveFailed => 'Could not save the file. Try again.';

  @override
  String get leaveOrganizationButton => 'Leave organisation';

  @override
  String leaveBody(String name) {
    return 'You will lose access to $name. Its data is removed from this device.';
  }

  @override
  String get leaveConfirmButton => 'Leave';

  @override
  String get leaveHandOverFirst =>
      'You are the only admin. Make another member an admin before you leave.';

  @override
  String leaveDeletesTitle(String name) {
    return 'Leaving deletes $name';
  }

  @override
  String get leaveDeletesBody =>
      'You are the only member. Leaving deletes the organisation and all its data: nobody can reach it from that moment and it is erased within a day. Copies in backups are kept until they expire. This cannot be undone.';

  @override
  String get leaveDeletesRecords =>
      'Keeping the records that the law requires is your responsibility. Export your data first.';

  @override
  String get leaveDeletesTick => 'I understand that this cannot be undone';

  @override
  String get leaveDeleteButton => 'Delete organisation and leave';

  @override
  String get leaveOffline => 'You need a connection to leave.';

  @override
  String get leaveCouldNotCheck => 'Could not check what leaving would do.';

  @override
  String leaveUnsent(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count changes on this device have not been sent yet.',
      one: '1 change on this device has not been sent yet.',
    );
    return '$_temp0';
  }

  @override
  String leaveRefused(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count changes were rejected and are only on this device.',
      one: '1 change was rejected and is only on this device.',
    );
    return '$_temp0';
  }

  @override
  String get leaveUnchecked =>
      'Could not check for changes on this device that have not been sent.';

  @override
  String get leaveDiscardConfirm =>
      'Changes that were not sent exist only on this device. They cannot be recovered.';

  @override
  String get leaveDiscardNotExported =>
      'What exists only here is not in the export.';

  @override
  String get leaveDiscardButton => 'Leave and discard them';

  @override
  String get leaveCancelButton => 'Cancel';

  @override
  String get leaveOtherDevices =>
      'Changes on other devices that were not sent will be lost.';

  @override
  String get leaveOutcomeChanged =>
      'Something changed in the organisation. Check again.';

  @override
  String get leaveError => 'Could not leave the organisation.';

  @override
  String get leaveUnconfirmed =>
      'We could not confirm whether you left. Changes made now may be lost.';

  @override
  String leaveDone(String name) {
    return 'You left $name.';
  }

  @override
  String leaveDeletedDone(String name) {
    return 'You deleted $name.';
  }

  @override
  String invitationCardTitle(String name) {
    return 'You have been invited to $name';
  }

  @override
  String get invitationCardButton => 'See invitation';

  @override
  String invitationJoinButton(String name) {
    return 'Join $name';
  }

  @override
  String switchBody(String oldName, String newName) {
    return 'Joining $newName means leaving $oldName.';
  }

  @override
  String switchButton(String oldName, String newName) {
    return 'Leave $oldName and join $newName';
  }

  @override
  String switchDeleteButton(String oldName, String newName) {
    return 'Delete $oldName and join $newName';
  }

  @override
  String get switchError => 'Could not join the organisation.';

  @override
  String get switchUnconfirmed =>
      'We could not confirm whether you joined. Changes made now may be lost.';

  @override
  String switchDone(String name) {
    return 'You joined $name.';
  }

  @override
  String get organizationTooManyDeletions =>
      'Organisations you deleted are still being erased. Try again tomorrow.';

  @override
  String removedChangesTitle(String name) {
    return 'You no longer belong to $name.';
  }

  @override
  String get removedChangesTitleNoName =>
      'You no longer belong to your previous organisation.';

  @override
  String removedChangesBody(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count unsent changes on this device were removed.',
      one: '1 unsent change on this device was removed.',
    );
    return '$_temp0';
  }

  @override
  String get removedChangesBodyUnknown =>
      'Unsent changes on this device may have been removed.';

  @override
  String get leaveDeleteDiscardButton => 'Delete organisation and discard them';

  @override
  String get switchOffline => 'You need a connection to join.';

  @override
  String get joinUnconfirmed => 'We could not confirm whether you joined.';
}

/// The translations for English, as used in the United Kingdom (`en_GB`).
class AppLocalizationsEnGb extends AppLocalizationsEn {
  AppLocalizationsEnGb() : super('en_GB');
}
