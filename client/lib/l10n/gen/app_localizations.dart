import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart' show GlobalMaterialLocalizations;
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_pt.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'gen/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegates.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        ...GlobalMaterialLocalizations.delegates,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('en', 'GB'),
    Locale('pt'),
    Locale('pt', 'PT'),
  ];

  /// App title, shown in the browser tab and app switcher
  ///
  /// In en, this message translates to:
  /// **'BeekeepingIT'**
  String get appTitle;

  /// Screen-reader label for the brand mark (the Melargil bee, #686) — an image with no text of its own, so it is announced by what it stands for rather than described
  ///
  /// In en, this message translates to:
  /// **'BeekeepingIT logo'**
  String get appLogoLabel;

  /// Screen-reader label for the product logo (#1079): the two names it shows
  ///
  /// In en, this message translates to:
  /// **'BeekeepingIT by Melargil'**
  String get brandLogoLabel;

  /// Shown under the logo in place of a part of the app that failed (#1079)
  ///
  /// In en, this message translates to:
  /// **'Something went wrong.'**
  String get crashMessage;

  /// Text above the login actions. Deliberately says nothing about creating an account: since #647 the screen carries its own "Create account" action, so the instructional workaround copy that told a new user to tap "Sign in" and find the provider's "Sign up" link is gone
  ///
  /// In en, this message translates to:
  /// **'Sign in to manage your apiaries.'**
  String get loginPrompt;

  /// Primary login action — starts the OIDC redirect to the identity provider
  ///
  /// In en, this message translates to:
  /// **'Sign in'**
  String get loginButton;

  /// Federated sign-in action (#363) next to "Sign in". Starts the same OIDC redirect with the beekeepingit_idp=google hint, so the identity provider sends the user straight to Google instead of showing its own login form
  ///
  /// In en, this message translates to:
  /// **'Continue with Google'**
  String get loginWithGoogleButton;

  /// The login screen's second entry point (#647, FR-ONB-1), secondary emphasis next to the primary "Sign in". Starts the same OIDC authorize request and sends the browser to the provider's self-service enrolment entry point (OIDC_REGISTRATION_URL), which returns to that pending request once the account exists
  ///
  /// In en, this message translates to:
  /// **'Create account'**
  String get loginCreateAccountButton;

  /// Full-screen progress message from the press of "Sign out" until the browser has left for the identity provider (#1106)
  ///
  /// In en, this message translates to:
  /// **'Signing out'**
  String get leavingSigningOut;

  /// Full-screen progress message while the browser leaves to sign in again, after an emailed link opened in another tab (#1105)
  ///
  /// In en, this message translates to:
  /// **'Signing you in'**
  String get leavingSigningIn;

  /// Spoken label of the pressed sign-in page button while the app is working on it (#1108). {action} is the button's own label
  ///
  /// In en, this message translates to:
  /// **'{action}, please wait'**
  String loginActionBusy(String action);

  /// Shown on the login screen when starting sign-in fails (e.g. OIDC discovery unreachable while offline); tapping "Sign in" again retries
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t sign in — check your connection and try again.'**
  String get loginError;

  /// Shown on the login screen after signing out without a connection, until the server confirms that the signed-out session's stored credential has been revoked (#830)
  ///
  /// In en, this message translates to:
  /// **'You\'re signed out on this device, but its saved access couldn\'t be cancelled on the server yet. Open the app again when you\'re online to finish.'**
  String get loginRevocationPending;

  /// Sign-out action in the app bar
  ///
  /// In en, this message translates to:
  /// **'Sign out'**
  String get logout;

  /// Apiaries list screen app bar title
  ///
  /// In en, this message translates to:
  /// **'Apiaries'**
  String get apiariesTitle;

  /// Empty state on the apiaries list. Describes the action instead of naming a control (#636, FR-UX-1): the Apiaries tab has two quick actions (#52), so the shell collapses them behind the “Actions” speed dial (#347) — “Add apiary” is not a label the user can see until that toggle is expanded.
  ///
  /// In en, this message translates to:
  /// **'No apiaries yet. Add your first apiary to get started.'**
  String get apiariesEmpty;

  /// Error state on the apiaries list
  ///
  /// In en, this message translates to:
  /// **'Could not load apiaries.'**
  String get apiariesError;

  /// Floating action button to create an apiary
  ///
  /// In en, this message translates to:
  /// **'Add apiary'**
  String get addApiary;

  /// Label for the single expandable quick-actions button (FR-UX-2) that, when tapped, reveals the contextual actions available on the current screen; also its screen-reader name, whose expanded/collapsed state is announced.
  ///
  /// In en, this message translates to:
  /// **'Actions'**
  String get actionsMenuLabel;

  /// Hive count subtitle on a list row. decimalPattern groups the number for the active locale (#624, NFR-I18N-1) — `999.999.999 colmeias` in pt, `999,999,999 hives` in en, instead of a raw run of digits in both
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No hives} =1{1 hive} other{{count} hives}}'**
  String hiveCountValue(int count);

  /// Supers counter value badge on the apiary detail screen (#346, D-20). Locale-grouped like hiveCountValue (#624)
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No supers} =1{1 super} other{{count} supers}}'**
  String superCountValue(int count);

  /// The name of the hive counter type, used by the detail screen's add-counter picker and inline value editor (#346)
  ///
  /// In en, this message translates to:
  /// **'Hives'**
  String get counterTypeHiveLabel;

  /// The name of the supers counter type, used by the detail screen's add-counter picker and inline value editor (#346)
  ///
  /// In en, this message translates to:
  /// **'Supers'**
  String get counterTypeSuperLabel;

  /// Empty-hive counter value badge on the apiary detail screen (#392). Locale-grouped like hiveCountValue (#624)
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No empty hives} =1{1 empty hive} other{{count} empty hives}}'**
  String emptyHiveCountValue(int count);

  /// Swarm counter value badge on the apiary detail screen (#392). Locale-grouped like hiveCountValue (#624)
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No swarms} =1{1 swarm} other{{count} swarms}}'**
  String swarmCountValue(int count);

  /// The name of the empty-hive counter type, used by the detail screen's add-counter picker and inline value editor (#392)
  ///
  /// In en, this message translates to:
  /// **'Empty hives'**
  String get counterTypeEmptyHiveLabel;

  /// The name of the swarm counter type, used by the detail screen's add-counter picker and inline value editor (#392)
  ///
  /// In en, this message translates to:
  /// **'Swarms'**
  String get counterTypeSwarmLabel;

  /// Button on the apiary detail screen that opens the add-counter type picker (#346)
  ///
  /// In en, this message translates to:
  /// **'Add counter'**
  String get apiaryAddCounterAction;

  /// Title of the add-counter type picker sheet on the apiary detail screen (#346)
  ///
  /// In en, this message translates to:
  /// **'Add a counter'**
  String get apiaryAddCounterTitle;

  /// Empty state in the add-counter picker when the apiary already has a counter of every known type (#346)
  ///
  /// In en, this message translates to:
  /// **'Every counter type is already here.'**
  String get apiaryNoCountersToAdd;

  /// Accessibility label for the minus button in the inline counter value editor (#346)
  ///
  /// In en, this message translates to:
  /// **'Decrease'**
  String get counterDecrementLabel;

  /// Accessibility label for the plus button in the inline counter value editor (#346)
  ///
  /// In en, this message translates to:
  /// **'Increase'**
  String get counterIncrementLabel;

  /// Create form app bar title
  ///
  /// In en, this message translates to:
  /// **'Add apiary'**
  String get newApiaryTitle;

  /// Edit form app bar title
  ///
  /// In en, this message translates to:
  /// **'Edit apiary'**
  String get editApiaryTitle;

  /// Apiary name field label
  ///
  /// In en, this message translates to:
  /// **'Name'**
  String get apiaryNameLabel;

  /// Validation message for an empty apiary name
  ///
  /// In en, this message translates to:
  /// **'Enter a name.'**
  String get apiaryNameRequired;

  /// Hive count field label
  ///
  /// In en, this message translates to:
  /// **'Number of hives'**
  String get hiveCountLabel;

  /// Validation message for an invalid hive count
  ///
  /// In en, this message translates to:
  /// **'Enter a number of 0 or more.'**
  String get hiveCountInvalid;

  /// Save the apiary form
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get saveButton;

  /// Delete an apiary from the edit form
  ///
  /// In en, this message translates to:
  /// **'Delete apiary'**
  String get deleteApiary;

  /// Profile screen app bar title
  ///
  /// In en, this message translates to:
  /// **'Your profile'**
  String get profileTitle;

  /// Intro text shown when the profile is not yet complete
  ///
  /// In en, this message translates to:
  /// **'Tell us a bit about yourself to get started.'**
  String get profileOnboardingIntro;

  /// Profile name field label
  ///
  /// In en, this message translates to:
  /// **'Name'**
  String get profileNameLabel;

  /// Validation message for an empty profile name
  ///
  /// In en, this message translates to:
  /// **'Enter your name.'**
  String get profileNameRequired;

  /// Profile email field label
  ///
  /// In en, this message translates to:
  /// **'Email'**
  String get profileEmailLabel;

  /// Validation message for an empty profile email
  ///
  /// In en, this message translates to:
  /// **'Enter your email.'**
  String get profileEmailRequired;

  /// Validation message for a malformed profile email
  ///
  /// In en, this message translates to:
  /// **'Enter a valid email address.'**
  String get profileEmailInvalid;

  /// Profile locale picker label
  ///
  /// In en, this message translates to:
  /// **'Preferred language'**
  String get profileLocaleLabel;

  /// Submit button on the profile form
  ///
  /// In en, this message translates to:
  /// **'Save profile'**
  String get profileSaveButton;

  /// Snackbar shown after a successful profile save
  ///
  /// In en, this message translates to:
  /// **'Profile saved.'**
  String get profileSaveSuccess;

  /// Error shown after a failed profile save that isn't a field-level validation error
  ///
  /// In en, this message translates to:
  /// **'Could not save your profile.'**
  String get profileSaveError;

  /// Label for the read-only account email on the profile screen.
  ///
  /// In en, this message translates to:
  /// **'Account email'**
  String get profileAccountEmailLabel;

  /// Explains that the account email is owned by the identity provider.
  ///
  /// In en, this message translates to:
  /// **'This is the email you signed in with. Change it on your account page, in a new tab.'**
  String get profileAccountEmailHint;

  /// Opens the identity provider account page in a new tab.
  ///
  /// In en, this message translates to:
  /// **'Manage account'**
  String get profileManageAccountButton;

  /// Screen-reader label for the read-only account email value.
  ///
  /// In en, this message translates to:
  /// **'Account email: {email}'**
  String profileAccountEmailSemantics(String email);

  /// Organization creation screen app bar title
  ///
  /// In en, this message translates to:
  /// **'Your organisation'**
  String get organizationTitle;

  /// Intro text shown when the user has no organization yet
  ///
  /// In en, this message translates to:
  /// **'Create your organisation to start managing apiaries.'**
  String get organizationOnboardingIntro;

  /// Organization name field label
  ///
  /// In en, this message translates to:
  /// **'Organisation name'**
  String get organizationNameLabel;

  /// Validation message for an empty organization name
  ///
  /// In en, this message translates to:
  /// **'Enter an organisation name.'**
  String get organizationNameRequired;

  /// Organization address field label
  ///
  /// In en, this message translates to:
  /// **'Address (optional)'**
  String get organizationAddressLabel;

  /// Submit button on the organization creation form
  ///
  /// In en, this message translates to:
  /// **'Create organisation'**
  String get organizationSaveButton;

  /// Snackbar shown after successfully creating an organization
  ///
  /// In en, this message translates to:
  /// **'Organisation created.'**
  String get organizationSaveSuccess;

  /// Error shown after a failed organization save that isn't a field-level validation error
  ///
  /// In en, this message translates to:
  /// **'Could not create your organisation.'**
  String get organizationSaveError;

  /// Title of the waiting-for-an-invitation onboarding screen.
  ///
  /// In en, this message translates to:
  /// **'Join an organisation'**
  String get organizationWaitingTitle;

  /// Explains that creating an organization is not required when an invitation is expected.
  ///
  /// In en, this message translates to:
  /// **'If someone is inviting you to their organisation, you don\'t need to create one. Check again once the invitation has been sent.'**
  String get organizationWaitingIntro;

  /// Tells the user which address the invitation must target.
  ///
  /// In en, this message translates to:
  /// **'The invitation must be sent to the email you signed in with. Ask the organisation\'s admin to invite that address.'**
  String get organizationWaitingHint;

  /// Re-checks whether a pending invitation has arrived.
  ///
  /// In en, this message translates to:
  /// **'Check again'**
  String get organizationWaitingCheckButton;

  /// Screen-reader label while the check is in flight.
  ///
  /// In en, this message translates to:
  /// **'Checking for an invitation'**
  String get organizationWaitingChecking;

  /// Shown when a check finds no pending invitation.
  ///
  /// In en, this message translates to:
  /// **'No invitation yet. Try again in a moment, or create your own organisation.'**
  String get organizationWaitingStillNone;

  /// Fixed error message for a failed check - never shows the raw exception.
  ///
  /// In en, this message translates to:
  /// **'Could not check for an invitation right now. Try again.'**
  String get organizationWaitingCheckError;

  /// Leaves the waiting screen for the create-organization form.
  ///
  /// In en, this message translates to:
  /// **'Create an organisation instead'**
  String get organizationWaitingCreateInsteadButton;

  /// Leaves the create form for the waiting screen.
  ///
  /// In en, this message translates to:
  /// **'I\'m waiting for an invitation'**
  String get organizationJoinInsteadButton;

  /// Members/invitations management screen app bar title
  ///
  /// In en, this message translates to:
  /// **'Members & invitations'**
  String get membersTitle;

  /// Error state on the members screen
  ///
  /// In en, this message translates to:
  /// **'Could not load members.'**
  String get membersLoadError;

  /// Invite-by-email field label
  ///
  /// In en, this message translates to:
  /// **'Email to invite'**
  String get membersInviteEmailLabel;

  /// Validation message for an empty invite email
  ///
  /// In en, this message translates to:
  /// **'Enter an email address.'**
  String get membersInviteEmailRequired;

  /// Validation message for a malformed invite email
  ///
  /// In en, this message translates to:
  /// **'Enter a valid email address.'**
  String get membersInviteEmailInvalid;

  /// Submit button to send an invitation
  ///
  /// In en, this message translates to:
  /// **'Invite'**
  String get membersInviteButton;

  /// Snackbar shown after successfully sending an invitation
  ///
  /// In en, this message translates to:
  /// **'Invitation sent.'**
  String get membersInviteSuccess;

  /// Error shown after a failed invite/revoke action that isn't a field-level validation error
  ///
  /// In en, this message translates to:
  /// **'Could not send the invitation.'**
  String get membersInviteError;

  /// Heading above the members list
  ///
  /// In en, this message translates to:
  /// **'Members'**
  String get membersSectionTitle;

  /// Empty state for the members list
  ///
  /// In en, this message translates to:
  /// **'No members yet.'**
  String get membersEmpty;

  /// Heading above the invitations list
  ///
  /// In en, this message translates to:
  /// **'Invitations'**
  String get invitationsSectionTitle;

  /// Empty state for the invitations list
  ///
  /// In en, this message translates to:
  /// **'No invitations yet.'**
  String get invitationsEmpty;

  /// Tooltip/action to revoke a pending invitation
  ///
  /// In en, this message translates to:
  /// **'Revoke invitation'**
  String get membersRevokeButton;

  /// Snackbar shown after successfully revoking an invitation
  ///
  /// In en, this message translates to:
  /// **'Invitation revoked.'**
  String get membersRevokeSuccess;

  /// Members-list title for a member the org roster has no display name for (#582) — an account created before profile seeding (#572), a member who has not completed the FR-ONB-1 profile gate yet, or the offline / pre-first-fetch case. Mirrors activityPerformedByMember/todoAssigneeUnknown/historyActorMember; {id} is a short trailing fragment of the internal user id, never the full 36-character id.
  ///
  /// In en, this message translates to:
  /// **'Member {id}'**
  String memberNameFallback(String id);

  /// Localized label for the 'admin' member/invitation role (organizations migration 00001/00002: role IN ('admin', 'user'))
  ///
  /// In en, this message translates to:
  /// **'Admin'**
  String get memberRoleAdmin;

  /// Localized label for the 'user' member/invitation role
  ///
  /// In en, this message translates to:
  /// **'Member'**
  String get memberRoleUser;

  /// Localized label for a membership's 'active' status (organizations migration 00001: status IN ('active', 'invited', 'removed'))
  ///
  /// In en, this message translates to:
  /// **'Active'**
  String get memberStatusActive;

  /// Localized label for a membership's 'invited' status
  ///
  /// In en, this message translates to:
  /// **'Invited'**
  String get memberStatusInvited;

  /// Localized label for a membership's 'removed' status
  ///
  /// In en, this message translates to:
  /// **'Removed'**
  String get memberStatusRemoved;

  /// Localized label for an invitation's 'pending' status (organizations migration 00002: status IN ('pending', 'accepted', 'expired', 'revoked'))
  ///
  /// In en, this message translates to:
  /// **'Pending'**
  String get invitationStatusPending;

  /// Localized label for an invitation's 'accepted' status
  ///
  /// In en, this message translates to:
  /// **'Accepted'**
  String get invitationStatusAccepted;

  /// Localized label for an invitation's 'expired' status
  ///
  /// In en, this message translates to:
  /// **'Expired'**
  String get invitationStatusExpired;

  /// Localized label for an invitation's 'revoked' status
  ///
  /// In en, this message translates to:
  /// **'Revoked'**
  String get invitationStatusRevoked;

  /// Invitation state (#641) when the invitation exists but its email attempt has not been recorded as finished — deliberately not 'Pending', which claims the email was delivered
  ///
  /// In en, this message translates to:
  /// **'Sending'**
  String get invitationDeliverySending;

  /// Invitation state (#641) when the invitation email failed to send (delivery_status 'failed'); the reason follows on its own line
  ///
  /// In en, this message translates to:
  /// **'Not sent'**
  String get invitationDeliveryFailed;

  /// Explanation for the 'not_configured' delivery_error code (#641) — no SMTP relay is provisioned here (#417)
  ///
  /// In en, this message translates to:
  /// **'Sending email is not set up yet.'**
  String get invitationDeliveryErrorNotConfigured;

  /// Explanation for the 'rejected' delivery_error code (#641)
  ///
  /// In en, this message translates to:
  /// **'The email was refused. Check the address.'**
  String get invitationDeliveryErrorRejected;

  /// Explanation for the 'relay_unavailable' delivery_error code (#641)
  ///
  /// In en, this message translates to:
  /// **'The email could not be sent. Try again later.'**
  String get invitationDeliveryErrorRelayUnavailable;

  /// Explanation for the 'render_failed' delivery_error code (#641)
  ///
  /// In en, this message translates to:
  /// **'The invitation email could not be prepared.'**
  String get invitationDeliveryErrorRenderFailed;

  /// Explanation for the 'never_sent' delivery_error code (#641) — written by migration 00008's backfill for invitations created before the send path existed
  ///
  /// In en, this message translates to:
  /// **'This invitation was created before invitations were emailed. Send it now.'**
  String get invitationDeliveryErrorNeverSent;

  /// Fallback explanation for a delivery_error code this client version does not know (#641)
  ///
  /// In en, this message translates to:
  /// **'The email could not be sent.'**
  String get invitationDeliveryErrorUnknown;

  /// Tooltip/action to retry the invitation email (#641)
  ///
  /// In en, this message translates to:
  /// **'Send the invitation again'**
  String get membersResendButton;

  /// Snackbar after a resend attempt that actually delivered (#641)
  ///
  /// In en, this message translates to:
  /// **'Invitation email sent.'**
  String get membersResendSuccess;

  /// Snackbar after a resend attempt that failed again (#641) — says so plainly instead of implying success
  ///
  /// In en, this message translates to:
  /// **'Still could not send it: {reason}'**
  String membersResendStillFailing(String reason);

  /// Snackbar after creating an invitation whose email failed (#641) — the invitation exists, so this is not an error, but it must not claim the email went out
  ///
  /// In en, this message translates to:
  /// **'Invitation created, but the email could not be sent: {reason}'**
  String membersInviteCreatedNotSent(String reason);

  /// Action to fetch the next cursor-paginated page of members/invitations (server: limit/cursor/page.next_cursor)
  ///
  /// In en, this message translates to:
  /// **'Load more'**
  String get membersLoadMoreButton;

  /// Admin-only action on the account screen, linking to the members/invitations screen (#172, relocated from the apiaries app bar by #197)
  ///
  /// In en, this message translates to:
  /// **'Manage members'**
  String get manageMembers;

  /// Account settings screen app bar title
  ///
  /// In en, this message translates to:
  /// **'Account settings'**
  String get accountTitle;

  /// Heading above the profile fields on the account settings screen
  ///
  /// In en, this message translates to:
  /// **'Profile'**
  String get accountProfileSectionTitle;

  /// Heading above the change-password action on the account settings screen
  ///
  /// In en, this message translates to:
  /// **'Security'**
  String get accountSecuritySectionTitle;

  /// Explanatory text above the change-password button
  ///
  /// In en, this message translates to:
  /// **'You change your password on your account page, in a new tab.'**
  String get accountChangePasswordHint;

  /// Button that opens the identity provider's account page to change password
  ///
  /// In en, this message translates to:
  /// **'Change password'**
  String get accountChangePasswordButton;

  /// Explanatory text above the two-step verification button. 'Enroll', 'TOTP Device', 'WebAuthn device' and 'Static Token' are the labels on the identity provider's page: keep them as they are.
  ///
  /// In en, this message translates to:
  /// **'Asks for a second step when you sign in, with an authenticator app or a passkey. On your account page, in a new tab, choose Enroll, then TOTP Device for an app or WebAuthn device for a passkey. To turn it off, delete every device listed there, Static Token (the recovery codes) included.'**
  String get accountTwoStepHint;

  /// Button that opens the sign-in methods of the identity provider's account page, to set up or remove a second step
  ///
  /// In en, this message translates to:
  /// **'Two-step verification'**
  String get accountTwoStepButton;

  /// Heading above the admin-only organization actions (manage members) on the account settings screen
  ///
  /// In en, this message translates to:
  /// **'Organisation'**
  String get accountOrganizationSectionTitle;

  /// Activities tab label and screen title (bottom nav, #197)
  ///
  /// In en, this message translates to:
  /// **'Activities'**
  String get activitiesTitle;

  /// Home tab label and screen title — the centre tab of the bottom nav, replacing the Assistant placeholder (#658, D-35, FR-UX-2)
  ///
  /// In en, this message translates to:
  /// **'Home'**
  String get homeTitle;

  /// Journeys tab label and screen title (bottom nav, #197)
  ///
  /// In en, this message translates to:
  /// **'Journeys'**
  String get journeysTitle;

  /// Todos tab label and screen title (bottom nav, #197)
  ///
  /// In en, this message translates to:
  /// **'Todos'**
  String get todosTitle;

  /// App-shell header sync-status pill label when connected (#197; real connectivity wiring is #58 — currently a fixed stub)
  ///
  /// In en, this message translates to:
  /// **'Online'**
  String get syncStatusOnline;

  /// App-shell header sync-status pill label when disconnected with nothing pending (#197)
  ///
  /// In en, this message translates to:
  /// **'Offline'**
  String get syncStatusOffline;

  /// App-shell header sync-status pill label when disconnected with pending local changes (#197)
  ///
  /// In en, this message translates to:
  /// **'Offline · {count}'**
  String syncStatusOfflinePending(int count);

  /// Screen-reader label for the header sync-status pill (#197)
  ///
  /// In en, this message translates to:
  /// **'Sync status: {label}. Opens sync settings.'**
  String syncStatusSemanticLabel(String label);

  /// Offline banner shown below the app-shell header with the pending-change count (#197; real pending-count wiring is #58)
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No connection — changes are saved locally.} =1{No connection — changes are saved locally (1 to sync).} other{No connection — changes are saved locally ({count} to sync).}}'**
  String offlineBannerMessage(int count);

  /// Toast shown after successfully creating or updating an apiary (#197)
  ///
  /// In en, this message translates to:
  /// **'Apiary saved.'**
  String get apiarySaveSuccess;

  /// Toast shown after successfully deleting an apiary (#197)
  ///
  /// In en, this message translates to:
  /// **'Apiary deleted.'**
  String get apiaryDeleteSuccess;

  /// Toast shown after a failed apiary create/update — resets the form's busy state rather than leaving an indefinite spinner
  ///
  /// In en, this message translates to:
  /// **'Could not save the apiary. Try again.'**
  String get apiarySaveError;

  /// Toast shown after a failed apiary delete — resets the form's busy state rather than leaving an indefinite spinner
  ///
  /// In en, this message translates to:
  /// **'Could not delete the apiary. Try again.'**
  String get apiaryDeleteError;

  /// Toast shown when the edit form's initial load of the existing apiary fails — resets the form's busy state rather than leaving an indefinite spinner
  ///
  /// In en, this message translates to:
  /// **'Could not load the apiary.'**
  String get apiaryLoadError;

  /// No description provided for @apiaryCountersLoadError.
  ///
  /// In en, this message translates to:
  /// **'Could not load the counters.'**
  String get apiaryCountersLoadError;

  /// Placeholder text in the apiaries list search field (FR-AP-6, #36)
  ///
  /// In en, this message translates to:
  /// **'Search apiaries by name'**
  String get apiariesSearchHint;

  /// Button at the end of Account that lists the licences of what the app is built from, and the title of that screen while it loads (#1088)
  ///
  /// In en, this message translates to:
  /// **'Licences'**
  String get accountLicencesButton;

  /// Shown when the licence list cannot be fetched, for example with no signal (#1088)
  ///
  /// In en, this message translates to:
  /// **'Could not load the licences.'**
  String get licencesLoadError;

  /// Tooltip of the button that empties the apiary search field (#1080)
  ///
  /// In en, this message translates to:
  /// **'Clear search'**
  String get apiariesSearchClearAction;

  /// Empty state shown when a search query matches no apiaries (FR-AP-6, #36)
  ///
  /// In en, this message translates to:
  /// **'No apiaries match your search.'**
  String get apiariesSearchNoResults;

  /// Fallback-order banner when device location services are disabled (FR-AP-2, #33)
  ///
  /// In en, this message translates to:
  /// **'Location services are off — showing apiaries by name.'**
  String get apiariesLocationServicesDisabled;

  /// Fallback-order banner when location permission was denied (FR-AP-2, #33)
  ///
  /// In en, this message translates to:
  /// **'Location access denied — showing apiaries by name.'**
  String get apiariesLocationPermissionDenied;

  /// Fallback-order banner when the device location couldn't be determined for another reason (FR-AP-2, #33)
  ///
  /// In en, this message translates to:
  /// **'Location unavailable — showing apiaries by name.'**
  String get apiariesLocationUnavailable;

  /// Retry action on the location-fallback banner (FR-AP-2, #33)
  ///
  /// In en, this message translates to:
  /// **'Try again'**
  String get apiariesLocationRetry;

  /// Semantic label for the list/map segmented toggle as a group (FR-AP-4, #35)
  ///
  /// In en, this message translates to:
  /// **'Apiaries view'**
  String get apiariesViewToggleLabel;

  /// Tooltip/semantic label for the list segment of the list/map toggle (FR-AP-4, #35)
  ///
  /// In en, this message translates to:
  /// **'List view'**
  String get apiariesViewListAction;

  /// Tooltip/semantic label for the map segment of the list/map toggle (FR-AP-4, #35)
  ///
  /// In en, this message translates to:
  /// **'Map view'**
  String get apiariesViewMapAction;

  /// App-shell header sync-status pill label while an upload/download is in flight (#58)
  ///
  /// In en, this message translates to:
  /// **'Syncing…'**
  String get syncStatusSyncing;

  /// App-shell header sync-status pill / account screen status label while the connection-quality gate is backing off after a failed probe (FR-OF-3, sync.md §7.1, #55)
  ///
  /// In en, this message translates to:
  /// **'Waiting for better signal'**
  String get syncStatusWaitingForSignal;

  /// App-shell header sync-status pill label when the last upload/download attempt errored and PowerSync is waiting to retry (SyncStatus.hasError) — distinct from merely offline, so a beekeeper whose uploads keep failing isn't shown the same pill as someone who simply has no signal
  ///
  /// In en, this message translates to:
  /// **'Sync error'**
  String get syncStatusError;

  /// Shown below the app-shell header instead of the normal offline message when the last sync attempt errored (SyncStatus.hasError)
  ///
  /// In en, this message translates to:
  /// **'Some changes couldn\'t sync yet — retrying.'**
  String get offlineBannerErrorMessage;

  /// Non-blocking toast shown when an offline edit lost a last-write-wins conflict (sync.md §4.2/§8, D-12 notify-and-fix, #58)
  ///
  /// In en, this message translates to:
  /// **'One of your offline changes was overwritten by a newer edit.'**
  String get syncSupersededNotice;

  /// Non-blocking toast (with a Fix action) shown when an offline write was permanently rejected on upload (sync.md §8 notify-and-fix, D-12, #256/#260)
  ///
  /// In en, this message translates to:
  /// **'One of your changes was rejected and needs fixing.'**
  String get syncRejectedNotice;

  /// App bar title of the needs-fix list — offline writes the server rejected that the user must correct and re-save
  ///
  /// In en, this message translates to:
  /// **'Changes to fix'**
  String get syncNeedsFixTitle;

  /// Empty state of the needs-fix list when there are no rejected offline writes
  ///
  /// In en, this message translates to:
  /// **'No changes need fixing.'**
  String get syncNeedsFixEmpty;

  /// Error state of the needs-fix list when the local read fails
  ///
  /// In en, this message translates to:
  /// **'Could not load the changes to fix.'**
  String get syncNeedsFixLoadError;

  /// Count of offline writes awaiting a fix — the account-screen entry, header account-badge tooltip, and needs-fix link label (D-12 notify-and-fix)
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 change needs fixing} other{{count} changes need fixing}}'**
  String syncNeedsFixCount(int count);

  /// Needs-fix list row title for a rejected apiary write
  ///
  /// In en, this message translates to:
  /// **'Apiary change'**
  String get syncNeedsFixApiaryLabel;

  /// Needs-fix list row title for a rejected apiary hive-counter write (#256)
  ///
  /// In en, this message translates to:
  /// **'Hive count change'**
  String get syncNeedsFixCounterLabel;

  /// Needs-fix row title naming the counter that was refused (#644)
  ///
  /// In en, this message translates to:
  /// **'Count change: {type}'**
  String syncNeedsFixNamedCounterLabel(String type);

  /// Needs-fix list row title for a rejected stock-declaration write (#298)
  ///
  /// In en, this message translates to:
  /// **'Stock declaration change'**
  String get syncNeedsFixDeclarationLabel;

  /// Needs-fix list row title for a rejected activity write (#379)
  ///
  /// In en, this message translates to:
  /// **'Activity change'**
  String get syncNeedsFixActivityLabel;

  /// Needs-fix list row title for a rejected journey write (#379)
  ///
  /// In en, this message translates to:
  /// **'Journey change'**
  String get syncNeedsFixJourneyLabel;

  /// Needs-fix list row title for a rejected journey plan item write (#379)
  ///
  /// In en, this message translates to:
  /// **'Journey plan change'**
  String get syncNeedsFixJourneyPlanLabel;

  /// Needs-fix list row title for a rejected todo write (#379)
  ///
  /// In en, this message translates to:
  /// **'Todo change'**
  String get syncNeedsFixTodoLabel;

  /// Needs-fix list row title combined with the record's own display name (its name/title/type field, read from the rejected op's stored payload) when one is available (#379)
  ///
  /// In en, this message translates to:
  /// **'{label} · {name}'**
  String syncNeedsFixTitleWithName(String label, String name);

  /// Needs-fix list, edits of records the server does not have (#990)
  ///
  /// In en, this message translates to:
  /// **'This record is no longer on the server, so your change was not saved.'**
  String get syncNeedsFixRecordNotFound;

  /// Needs-fix list, edits of records the server does not have (#990)
  ///
  /// In en, this message translates to:
  /// **'This record was deleted, so your change was not saved.'**
  String get syncNeedsFixRecordDeleted;

  /// Needs-fix list, edits of records the server does not have (#990)
  ///
  /// In en, this message translates to:
  /// **'Fix the apiary first: it has not been saved yet.'**
  String get syncNeedsFixParentApiaryFirst;

  /// Needs-fix list, edits of records the server does not have (#990)
  ///
  /// In en, this message translates to:
  /// **'Fix the journey first: it has not been saved yet.'**
  String get syncNeedsFixParentJourneyFirst;

  /// Needs-fix list, edits of records the server does not have (#990)
  ///
  /// In en, this message translates to:
  /// **'Create again'**
  String get syncNeedsFixCreateAgainAction;

  /// Needs-fix list, edits of records the server does not have (#990)
  ///
  /// In en, this message translates to:
  /// **'Dismiss this change?'**
  String get syncNeedsFixDismissTitle;

  /// Needs-fix list, edits of records the server does not have (#990)
  ///
  /// In en, this message translates to:
  /// **'This is the only copy. It cannot be recovered.'**
  String get syncNeedsFixDismissBody;

  /// Needs-fix list, edits of records the server does not have (#990)
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get syncNeedsFixDismissCancelAction;

  /// Needs-fix list, edits of records the server does not have (#990)
  ///
  /// In en, this message translates to:
  /// **'The apiary was deleted.'**
  String get syncNeedsFixApiaryDeleted;

  /// Needs-fix list, edits of records the server does not have (#990)
  ///
  /// In en, this message translates to:
  /// **'The journey was deleted.'**
  String get syncNeedsFixJourneyDeleted;

  /// Needs-fix list, edits of records the server does not have (#990)
  ///
  /// In en, this message translates to:
  /// **'Created again.'**
  String get syncNeedsFixCreatedAgain;

  /// Needs-fix list, edits of records the server does not have (#990)
  ///
  /// In en, this message translates to:
  /// **'Activities, todos and journey plans are not created again.'**
  String get syncNeedsFixApiaryNotRecreated;

  /// Needs-fix list, edits of records the server does not have (#990)
  ///
  /// In en, this message translates to:
  /// **'Planned apiaries and activities are not linked again.'**
  String get syncNeedsFixJourneyNotRecreated;

  /// Needs-fix list, edits of records the server does not have (#990)
  ///
  /// In en, this message translates to:
  /// **'not available'**
  String get syncNeedsFixValueUnknown;

  /// Needs-fix list row fallback message when the server returned no field-level detail, or none of it could be mapped to safe localized copy (#426/#443)
  ///
  /// In en, this message translates to:
  /// **'This change was rejected and needs your attention.'**
  String get syncNeedsFixGenericProblem;

  /// Needs-fix message composed from a localized field label and the localized rule it broke (#443) — never the server's raw English validation text
  ///
  /// In en, this message translates to:
  /// **'{field}: {problem}'**
  String syncNeedsFixFieldProblem(String field, String problem);

  /// Needs-fix rule fragment for the server's `required` rejection code, composed into syncNeedsFixFieldProblem (#443)
  ///
  /// In en, this message translates to:
  /// **'this is required.'**
  String get syncNeedsFixRuleRequired;

  /// Needs-fix rule fragment for the server's `invalid` rejection code (#443)
  ///
  /// In en, this message translates to:
  /// **'this value isn\'t valid.'**
  String get syncNeedsFixRuleInvalid;

  /// Needs-fix rule fragment for the server's `out_of_range` rejection code (#443)
  ///
  /// In en, this message translates to:
  /// **'this value is outside the allowed range.'**
  String get syncNeedsFixRuleOutOfRange;

  /// Needs-fix rule fragment for the server's `too_long` rejection code (#443)
  ///
  /// In en, this message translates to:
  /// **'this text is too long.'**
  String get syncNeedsFixRuleTooLong;

  /// Needs-fix rule fragment for the server's `not_found` rejection code — a referenced apiary/journey/member the organization no longer owns (#443)
  ///
  /// In en, this message translates to:
  /// **'this no longer exists, or you no longer have access to it.'**
  String get syncNeedsFixRuleNotFound;

  /// Needs-fix rule fragment for a `required` rejection on an activity's per-type attribute bag (#443) — phrased about the entries inside the bag, since the server reports one error per offending key and they all collapse onto the single "Details" label
  ///
  /// In en, this message translates to:
  /// **'an entry here still needs filling in.'**
  String get syncNeedsFixRuleAttributeRequired;

  /// Needs-fix rule fragment for an `invalid` rejection on an activity's per-type attribute bag (#443)
  ///
  /// In en, this message translates to:
  /// **'an entry here isn\'t valid.'**
  String get syncNeedsFixRuleAttributeInvalid;

  /// Needs-fix rule fragment for a `too_long` rejection on an activity's per-type attribute bag (#443)
  ///
  /// In en, this message translates to:
  /// **'an entry here is too long.'**
  String get syncNeedsFixRuleAttributeTooLong;

  /// Needs-fix rule fragment for an `out_of_range` rejection on an activity's per-type attribute bag (#443)
  ///
  /// In en, this message translates to:
  /// **'an entry here is outside the allowed range.'**
  String get syncNeedsFixRuleAttributeOutOfRange;

  /// Needs-fix rule fragment replacing the generic out-of-range copy for the count fields whose only bound is >= 0 — an apiary's hive count, a counter's value, and a stock declaration's total (#443, #600)
  ///
  /// In en, this message translates to:
  /// **'this must be 0 or more.'**
  String get syncNeedsFixRuleNonNegative;

  /// Rule fragment for a counter above its limit of 1000 (#644, D-20)
  ///
  /// In en, this message translates to:
  /// **'the highest value is 1000.'**
  String get syncNeedsFixRuleCounterTooLarge;

  /// Needs-fix rule fragment for an out-of-range latitude (#443)
  ///
  /// In en, this message translates to:
  /// **'this must be between -90 and 90.'**
  String get syncNeedsFixRuleLatitudeRange;

  /// Needs-fix rule fragment for an out-of-range longitude (#443)
  ///
  /// In en, this message translates to:
  /// **'this must be between -180 and 180.'**
  String get syncNeedsFixRuleLongitudeRange;

  /// Needs-fix field label for an apiary's or journey's name (#443)
  ///
  /// In en, this message translates to:
  /// **'Name'**
  String get syncNeedsFixFieldName;

  /// Needs-fix field label for a todo's title (#443)
  ///
  /// In en, this message translates to:
  /// **'Title'**
  String get syncNeedsFixFieldTitle;

  /// Needs-fix field label for a todo's description (#443)
  ///
  /// In en, this message translates to:
  /// **'Description'**
  String get syncNeedsFixFieldDescription;

  /// Needs-fix field label for an apiary's notes (#443)
  ///
  /// In en, this message translates to:
  /// **'Notes'**
  String get syncNeedsFixFieldNotes;

  /// Needs-fix field label for an apiary's place label — deliberately the same wording as apiaryPlaceLabelLabel, the label on the form the Fix action opens (#443)
  ///
  /// In en, this message translates to:
  /// **'Place label'**
  String get syncNeedsFixFieldPlace;

  /// Needs-fix field label for an apiary's location (#443)
  ///
  /// In en, this message translates to:
  /// **'Location'**
  String get syncNeedsFixFieldLocation;

  /// Needs-fix field label for an apiary location's latitude (#443)
  ///
  /// In en, this message translates to:
  /// **'Latitude'**
  String get syncNeedsFixFieldLatitude;

  /// Needs-fix field label for an apiary location's longitude (#443)
  ///
  /// In en, this message translates to:
  /// **'Longitude'**
  String get syncNeedsFixFieldLongitude;

  /// Needs-fix field label for an apiary's hive count — deliberately the same wording as hiveCountLabel, the label on the form the Fix action opens (#443)
  ///
  /// In en, this message translates to:
  /// **'Number of hives'**
  String get syncNeedsFixFieldHiveCount;

  /// Needs-fix field label for an apiary counter's value (#443)
  ///
  /// In en, this message translates to:
  /// **'Count'**
  String get syncNeedsFixFieldCount;

  /// Needs-fix field label for an apiary counter's type (#443)
  ///
  /// In en, this message translates to:
  /// **'Count type'**
  String get syncNeedsFixFieldCountType;

  /// Needs-fix field label for the apiary a record belongs to (#443)
  ///
  /// In en, this message translates to:
  /// **'Apiary'**
  String get syncNeedsFixFieldApiary;

  /// Needs-fix field label for the journey a record belongs to (#443)
  ///
  /// In en, this message translates to:
  /// **'Journey'**
  String get syncNeedsFixFieldJourney;

  /// Needs-fix field label for a todo's assignee (#443)
  ///
  /// In en, this message translates to:
  /// **'Assignee'**
  String get syncNeedsFixFieldAssignee;

  /// Needs-fix field label for an activity's type — deliberately the same wording as activityTypeFieldLabel (#443)
  ///
  /// In en, this message translates to:
  /// **'Activity type'**
  String get syncNeedsFixFieldActivityType;

  /// Needs-fix field label for a journey's main activity type — deliberately the same wording as journeyMainActivityTypeLabel (#443)
  ///
  /// In en, this message translates to:
  /// **'Main activity type'**
  String get syncNeedsFixFieldMainActivityType;

  /// Needs-fix field label for the date an activity occurred (#443)
  ///
  /// In en, this message translates to:
  /// **'Date'**
  String get syncNeedsFixFieldDate;

  /// Needs-fix field label for a todo's due date (#443)
  ///
  /// In en, this message translates to:
  /// **'Due date'**
  String get syncNeedsFixFieldDueDate;

  /// Needs-fix field label for a todo's completion timestamp — deliberately the same wording as todoCompletedAtLabel (#443)
  ///
  /// In en, this message translates to:
  /// **'Completed at'**
  String get syncNeedsFixFieldCompletedAt;

  /// Needs-fix field label for a todo's priority (#443)
  ///
  /// In en, this message translates to:
  /// **'Priority'**
  String get syncNeedsFixFieldPriority;

  /// Needs-fix field label for a journey's or todo's status (#443)
  ///
  /// In en, this message translates to:
  /// **'Status'**
  String get syncNeedsFixFieldStatus;

  /// Needs-fix field label standing in for an activity's per-type attribute bag — the individual attribute keys are internal schema names and are never rendered (#443)
  ///
  /// In en, this message translates to:
  /// **'Details'**
  String get syncNeedsFixFieldDetails;

  /// Needs-fix field label for a journey's default activity attributes — deliberately the same wording as journeyDefaultAttributesSectionLabel (#443)
  ///
  /// In en, this message translates to:
  /// **'Defaults for activities'**
  String get syncNeedsFixFieldActivityDefaults;

  /// Needs-fix field label for a stock declaration's date — deliberately the same wording as stockDeclarationDateLabel (#443, #298)
  ///
  /// In en, this message translates to:
  /// **'Declaration date'**
  String get syncNeedsFixFieldDeclarationDate;

  /// Needs-fix field label for the hive total a stock declaration records across the whole organization — distinct from syncNeedsFixFieldHiveCount, which is one apiary's count (#443, #298)
  ///
  /// In en, this message translates to:
  /// **'Total hives'**
  String get syncNeedsFixFieldTotalHiveCount;

  /// Needs-fix field label for a beekeeper registration number — the same column, and the same wording, on a stock declaration and on an apiary (apiaryRegistrationNumberLabel) (#443, #296, #298)
  ///
  /// In en, this message translates to:
  /// **'Registration number'**
  String get syncNeedsFixFieldRegistrationNumber;

  /// Needs-fix list row message for a change the app itself found a problem with before sending it (validation parity, FR-OF-2/D-12, #584) — as opposed to one the server rejected
  ///
  /// In en, this message translates to:
  /// **'This change wasn\'t sent yet — please correct it.'**
  String get syncNeedsFixLocalProblem;

  /// Save-time validation-parity fallback shown against the offending form field (#597) when the (field, code) pair has no specific localized copy in the #443 mapping — never the server's English message, never the column name
  ///
  /// In en, this message translates to:
  /// **'This can\'t be saved as it is — please check this value.'**
  String get syncSaveCheckGenericProblem;

  /// Needs-fix action (and rejection toast action) that opens the offending record's edit screen to correct and re-save it
  ///
  /// In en, this message translates to:
  /// **'Fix'**
  String get syncNeedsFixFixAction;

  /// Needs-fix action that discards a rejected offline write the user chooses not to fix
  ///
  /// In en, this message translates to:
  /// **'Dismiss'**
  String get syncNeedsFixDismissAction;

  /// Section heading on the account screen for sync status + manual sync (#58)
  ///
  /// In en, this message translates to:
  /// **'Sync'**
  String get accountSyncSectionTitle;

  /// Current sync status line on the account screen (#58)
  ///
  /// In en, this message translates to:
  /// **'Status: {status}'**
  String accountSyncStatusLabel(String status);

  /// Pending-change count line on the account screen (#58). Only shown when there are no rejected offline writes awaiting a fix — see accountSyncNeedsFixStatus (#379)
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{Everything is synced.} =1{1 change waiting to sync.} other{{count} changes waiting to sync.}}'**
  String accountSyncPendingCount(int count);

  /// Account screen sync-section status line shown INSTEAD OF accountSyncPendingCount whenever there are rejected offline writes awaiting a fix (D-12 notify-and-fix, #379) — replaces the misleading "Everything is synced." line the dead-letter queue could otherwise show alongside a non-zero needs-fix count
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 change was rejected and needs fixing.} other{{count} changes were rejected and need fixing.}}'**
  String accountSyncNeedsFixStatus(int count);

  /// Manual sync trigger button on the account screen — the prototype's “Sincronizar agora” (#58, sync.md §7.1 manual override)
  ///
  /// In en, this message translates to:
  /// **'Sync now'**
  String get accountSyncNowButton;

  /// Toast shown after tapping “Sync now” (#58)
  ///
  /// In en, this message translates to:
  /// **'Sync requested.'**
  String get accountSyncNowTriggered;

  /// Toast shown when a manual sync attempt fails immediately (#58)
  ///
  /// In en, this message translates to:
  /// **'Could not sync right now. Try again.'**
  String get accountSyncNowError;

  /// Sync-settings toggle on the account screen's Sync section (FR-ST-1, FR-OF-3, #81)
  ///
  /// In en, this message translates to:
  /// **'Auto-sync'**
  String get settingsAutoSyncLabel;

  /// Explanatory subtitle under the auto-sync toggle (#81)
  ///
  /// In en, this message translates to:
  /// **'Sync automatically over a good connection. Turn off to only sync when you tap “Sync now”.'**
  String get settingsAutoSyncHint;

  /// Heading above the notification preferences on the account settings screen (FR-ST-1, D-24, #81)
  ///
  /// In en, this message translates to:
  /// **'Notifications'**
  String get accountNotificationsSectionTitle;

  /// Master switch for in-app notifications (#81); gates the per-event toggle list (#288) and the notification engine (#82)
  ///
  /// In en, this message translates to:
  /// **'Enable notifications'**
  String get settingsNotificationsEnabledLabel;

  /// Explanatory subtitle under the notifications master switch (#81, D-24)
  ///
  /// In en, this message translates to:
  /// **'Show in-app reminders for todos due soon or overdue, and for sync results.'**
  String get settingsNotificationsEnabledHint;

  /// Placeholder shown in the per-event notification-toggle list's container until #288 supplies the real list
  ///
  /// In en, this message translates to:
  /// **'Individual notification types will appear here.'**
  String get settingsNotificationEventsComingSoon;

  /// Per-event toggle row title for the todo due-date reminder event (notification_events.dart's notificationEventTodoDueReminder, #82, D-24, FR-TD-1, #288)
  ///
  /// In en, this message translates to:
  /// **'Todo due-date reminders'**
  String get notificationEventTodoDueLabel;

  /// Explanatory subtitle under the todo due-date reminders toggle (#288)
  ///
  /// In en, this message translates to:
  /// **'Notify when a todo is due soon or overdue.'**
  String get notificationEventTodoDueHint;

  /// Per-event toggle row title for the sync-failure event (notification_events.dart's notificationEventSyncFailure, #82, D-24, FR-OF-2, #288)
  ///
  /// In en, this message translates to:
  /// **'Sync failures'**
  String get notificationEventSyncFailureLabel;

  /// Explanatory subtitle under the sync failures toggle (#288)
  ///
  /// In en, this message translates to:
  /// **'Notify when a change is rejected and needs fixing.'**
  String get notificationEventSyncFailureHint;

  /// Per-event toggle row title for the sync-success event (notification_events.dart's notificationEventSyncSuccess, #82, D-24, #288)
  ///
  /// In en, this message translates to:
  /// **'Sync completed'**
  String get notificationEventSyncSuccessLabel;

  /// Explanatory subtitle under the sync completed toggle (#288)
  ///
  /// In en, this message translates to:
  /// **'Notify when all your changes finish syncing.'**
  String get notificationEventSyncSuccessHint;

  /// Per-event toggle row title for the sync-conflict event (notification_events.dart's notificationEventSyncConflict, #82, D-24, sync.md §4.2/§8, #288)
  ///
  /// In en, this message translates to:
  /// **'Sync conflicts'**
  String get notificationEventSyncConflictLabel;

  /// Explanatory subtitle under the sync conflicts toggle (#288)
  ///
  /// In en, this message translates to:
  /// **'Notify when an offline edit is overwritten by a newer change.'**
  String get notificationEventSyncConflictHint;

  /// Apiary detail screen app bar title (#32)
  ///
  /// In en, this message translates to:
  /// **'Apiary'**
  String get apiaryDetailTitle;

  /// Activity detail screen app bar title (#310, FR-AC-3/5/6)
  ///
  /// In en, this message translates to:
  /// **'Activity'**
  String get activityDetailTitle;

  /// Section header above an activity's per-type attributes on the detail screen (#310)
  ///
  /// In en, this message translates to:
  /// **'Details'**
  String get activityDetailAttributesHeader;

  /// Visible field label preceding an activity's performer on the detail screen (#310, FR-TEN-2)
  ///
  /// In en, this message translates to:
  /// **'Performed by'**
  String get activityPerformedByLabel;

  /// Edit FAB label on the activity detail screen (#310, FR-AC-3)
  ///
  /// In en, this message translates to:
  /// **'Edit activity'**
  String get editActivityAction;

  /// App bar title for the activity edit form, reached from the detail screen (#310, FR-AC-3)
  ///
  /// In en, this message translates to:
  /// **'Edit activity'**
  String get editActivityTitle;

  /// Formatted lat/lon shown on the apiary detail screen when a location is set (#32)
  ///
  /// In en, this message translates to:
  /// **'{lat}, {lon}'**
  String apiaryLocationValue(String lat, String lon);

  /// Apiary detail screen placeholder when no location is set (#32)
  ///
  /// In en, this message translates to:
  /// **'No location set'**
  String get apiaryLocationNotSet;

  /// Label above the notes block on the apiary detail screen, and the notes field label on the form (FR-AP-8, #196)
  ///
  /// In en, this message translates to:
  /// **'Notes'**
  String get apiaryNotesLabel;

  /// Placeholder hint text in the apiary form's notes field (FR-AP-8, #196)
  ///
  /// In en, this message translates to:
  /// **'Flora, access, observations…'**
  String get apiaryNotesHint;

  /// Action on the apiary detail screen that navigates to the edit form (#32)
  ///
  /// In en, this message translates to:
  /// **'Edit apiary'**
  String get editApiaryAction;

  /// Empty state on the map when no apiary has a stored location (#34 AC)
  ///
  /// In en, this message translates to:
  /// **'No apiaries with a location yet.'**
  String get apiaryMapEmpty;

  /// Label/tooltip for the distinct user-location marker on the map (#34 AC, matches the Melargil prototype's "Você" marker)
  ///
  /// In en, this message translates to:
  /// **'Your location'**
  String get apiaryMapUserLocationLabel;

  /// Shown when the user-location marker can't be placed because permission was denied or location is unavailable (#34 AC: graceful permission-denied handling)
  ///
  /// In en, this message translates to:
  /// **'Location unavailable — enable location access to see your position on the map.'**
  String get apiaryMapLocationPermissionDenied;

  /// Hint shown on the map before any apiary is selected for the tap-to-measure flow (#37/D-15, matches the Melargil prototype's "Toque em dois apiários para medir a distância entre eles.")
  ///
  /// In en, this message translates to:
  /// **'Tap two apiaries to measure the distance between them.'**
  String get apiaryMapMeasureHintSelectFirst;

  /// Hint shown after the first apiary is selected for the tap-to-measure flow (#37/D-15)
  ///
  /// In en, this message translates to:
  /// **'Selected: {name}. Tap another apiary to measure.'**
  String apiaryMapMeasureHintSelectSecond(String name);

  /// Distance result shown after two apiaries are selected (#37/D-15, straight-line/haversine, km)
  ///
  /// In en, this message translates to:
  /// **'{from} to {to}: {distanceKm} km'**
  String apiaryMapMeasureResult(String from, String to, String distanceKm);

  /// Action to clear the current two-apiary measurement selection (#37 AC: selection must be clear and usable)
  ///
  /// In en, this message translates to:
  /// **'Clear selection'**
  String get apiaryMapMeasureClear;

  /// Semantics container label for the satellite/streets layer toggle on the map (#257 AC: gloves-friendly toggle with semantics labels)
  ///
  /// In en, this message translates to:
  /// **'Map layer'**
  String get apiaryMapLayerToggleLabel;

  /// Tooltip/label for the satellite segment of the map layer toggle (#257)
  ///
  /// In en, this message translates to:
  /// **'Satellite'**
  String get apiaryMapLayerSatelliteAction;

  /// Tooltip/label for the streets (OSM) segment of the map layer toggle (#257)
  ///
  /// In en, this message translates to:
  /// **'Streets'**
  String get apiaryMapLayerStreetsAction;

  /// Attribution overlay text shown when the satellite (Esri World Imagery) layer is active (#257 AC: proper attribution overlay for the active tile source; text required by Esri's World Imagery terms of use)
  ///
  /// In en, this message translates to:
  /// **'Powered by Esri — Source: Esri, Maxar, Earthstar Geographics, and the GIS User Community'**
  String get apiaryMapAttributionEsri;

  /// Attribution overlay text shown when the streets (OSM) layer is active (#257 AC: proper attribution overlay for the active tile source; text required by the OSM tile usage policy)
  ///
  /// In en, this message translates to:
  /// **'© OpenStreetMap contributors'**
  String get apiaryMapAttributionOsm;

  /// Tooltip/semantics label for the ruler toggle that switches the map between apiary-info (tap opens a quick info sheet) and tap-to-measure modes (#388)
  ///
  /// In en, this message translates to:
  /// **'Measure distance'**
  String get apiaryMapRulerToggleAction;

  /// Chip/button shown in the measure overlay (ruler ON, current location available, not yet selected) that adds the user's current location as one of the two measurement endpoints (#388)
  ///
  /// In en, this message translates to:
  /// **'Use my location'**
  String get apiaryMapMeasureFromMyLocation;

  /// Tooltip/semantics label for the 'my location' recenter control on the full-screen apiary map that reads a fresh device fix and moves the camera onto it at street zoom (#420)
  ///
  /// In en, this message translates to:
  /// **'Centre on my location'**
  String get apiaryMapRecenterAction;

  /// Open-todo count line on the map's apiary info sheet (#388), derived live from openTodoCountForApiaryProvider
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No open todos} one{1 open todo} other{{count} open todos}}'**
  String apiaryMapInfoOpenTodos(int count);

  /// Action on the map's apiary info sheet that navigates to the full apiary detail screen (#388)
  ///
  /// In en, this message translates to:
  /// **'View apiary'**
  String get apiaryMapInfoViewApiary;

  /// Optional free-text place name field label on the apiary form, and its label on the detail screen (#252, e.g. "Montargil")
  ///
  /// In en, this message translates to:
  /// **'Place label'**
  String get apiaryPlaceLabelLabel;

  /// Placeholder hint text in the apiary form's place label field (#252)
  ///
  /// In en, this message translates to:
  /// **'e.g. Montargil'**
  String get apiaryPlaceLabelHint;

  /// Optional beekeeper registration number field label on the apiary form, and its label on the apiary detail screen (FR-AP-9, #296)
  ///
  /// In en, this message translates to:
  /// **'Registration number'**
  String get apiaryRegistrationNumberLabel;

  /// Placeholder hint in the apiary form's registration number field, explaining that it is an override of the organization-wide default (FR-AP-9, #296)
  ///
  /// In en, this message translates to:
  /// **'Only if different from the organisation\'s'**
  String get apiaryRegistrationNumberHint;

  /// Marker shown next to the registration number on the apiary detail when the value is inherited from the organization rather than set on the apiary itself (FR-AP-9, #296)
  ///
  /// In en, this message translates to:
  /// **'From the organisation'**
  String get apiaryRegistrationNumberInherited;

  /// Title of the organization-details screen, reached from Account — the organization's name, address and registration number, and the label of the Account entry that opens it (FR-ONB-2/FR-AP-9, #296)
  ///
  /// In en, this message translates to:
  /// **'Organisation details'**
  String get organizationDetailsTitle;

  /// Label of the organization-wide beekeeper registration number field on the organization-details screen (FR-AP-9, #296)
  ///
  /// In en, this message translates to:
  /// **'Registration number'**
  String get organizationRegistrationNumberLabel;

  /// Helper text under the organization registration number field (FR-AP-9, #296)
  ///
  /// In en, this message translates to:
  /// **'The beekeeper number shown at your apiaries'**
  String get organizationRegistrationNumberHint;

  /// Confirmation shown after the organization's name, address and registration number are saved (#296)
  ///
  /// In en, this message translates to:
  /// **'Organisation details saved.'**
  String get organizationDetailsSaved;

  /// Shown when Save is pressed on the organization-details screen but nothing differs from the loaded values, so no request is sent — deliberately distinct from the success message, which must never stand in for a save that never happened (#296, #298)
  ///
  /// In en, this message translates to:
  /// **'No changes to save.'**
  String get organizationDetailsNoChanges;

  /// Error shown when saving the organization details fails, e.g. offline or not an admin (#296)
  ///
  /// In en, this message translates to:
  /// **'Could not save the organisation details.'**
  String get organizationDetailsSaveFailed;

  /// Error shown when the organization-details save is answered 409 because another admin changed the organization since this screen read it — the If-Match/ETag optimistic-concurrency check (#601, FR-TEN-2/FR-HIS-1). Deliberately distinct from organizationDetailsSaveFailed: retrying unchanged is exactly the wrong advice here
  ///
  /// In en, this message translates to:
  /// **'Someone else changed these details. Reopen this screen to see the latest, then make your change again.'**
  String get organizationDetailsSaveConflict;

  /// Note shown to non-admin members, who can read but not edit the organization's details (#296, NFR-ROL-1)
  ///
  /// In en, this message translates to:
  /// **'Only an organisation admin can change these.'**
  String get organizationDetailsAdminOnly;

  /// Title of the stock-declaration log screen, reached from Account, and the label of the Account entry that opens it (FR-AP-10, #298)
  ///
  /// In en, this message translates to:
  /// **'Stock declarations'**
  String get stockDeclarationsTitle;

  /// Intro paragraph on the stock-declarations screen making explicit that everything there is advisory and nothing is submitted to any authority (FR-AP-10, D-19)
  ///
  /// In en, this message translates to:
  /// **'Optional record-keeping to help with your stock-declaration obligations. The app never files anything for you.'**
  String get stockDeclarationsIntro;

  /// Empty state of the stock-declaration log while the organization has no apiary (#1081)
  ///
  /// In en, this message translates to:
  /// **'Add an apiary, so that you can record a declaration.'**
  String get stockDeclarationsNoApiaries;

  /// Empty state of the stock-declaration log (#298)
  ///
  /// In en, this message translates to:
  /// **'No declarations recorded yet.'**
  String get stockDeclarationsEmpty;

  /// Group heading used for declarations recorded before any registration number was entered (#298)
  ///
  /// In en, this message translates to:
  /// **'No registration number'**
  String get stockDeclarationsNoRegistrationNumber;

  /// Action that records a stock declaration for a registration number, pre-filled from the current hive counts (#298)
  ///
  /// In en, this message translates to:
  /// **'Record declaration'**
  String get stockDeclarationRecordAction;

  /// Confirmation shown after a stock declaration is recorded (#298)
  ///
  /// In en, this message translates to:
  /// **'Declaration recorded.'**
  String get stockDeclarationSaved;

  /// Action that deletes a mis-entered stock declaration (#298)
  ///
  /// In en, this message translates to:
  /// **'Delete declaration'**
  String get stockDeclarationDeleteAction;

  /// One row of the stock-declaration log: the declared date and the declared hive total (#298)
  ///
  /// In en, this message translates to:
  /// **'{date} — {count, plural, =1{1 hive} other{{count} hives}}'**
  String stockDeclarationSummary(String date, int count);

  /// Secondary line of a declaration row: how many apiaries the snapshot covered (#298)
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{no apiaries} =1{1 apiary} other{{count} apiaries}}'**
  String stockDeclarationApiaryCount(int count);

  /// The live hive total across the beekeeper's apiaries, shown next to the declaration log so the two are visibly distinct (#298, FR-AP-7)
  ///
  /// In en, this message translates to:
  /// **'Current hive count: {count}'**
  String stockDeclarationsCurrentHiveCount(int count);

  /// Title of the dialog that records a stock declaration (#298)
  ///
  /// In en, this message translates to:
  /// **'Record declaration'**
  String get stockDeclarationRecordDialogTitle;

  /// Title of one stock declaration's detail screen (#643)
  ///
  /// In en, this message translates to:
  /// **'Declaration'**
  String get stockDeclarationDetailTitle;

  /// Detail screen of a declaration id that does not exist (#643)
  ///
  /// In en, this message translates to:
  /// **'This declaration is not on this device.'**
  String get stockDeclarationNotFound;

  /// Name of a declaration's per-apiary breakdown, on its detail and in its history (#643)
  ///
  /// In en, this message translates to:
  /// **'Breakdown by apiary'**
  String get historyFieldBreakdown;

  /// Label of the date field in the record-declaration dialog — the day the declaration was filed with the authority, which may be earlier than today (#298)
  ///
  /// In en, this message translates to:
  /// **'Declaration date'**
  String get stockDeclarationDateLabel;

  /// Heading of a declaration's note on its read-only detail (#643)
  ///
  /// In en, this message translates to:
  /// **'Note'**
  String get stockDeclarationNoteTitle;

  /// Label of the optional free-text note field in the record-declaration dialog (#298)
  ///
  /// In en, this message translates to:
  /// **'Note (optional)'**
  String get stockDeclarationNotesLabel;

  /// Placeholder hint in the record-declaration dialog's note field (#298)
  ///
  /// In en, this message translates to:
  /// **'e.g. filed on the authority\'s portal'**
  String get stockDeclarationNotesHint;

  /// Cancel action in the record-declaration dialog (#298)
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get stockDeclarationRecordDialogCancelAction;

  /// Confirm action in the record-declaration dialog, which writes the declaration (#298)
  ///
  /// In en, this message translates to:
  /// **'Record'**
  String get stockDeclarationRecordDialogConfirmAction;

  /// The declared hive total shown in the record-declaration dialog, pre-filled from the current live count (#298)
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 hive} other{{count} hives}}'**
  String stockDeclarationHiveTotal(int count);

  /// Section label above the map-pin picker on the apiary form (#252)
  ///
  /// In en, this message translates to:
  /// **'Location'**
  String get apiaryLocationSectionLabel;

  /// Button on the apiary form that sets the location to the device's current position (#252)
  ///
  /// In en, this message translates to:
  /// **'Use current location'**
  String get apiaryUseCurrentLocationAction;

  /// Button on the apiary form that expands the embedded map-pin picker (collapsed by default so the Save action stays reachable) (#252)
  ///
  /// In en, this message translates to:
  /// **'Set on map'**
  String get apiarySetOnMapAction;

  /// Button on the apiary form that collapses the expanded map-pin picker (#252)
  ///
  /// In en, this message translates to:
  /// **'Hide map'**
  String get apiaryHideMapAction;

  /// Button on the apiary form that clears the currently-set location (#252 AC: the location is editable and clearable)
  ///
  /// In en, this message translates to:
  /// **'Clear location'**
  String get apiaryLocationClearAction;

  /// Shown on the apiary form when "use current location" fails because location permission was denied or is unavailable — the map-pin picker is offered as the fallback (#252 AC: graceful permission handling)
  ///
  /// In en, this message translates to:
  /// **'Location access denied — you can still place a pin on the map.'**
  String get apiaryFormLocationPermissionDenied;

  /// Status text on the apiary form's map-pin picker when a location is currently set (#252)
  ///
  /// In en, this message translates to:
  /// **'Location set: {lat}, {lon}'**
  String apiaryFormLocationSet(String lat, String lon);

  /// Status text on the apiary form's map-pin picker when no location is set yet (#252)
  ///
  /// In en, this message translates to:
  /// **'No location set — tap the map to place a pin.'**
  String get apiaryFormLocationNotSet;

  /// Validation error on the apiary form when the user tries to save without a location — location is mandatory (FR-AP-7, #341)
  ///
  /// In en, this message translates to:
  /// **'Set the apiary\'s location before saving.'**
  String get apiaryLocationRequired;

  /// Semantics label for the embedded map-pin picker on the apiary form (#252)
  ///
  /// In en, this message translates to:
  /// **'Map: tap to place the apiary\'s pin'**
  String get apiaryMapPickerLabel;

  /// Tooltip/semantics label for the recenter control on the apiary form's map picker that moves the camera back onto the placed pin at street zoom after panning away (#420)
  ///
  /// In en, this message translates to:
  /// **'Recentre on the pin'**
  String get apiaryMapPickerRecenterAction;

  /// Tooltip/semantics label for the control on the apiary form's map picker that opens the full-screen map picker so the pin can be placed precisely (#421)
  ///
  /// In en, this message translates to:
  /// **'Maximise map'**
  String get apiaryMapPickerMaximizeAction;

  /// App bar title of the full-screen apiary location picker opened from the form's maximize control (#421)
  ///
  /// In en, this message translates to:
  /// **'Place the apiary\'s pin'**
  String get apiaryLocationPickerFullScreenTitle;

  /// Tooltip/semantics label for the confirm control in the full-screen apiary location picker that returns the chosen location to the form (#421)
  ///
  /// In en, this message translates to:
  /// **'Confirm location'**
  String get apiaryLocationPickerConfirmAction;

  /// Tooltip/semantics label for the cancel/close control in the full-screen apiary location picker that discards any change and returns to the form (#421)
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get apiaryLocationPickerCancelAction;

  /// Semantics label for the map in the full-screen apiary location picker (#421)
  ///
  /// In en, this message translates to:
  /// **'Full-screen map: tap to place the apiary\'s pin'**
  String get apiaryLocationPickerFullScreenLabel;

  /// Distance from the device's current location shown on an apiaries list row, locale-formatted (FR-AP-2, #253)
  ///
  /// In en, this message translates to:
  /// **'{distanceKm} km away'**
  String apiaryDistanceValue(String distanceKm);

  /// Title of the confirmation dialog shown before deleting an apiary (#255)
  ///
  /// In en, this message translates to:
  /// **'Delete apiary?'**
  String get deleteApiaryConfirmTitle;

  /// Body of the confirmation dialog shown before deleting an apiary, naming it (#255 AC)
  ///
  /// In en, this message translates to:
  /// **'This permanently deletes “{name}”. This cannot be undone.'**
  String deleteApiaryConfirmMessage(String name);

  /// Confirm action in the delete-apiary confirmation dialog (#255)
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get deleteApiaryConfirmAction;

  /// Cancel action in the delete-apiary confirmation dialog (#255 AC: cancel is a no-op)
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get deleteApiaryCancelAction;

  /// Display label for the harvest activity type (#38, FR-AC-1)
  ///
  /// In en, this message translates to:
  /// **'Honey harvest'**
  String get activityTypeHarvestLabel;

  /// Display label for the feeding activity type (#38, FR-AC-1)
  ///
  /// In en, this message translates to:
  /// **'Feeding'**
  String get activityTypeFeedingLabel;

  /// Display label for the treatment activity type (#38, FR-AC-1)
  ///
  /// In en, this message translates to:
  /// **'Treatment'**
  String get activityTypeTreatmentLabel;

  /// Display label for the generic (date + notes only) activity type (#38, FR-AC-1)
  ///
  /// In en, this message translates to:
  /// **'Generic'**
  String get activityTypeGenericLabel;

  /// Display label for a treatment with no disease tied to it (#38, FR-AC-1, D-19)
  ///
  /// In en, this message translates to:
  /// **'General / preventive'**
  String get treatmentContextGeneralLabel;

  /// Display label for a treatment tied to a named disease/condition (#38, FR-AC-1, D-19)
  ///
  /// In en, this message translates to:
  /// **'Specific disease/condition'**
  String get treatmentContextDiseaseSpecificLabel;

  /// Display label for a disease-detection report with no treatment applied yet (#38, FR-AC-1, D-19)
  ///
  /// In en, this message translates to:
  /// **'Detection only (no treatment yet)'**
  String get treatmentContextDetectionOnlyLabel;

  /// Display label for the stored disease value 'Varroose' — render-time only, the stored/wire value is unchanged (#625, NFR-I18N-1, FR-AC-1, D-19)
  ///
  /// In en, this message translates to:
  /// **'Varroosis'**
  String get diseaseConditionVarroosisLabel;

  /// Display label for the stored disease value 'Loque americana' (#625, NFR-I18N-1, FR-AC-1, D-19)
  ///
  /// In en, this message translates to:
  /// **'American foulbrood'**
  String get diseaseConditionAmericanFoulbroodLabel;

  /// Display label for the stored disease value 'Loque europeia' (#625, NFR-I18N-1, FR-AC-1, D-19)
  ///
  /// In en, this message translates to:
  /// **'European foulbrood'**
  String get diseaseConditionEuropeanFoulbroodLabel;

  /// Display label for the stored disease value 'Nosemose' (#625, NFR-I18N-1, FR-AC-1, D-19)
  ///
  /// In en, this message translates to:
  /// **'Nosemosis'**
  String get diseaseConditionNosemosisLabel;

  /// Display label for the stored disease value 'Acariose' (#625, NFR-I18N-1, FR-AC-1, D-19)
  ///
  /// In en, this message translates to:
  /// **'Acarapisosis'**
  String get diseaseConditionAcarapisosisLabel;

  /// Display label for the stored disease value 'Aethina tumida (pequeno besouro da colmeia)' — the Latin name stays Latin in both languages, only its gloss is translated (#625, NFR-I18N-1, FR-AC-1, D-19)
  ///
  /// In en, this message translates to:
  /// **'Aethina tumida (small hive beetle)'**
  String get diseaseConditionSmallHiveBeetleLabel;

  /// Display label for the stored disease value 'Tropilaelaps spp.' — a Latin name, identical in both languages (#625, NFR-I18N-1, FR-AC-1, D-19)
  ///
  /// In en, this message translates to:
  /// **'Tropilaelaps spp.'**
  String get diseaseConditionTropilaelapsLabel;

  /// Display label for the stored disease catch-all value 'Outro' (#625, NFR-I18N-1, FR-AC-1, D-19)
  ///
  /// In en, this message translates to:
  /// **'Other'**
  String get diseaseConditionOtherLabel;

  /// Display label for the stored treatment-product value 'Apivar/amitraz' — a brand plus its active substance, identical in both languages (#625, NFR-I18N-1, FR-AC-1)
  ///
  /// In en, this message translates to:
  /// **'Apivar/amitraz'**
  String get treatmentTypeApivarAmitrazLabel;

  /// Display label for the stored treatment-product value 'Ácido oxálico' (#625, NFR-I18N-1, FR-AC-1)
  ///
  /// In en, this message translates to:
  /// **'Oxalic acid'**
  String get treatmentTypeOxalicAcidLabel;

  /// Display label for the stored treatment-product value 'Timol' (#625, NFR-I18N-1, FR-AC-1)
  ///
  /// In en, this message translates to:
  /// **'Thymol'**
  String get treatmentTypeThymolLabel;

  /// Display label for the stored treatment-product catch-all value 'Outro' (#625, NFR-I18N-1, FR-AC-1)
  ///
  /// In en, this message translates to:
  /// **'Other'**
  String get treatmentTypeOtherLabel;

  /// Display label for the stored feed-type value 'Xarope 1:1' (#625, NFR-I18N-1, FR-AC-1)
  ///
  /// In en, this message translates to:
  /// **'1:1 syrup'**
  String get feedTypeSyrup11Label;

  /// Display label for the stored feed-type value 'Xarope 2:1' (#625, NFR-I18N-1, FR-AC-1)
  ///
  /// In en, this message translates to:
  /// **'2:1 syrup'**
  String get feedTypeSyrup21Label;

  /// Display label for the stored feed-type value 'Candi' (#625, NFR-I18N-1, FR-AC-1)
  ///
  /// In en, this message translates to:
  /// **'Candi (fondant)'**
  String get feedTypeCandiLabel;

  /// Display label for the stored feed-type value 'Pólen' (#625, NFR-I18N-1, FR-AC-1)
  ///
  /// In en, this message translates to:
  /// **'Pollen'**
  String get feedTypePollenLabel;

  /// Screen header title for the add-activity form (#39, FR-AC-2)
  ///
  /// In en, this message translates to:
  /// **'Add activity'**
  String get newActivityTitle;

  /// Button on the apiary detail page that opens the add-activity form (#39, FR-AC-2)
  ///
  /// In en, this message translates to:
  /// **'Add activity'**
  String get addActivityAction;

  /// Field label for the activity-type selector on the add-activity form (#39, FR-AC-2)
  ///
  /// In en, this message translates to:
  /// **'Activity type'**
  String get activityTypeFieldLabel;

  /// Field label for an activity's date on the add-activity form (#39, FR-AC-2)
  ///
  /// In en, this message translates to:
  /// **'Date'**
  String get activityOccurredAtLabel;

  /// Field label for the harvest activity's honey_supers attribute — the primary yield metric (#38/#39, FR-AC-1)
  ///
  /// In en, this message translates to:
  /// **'Honey supers harvested'**
  String get activityHoneySupersLabel;

  /// Field label for the harvest activity's optional honey_kg attribute (#38/#39, FR-AC-1)
  ///
  /// In en, this message translates to:
  /// **'Honey harvested (kg)'**
  String get activityHoneyKgLabel;

  /// Field label for the optional hives_involved attribute shared by harvest/feeding/treatment (#38/#39, FR-AC-1, D-2)
  ///
  /// In en, this message translates to:
  /// **'Hives involved'**
  String get activityHivesInvolvedLabel;

  /// Field label for the feeding activity's feed_type attribute (#38/#39, FR-AC-1)
  ///
  /// In en, this message translates to:
  /// **'Feed type'**
  String get activityFeedTypeLabel;

  /// Field label for the feeding activity's feed_amount attribute (#38/#39, FR-AC-1)
  ///
  /// In en, this message translates to:
  /// **'Feed amount'**
  String get activityFeedAmountLabel;

  /// Field label for the treatment activity's treatment_context selector (#38/#39, FR-AC-1, D-19)
  ///
  /// In en, this message translates to:
  /// **'Treatment context'**
  String get activityTreatmentContextFieldLabel;

  /// Field label for the treatment activity's treatment_type attribute (#38/#39, FR-AC-1)
  ///
  /// In en, this message translates to:
  /// **'Treatment product'**
  String get activityTreatmentTypeLabel;

  /// Field label for the treatment activity's conditionally-required disease attribute (#38/#39, FR-AC-1, D-19)
  ///
  /// In en, this message translates to:
  /// **'Disease / condition'**
  String get activityDiseaseLabel;

  /// Helper text shown under the treatment_type field once the detection-only context is selected, clarifying it isn't required (#291 AC: a detection can be logged with no treatment applied yet)
  ///
  /// In en, this message translates to:
  /// **'Optional for a detection-only report'**
  String get activityTreatmentTypeOptionalForDetectionHint;

  /// Field label for the harvest activity's optional lot_batch attribute (#292, FR-AC-1, D-19)
  ///
  /// In en, this message translates to:
  /// **'Lot / batch identifier'**
  String get activityLotBatchLabel;

  /// Field label for an activity's free-text notes attribute, shared by every type (#38/#39, FR-AC-1)
  ///
  /// In en, this message translates to:
  /// **'Notes'**
  String get activityNotesLabel;

  /// Validation message for a required activity attribute left empty (#39, FR-AC-2 AC: required attributes are validated before save)
  ///
  /// In en, this message translates to:
  /// **'This field is required.'**
  String get activityFieldRequired;

  /// Validation message for a text over its length limit, on any form (#1002, #1030)
  ///
  /// In en, this message translates to:
  /// **'This text is too long.'**
  String get activityFieldTooLong;

  /// Generic validation message for an activity attribute the client-side mirror (activity_attributes.dart) rejects for a reason other than being required (#39)
  ///
  /// In en, this message translates to:
  /// **'This value isn\'t valid.'**
  String get activityFieldInvalid;

  /// Confirmation toast after successfully saving a new activity, offline or online (#39, FR-OF-1)
  ///
  /// In en, this message translates to:
  /// **'Activity saved.'**
  String get activitySaveSuccess;

  /// Error toast when saving a new activity throws (#39)
  ///
  /// In en, this message translates to:
  /// **'Could not save the activity. Try again.'**
  String get activitySaveError;

  /// Empty state on the apiary detail page's activities section when the apiary has no activities at all yet (#42, FR-AC-5)
  ///
  /// In en, this message translates to:
  /// **'No activities logged for this apiary yet.'**
  String get apiaryActivitiesEmpty;

  /// Action at the foot of the apiary detail page's activities preview when it is capped — opens the full per-apiary activities list (#42, FR-AC-5). {count} is the total number of activities matching the current filters.
  ///
  /// In en, this message translates to:
  /// **'View all {count} activities'**
  String apiaryActivitiesViewAll(int count);

  /// Empty state on the main Activities tab when the organization has no activities at all yet (#43, FR-AC-6). Points at the tab's quick-add (#634) by describing the action and where it sits, NOT by naming a control: the shell renders a scope's single action as a direct FAB and two or more behind an “Actions” toggle (#347), so any hard-coded control label goes stale the moment the scope gains a second action (the same lesson as #636).
  ///
  /// In en, this message translates to:
  /// **'No activities yet. Add your first activity with the button below.'**
  String get activitiesEmpty;

  /// Header title and heading of the first step of the Activities tab's quick-add (#634, FR-AC-2): choosing which apiary the activity belongs to, before its type and fields
  ///
  /// In en, this message translates to:
  /// **'Which apiary?'**
  String get newActivityApiaryTitle;

  /// Instruction under the heading of the new-activity apiary step (#634)
  ///
  /// In en, this message translates to:
  /// **'Choose the apiary this activity belongs to.'**
  String get newActivityApiaryPrompt;

  /// Shown instead of the apiary step when the organization has no apiaries at all (#634): explains why the flow cannot continue and is paired with an action that opens the new-apiary form, so it is never a dead end
  ///
  /// In en, this message translates to:
  /// **'An activity is always recorded at an apiary, and you have none yet. Add your first apiary to get started.'**
  String get newActivityNoApiaries;

  /// Shown instead of the plain empty state when type/date-range filters are active but match nothing (#42/#43 AC: combined filters + empty/no-results state)
  ///
  /// In en, this message translates to:
  /// **'No activities match your filters.'**
  String get activitiesFilterNoResults;

  /// Error state on an activities list (#42/#43)
  ///
  /// In en, this message translates to:
  /// **'Could not load activities.'**
  String get activitiesError;

  /// Field label for the activity-type filter dropdown (#42/#43, FR-AC-5/FR-AC-6)
  ///
  /// In en, this message translates to:
  /// **'Type'**
  String get activityFilterTypeLabel;

  /// The activity-type filter's cleared/default option — no type filter applied (#42/#43)
  ///
  /// In en, this message translates to:
  /// **'All types'**
  String get activityFilterTypeAll;

  /// Field label for the date-range filter control (#42/#43, FR-AC-5/FR-AC-6)
  ///
  /// In en, this message translates to:
  /// **'Date range'**
  String get activityFilterDateRangeLabel;

  /// The date-range filter's cleared/default state — no date filter applied (#42/#43)
  ///
  /// In en, this message translates to:
  /// **'Any date'**
  String get activityFilterDateRangeUnset;

  /// The selected date range, both bounds already locale-formatted by the caller (#42/#43)
  ///
  /// In en, this message translates to:
  /// **'{start} – {end}'**
  String activityFilterDateRangeValue(String start, String end);

  /// Button that resets both the type and date-range filters at once (#42/#43)
  ///
  /// In en, this message translates to:
  /// **'Clear filters'**
  String get activityFilterClearAction;

  /// Attribution shown on an activity performed by the current caller (#44, FR-TEN-2) — matches the map screen's own 'You' marker label (apiaryMapUserLocationLabel) for consistency
  ///
  /// In en, this message translates to:
  /// **'You'**
  String get activityPerformedByYou;

  /// Attribution shown on an activity performed by another org member, identified by a short id fragment — there is no member-display-name lookup available anywhere in the app for a non-admin caller (#44, see activity_display.dart's doc comment)
  ///
  /// In en, this message translates to:
  /// **'Member {id}'**
  String activityPerformedByMember(String id);

  /// Fallback attribution for the brief local-only window before a freshly-created activity round-trips through sync and performed_by is populated server-side (#44)
  ///
  /// In en, this message translates to:
  /// **'Unknown'**
  String get activityPerformedByUnknown;

  /// Screen-reader label wrapping an activity row's attribution chip (#44, WCAG 2.2 AA)
  ///
  /// In en, this message translates to:
  /// **'Performed by: {who}'**
  String activityPerformedBySemanticLabel(String who);

  /// Fallback list-row summary for an activity with no type-specific attributes to show (e.g. a generic activity with no notes) (#42/#43)
  ///
  /// In en, this message translates to:
  /// **'No additional details'**
  String get activityNoAttributesSummary;

  /// Deliberately short label for the honey-supers count in the COMPACT (phone) activity row headline (#632). The long form the add/edit form and the detail screen use is activityHoneySupersLabel; at 375px that label alone fills the line.
  ///
  /// In en, this message translates to:
  /// **'Supers'**
  String get activityHeadlineSupersLabel;

  /// Compact activity-row headline for a harvest that recorded kilograms but no supers count (#632) — the unit carries the meaning, so no label is needed
  ///
  /// In en, this message translates to:
  /// **'{value} kg'**
  String activityHeadlineHoneyKgValue(String value);

  /// Deliberately short label for the feed amount in the COMPACT (phone) activity row headline (#632). The long form is activityFeedAmountLabel.
  ///
  /// In en, this message translates to:
  /// **'Amount'**
  String get activityHeadlineFeedAmountLabel;

  /// Error toast when loading an existing activity for editing throws (#40)
  ///
  /// In en, this message translates to:
  /// **'Could not load the activity.'**
  String get activityLoadError;

  /// Destructive button on the edit-activity form that opens the delete confirmation dialog (#41, FR-AC-4)
  ///
  /// In en, this message translates to:
  /// **'Delete activity'**
  String get deleteActivity;

  /// Confirmation toast after successfully deleting an activity, offline or online (#41, FR-OF-1)
  ///
  /// In en, this message translates to:
  /// **'Activity deleted.'**
  String get activityDeleteSuccess;

  /// Error toast when deleting an activity throws (#41)
  ///
  /// In en, this message translates to:
  /// **'Could not delete the activity. Try again.'**
  String get activityDeleteError;

  /// Title of the confirmation dialog shown before deleting an activity (#41 AC: a confirmation step to prevent accidental deletion)
  ///
  /// In en, this message translates to:
  /// **'Delete activity?'**
  String get deleteActivityConfirmTitle;

  /// Body of the confirmation dialog shown before deleting an activity (#41)
  ///
  /// In en, this message translates to:
  /// **'This permanently deletes this activity. This cannot be undone.'**
  String get deleteActivityConfirmMessage;

  /// Confirm action in the delete-activity confirmation dialog (#41)
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get deleteActivityConfirmAction;

  /// Cancel action in the delete-activity confirmation dialog (#41 AC: cancel is a no-op)
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get deleteActivityCancelAction;

  /// Floating action button to create a journey (#45, FR-JO-4)
  ///
  /// In en, this message translates to:
  /// **'Add journey'**
  String get addJourney;

  /// Create form app bar title (#45)
  ///
  /// In en, this message translates to:
  /// **'Add journey'**
  String get newJourneyTitle;

  /// Edit form app bar title (#45)
  ///
  /// In en, this message translates to:
  /// **'Edit journey'**
  String get editJourneyTitle;

  /// Empty state on the main Journeys tab when the organization has no journeys at all yet (#45, FR-JO-4)
  ///
  /// In en, this message translates to:
  /// **'No journeys yet. Tap “Add journey” to create one.'**
  String get journeysEmpty;

  /// Error state on the Journeys tab (#45)
  ///
  /// In en, this message translates to:
  /// **'Could not load journeys.'**
  String get journeysError;

  /// Shown instead of the plain empty state when date-range/activity-type filters are active but match nothing (#47 AC: combined filters + empty/no-results state)
  ///
  /// In en, this message translates to:
  /// **'No journeys match your filters.'**
  String get journeysFilterNoResults;

  /// Field label for the Journeys tab's activity-type filter dropdown (#47, FR-JO-2)
  ///
  /// In en, this message translates to:
  /// **'Type'**
  String get journeyFilterTypeLabel;

  /// The Journeys tab's activity-type filter's cleared/default option — no type filter applied (#47)
  ///
  /// In en, this message translates to:
  /// **'All types'**
  String get journeyFilterTypeAll;

  /// Field label for the Journeys tab's status filter dropdown (#658, D-35) — its options are the cleared 'All statuses' plus each journey status (Open/Closed, journeyStatusOpenLabel/journeyStatusClosedLabel)
  ///
  /// In en, this message translates to:
  /// **'Status'**
  String get journeyFilterStatusLabel;

  /// The Journeys tab's status filter's cleared/default option — no status filter applied, so open and closed journeys both show (#658, D-35)
  ///
  /// In en, this message translates to:
  /// **'All statuses'**
  String get journeyFilterStatusAll;

  /// Field label for the Journeys tab's date-range filter control (#47, FR-JO-2)
  ///
  /// In en, this message translates to:
  /// **'Date range'**
  String get journeyFilterDateRangeLabel;

  /// The Journeys tab's date-range filter's cleared/default state — no date filter applied (#47)
  ///
  /// In en, this message translates to:
  /// **'Any date'**
  String get journeyFilterDateRangeUnset;

  /// The Journeys tab's selected date range, both bounds already locale-formatted by the caller (#47)
  ///
  /// In en, this message translates to:
  /// **'{start} – {end}'**
  String journeyFilterDateRangeValue(String start, String end);

  /// Button that resets the Journeys tab's type, status and date-range filters at once (#47, #658)
  ///
  /// In en, this message translates to:
  /// **'Clear filters'**
  String get journeyFilterClearAction;

  /// Per-row plan-vs-done progress badge on the Journeys tab (#47, FR-JO-2 — 'feitos/planeados'): how many of the journey's planned apiaries already have a matching recorded activity, out of the total planned. Only shown when planned > 0.
  ///
  /// In en, this message translates to:
  /// **'{done}/{planned} apiaries visited'**
  String journeyProgressBadge(int done, int planned);

  /// Field label for a journey's name on the create/edit form (#45, FR-JO-4)
  ///
  /// In en, this message translates to:
  /// **'Name'**
  String get journeyNameLabel;

  /// Validation message when a journey's name is left empty (#45)
  ///
  /// In en, this message translates to:
  /// **'Name is required.'**
  String get journeyNameRequired;

  /// Field label for a journey's one main activity type on the create/edit form (#45, FR-JO-4, D-21)
  ///
  /// In en, this message translates to:
  /// **'Main activity type'**
  String get journeyMainActivityTypeLabel;

  /// Section label above the apiary multi-select picker on the journey create/edit form (#45, FR-JO-4)
  ///
  /// In en, this message translates to:
  /// **'Apiaries to visit'**
  String get journeyApiariesLabel;

  /// Shown in the apiary multi-select picker when the organization has no apiaries at all yet (#45)
  ///
  /// In en, this message translates to:
  /// **'No apiaries yet — add one from the Apiaries tab first.'**
  String get journeyApiariesNoneAvailable;

  /// Bulk action in the journey apiary picker that selects every apiary matching the current search filter (#425, FR-JO-4)
  ///
  /// In en, this message translates to:
  /// **'Select all'**
  String get journeyApiariesSelectAll;

  /// Bulk action in the journey apiary picker that clears the whole apiary selection (#425, FR-JO-4)
  ///
  /// In en, this message translates to:
  /// **'Clear all'**
  String get journeyApiariesClearAll;

  /// Running count below the apiary multi-select picker (#45)
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No apiaries selected} =1{1 apiary selected} other{{count} apiaries selected}}'**
  String journeyApiariesSelectedCount(int count);

  /// Section header on the journey create/edit form and quick-create sheet above the optional subtype attribute defaults (#385)
  ///
  /// In en, this message translates to:
  /// **'Defaults for activities'**
  String get journeyDefaultAttributesSectionLabel;

  /// Dropdown option that clears an optional journey default-attribute field (#385)
  ///
  /// In en, this message translates to:
  /// **'Not set'**
  String get journeyDefaultsNotSetOption;

  /// Error toast when loading an existing journey for editing throws (#45)
  ///
  /// In en, this message translates to:
  /// **'Could not load the journey.'**
  String get journeyLoadError;

  /// Success toast after creating or updating a journey (#45)
  ///
  /// In en, this message translates to:
  /// **'Journey saved.'**
  String get journeySaveSuccess;

  /// Error toast when saving a journey throws (#45)
  ///
  /// In en, this message translates to:
  /// **'Could not save the journey. Try again.'**
  String get journeySaveError;

  /// Button on the edit-journey form that closes an open journey (#45, D-21)
  ///
  /// In en, this message translates to:
  /// **'Close journey'**
  String get closeJourneyAction;

  /// Success toast after closing a journey (#45, D-21)
  ///
  /// In en, this message translates to:
  /// **'Journey closed.'**
  String get journeyCloseSuccess;

  /// Error toast when closing a journey throws (#45, D-21)
  ///
  /// In en, this message translates to:
  /// **'Could not close the journey. Try again.'**
  String get journeyCloseError;

  /// Title of the dialog that confirms closing a journey (#752)
  ///
  /// In en, this message translates to:
  /// **'Close journey?'**
  String get closeJourneyConfirmTitle;

  /// Body of the close-journey confirmation dialog: what closing changes and that it can be undone
  ///
  /// In en, this message translates to:
  /// **'It will be hidden by default when you record an activity. You can reopen it later.'**
  String get closeJourneyConfirmMessage;

  /// Button that dismisses the close-journey confirmation dialog
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get closeJourneyCancelAction;

  /// Button that reopens a closed journey, on the journey edit form
  ///
  /// In en, this message translates to:
  /// **'Reopen journey'**
  String get reopenJourneyAction;

  /// Toast shown after a journey is reopened
  ///
  /// In en, this message translates to:
  /// **'Journey reopened.'**
  String get journeyReopenSuccess;

  /// Toast shown when reopening a journey fails
  ///
  /// In en, this message translates to:
  /// **'Could not reopen the journey. Try again.'**
  String get journeyReopenError;

  /// Display label for a journey's open status (#45, D-21)
  ///
  /// In en, this message translates to:
  /// **'Open'**
  String get journeyStatusOpenLabel;

  /// Display label for a journey's closed status (#45, D-21)
  ///
  /// In en, this message translates to:
  /// **'Closed'**
  String get journeyStatusClosedLabel;

  /// Screen-reader label for the journey edit form's status chip (#45, D-21)
  ///
  /// In en, this message translates to:
  /// **'Status: {label}'**
  String journeyStatusSemanticLabel(String label);

  /// Destructive button on the edit-journey form that opens the delete confirmation dialog (#45, FR-JO-4)
  ///
  /// In en, this message translates to:
  /// **'Delete journey'**
  String get deleteJourney;

  /// Success toast after deleting a journey (#45)
  ///
  /// In en, this message translates to:
  /// **'Journey deleted.'**
  String get journeyDeleteSuccess;

  /// Error toast when deleting a journey throws (#45)
  ///
  /// In en, this message translates to:
  /// **'Could not delete the journey. Try again.'**
  String get journeyDeleteError;

  /// Title of the confirmation dialog shown before deleting a journey (#45, mirrors deleteActivityConfirmTitle)
  ///
  /// In en, this message translates to:
  /// **'Delete journey?'**
  String get deleteJourneyConfirmTitle;

  /// Body of the confirmation dialog shown before deleting a journey (#45)
  ///
  /// In en, this message translates to:
  /// **'This permanently deletes this journey. This cannot be undone.'**
  String get deleteJourneyConfirmMessage;

  /// Confirm action in the delete-journey confirmation dialog (#45)
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get deleteJourneyConfirmAction;

  /// Cancel action in the delete-journey confirmation dialog (#45 AC: cancel is a no-op)
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get deleteJourneyCancelAction;

  /// Section label above the journey attachment summary on the add-activity form (#46, FR-JO-1, D-21)
  ///
  /// In en, this message translates to:
  /// **'Journey'**
  String get journeyAttachmentLabel;

  /// Shown in the journey attachment summary when no journey is currently selected (either an auto-match miss, or the user explicitly deselected) (#46)
  ///
  /// In en, this message translates to:
  /// **'No journey attached'**
  String get journeyAttachmentNone;

  /// Small hint shown under the attached journey's name when it was auto-selected by the app (not explicitly chosen by the user) (#46, FR-JO-1, D-21)
  ///
  /// In en, this message translates to:
  /// **'Auto-selected — matches this apiary and activity type.'**
  String get journeyAttachmentAutoSelectedHint;

  /// Button that opens the journey picker to switch/select a journey on the add-activity form (#46)
  ///
  /// In en, this message translates to:
  /// **'Change'**
  String get journeyAttachmentChangeAction;

  /// Button that deselects the currently-attached journey on the add-activity form (#46 AC: the user can deselect the pre-filled journey)
  ///
  /// In en, this message translates to:
  /// **'Remove'**
  String get journeyAttachmentRemoveAction;

  /// Title of the journey picker bottom sheet (#46)
  ///
  /// In en, this message translates to:
  /// **'Choose a journey'**
  String get journeyPickerTitle;

  /// Error state inside the journey picker bottom sheet (#46)
  ///
  /// In en, this message translates to:
  /// **'Could not load journeys.'**
  String get journeyPickerError;

  /// The explicit "no journey" option, always the first row in the journey picker (#46 AC: the user can deselect the pre-filled journey)
  ///
  /// In en, this message translates to:
  /// **'No journey'**
  String get journeyPickerNoneOption;

  /// Shown in the journey picker when there are no open matching journeys to list (auto-match miss) and "show hidden journeys" is off (#46)
  ///
  /// In en, this message translates to:
  /// **'No open journeys match this apiary and activity type yet.'**
  String get journeyPickerNoOpenMatches;

  /// Toggle in the journey picker that reveals closed matching journeys, normally hidden by default (#46, D-21)
  ///
  /// In en, this message translates to:
  /// **'Show hidden journeys'**
  String get journeyPickerShowHiddenToggle;

  /// Toggle in the journey picker that reveals open, type-matching journeys whose plan does not include the current apiary; picking one attaches the activity and adds the apiary to that journey's plan (#440, D-31)
  ///
  /// In en, this message translates to:
  /// **'Show journeys that didn\'t plan this apiary'**
  String get journeyPickerShowUnplannedToggle;

  /// Screen-reader label for a journey's row in the relaxed "didn't plan this apiary" list, disclosing that picking it also adds the current apiary to the journey's plan (#440, D-31)
  ///
  /// In en, this message translates to:
  /// **'{name}, will add this apiary to the plan'**
  String journeyPickerUnplannedOptionSemanticLabel(String name);

  /// Short visual badge on a journey row in the relaxed "didn't plan this apiary" list, marking that picking it adds the current apiary to that journey's plan (#440, D-31)
  ///
  /// In en, this message translates to:
  /// **'Adds apiary'**
  String get journeyPickerAddsApiaryBadge;

  /// Screen-reader label for a closed journey's row in the picker, once revealed via the show-hidden toggle (#46, D-21)
  ///
  /// In en, this message translates to:
  /// **'{name}, closed journey'**
  String journeyPickerClosedOptionSemanticLabel(String name);

  /// The inline create-new-journey shortcut row at the bottom of the journey picker (#46 AC)
  ///
  /// In en, this message translates to:
  /// **'Add a new journey'**
  String get journeyPickerCreateNewAction;

  /// Title of the inline quick-create-journey bottom sheet, opened from the journey picker (#46 AC)
  ///
  /// In en, this message translates to:
  /// **'Add journey'**
  String get journeyQuickCreateTitle;

  /// Cancel action on the inline quick-create-journey sheet — closes it without creating anything (#46)
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get journeyQuickCreateCancelAction;

  /// Title of the confirm-to-proceed dialog shown when saving an activity against a closed journey (#46 AC, D-21)
  ///
  /// In en, this message translates to:
  /// **'This journey is closed'**
  String get closedJourneyConfirmTitle;

  /// Body of the confirm-to-proceed dialog shown when saving an activity against a closed journey (#46 AC: "this journey is closed — add anyway?")
  ///
  /// In en, this message translates to:
  /// **'\"{journeyName}\" is closed. Add this activity to it anyway?'**
  String closedJourneyConfirmMessage(String journeyName);

  /// Cancel action in the closed-journey confirm dialog — stays on the form, nothing is saved (#46)
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get closedJourneyConfirmCancelAction;

  /// Confirm action in the closed-journey confirm dialog — proceeds with saving the activity against the closed journey (#46 AC)
  ///
  /// In en, this message translates to:
  /// **'Add anyway'**
  String get closedJourneyConfirmAddAction;

  /// Title of the confirm-to-proceed dialog shown when saving an EDITED activity whose journey attachment differs from the one it was loaded with (#387)
  ///
  /// In en, this message translates to:
  /// **'Change journey attachment?'**
  String get journeyRelinkConfirmTitle;

  /// Body of the journey-relink confirm dialog, naming both the old and new journey (#387) — either may be the localized "No journey" string (journeyPickerNoneOption) rather than a real journey name
  ///
  /// In en, this message translates to:
  /// **'This activity will move from \"{oldJourneyName}\" to \"{newJourneyName}\".'**
  String journeyRelinkConfirmMessage(
    String oldJourneyName,
    String newJourneyName,
  );

  /// Cancel action in the journey-relink confirm dialog — stays on the form, the activity's journey attachment is left unchanged (#387)
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get journeyRelinkConfirmCancelAction;

  /// Confirm action in the journey-relink confirm dialog — proceeds with saving the activity's new journey attachment (#387)
  ///
  /// In en, this message translates to:
  /// **'Confirm'**
  String get journeyRelinkConfirmConfirmAction;

  /// Heading above the journey stats section (#49, FR-JO-1) — apiaries visited, hives harvested, honey collected, média alças/colmeia
  ///
  /// In en, this message translates to:
  /// **'Journey stats'**
  String get journeyStatsSectionTitle;

  /// Error state when loading a journey's aggregated stats throws (#49)
  ///
  /// In en, this message translates to:
  /// **'Could not load journey stats.'**
  String get journeyStatsError;

  /// Stat card label for the apiaries-visited-vs-planned metric (#49, FR-JO-1), matching the Melargil prototype's "apiários visitados" card
  ///
  /// In en, this message translates to:
  /// **'Apiaries visited'**
  String get journeyStatsApiariesVisitedLabel;

  /// Value shown on the apiaries-visited stat card, e.g. "3/5" (#49, FR-JO-1). Locale-grouped via decimalPattern (#624)
  ///
  /// In en, this message translates to:
  /// **'{done}/{planned}'**
  String journeyStatsApiariesVisitedValue(int done, int planned);

  /// Stat card label for Σ hives_involved across the journey's harvest activities (#49, D-2), matching the prototype's "colmeias trabalhadas" card
  ///
  /// In en, this message translates to:
  /// **'Hives harvested'**
  String get journeyStatsHivesHarvestedLabel;

  /// Stat card label for Σ honey_kg across the journey's harvest activities (#49), matching the prototype's "mel colhido" card
  ///
  /// In en, this message translates to:
  /// **'Honey collected'**
  String get journeyStatsHoneyCollectedLabel;

  /// Value shown on the honey-collected stat card, e.g. "12.5 kg" — kg is already locale-formatted by the caller (LocaleFormatting) (#49)
  ///
  /// In en, this message translates to:
  /// **'{kg} kg'**
  String journeyStatsHoneyCollectedValue(String kg);

  /// Stat card label for Σ honey_supers ÷ Σ hives_involved across the journey's harvest activities (#49). Localized like every other stat label (#382) — previously left in Portuguese by mistake.
  ///
  /// In en, this message translates to:
  /// **'Avg. supers/hive'**
  String get journeyStatsAverageSupersLabel;

  /// Shown instead of a number on the média alças/colmeia stat card when there is no hive-count denominator yet — zero harvest activities, or every one has a null/zero hives_involved (#49, NFR-TST-1's no-divide-by-zero case)
  ///
  /// In en, this message translates to:
  /// **'No data yet'**
  String get journeyStatsAverageSupersNoData;

  /// Summary line below the stat cards showing how many planned apiaries have no matching activity yet (#49, FR-JO-1: "how much is still missing, planned vs. done"). Locale-grouped via decimalPattern (#624)
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{All planned apiaries visited} =1{1 apiary still missing} other{{count} apiaries still missing}}'**
  String journeyStatsMissingLabel(int count);

  /// Stat card label for hive-level completion (#391): Σ hives_involved across the journey's activities of every type vs. the total hive count of the currently-planned apiaries
  ///
  /// In en, this message translates to:
  /// **'Hives worked'**
  String get journeyStatsHivesWorkedLabel;

  /// Value on the hives-worked stat card (#391), e.g. "12/40" — planned is already the localized "no data" placeholder or an already-locale-formatted number by the time it reaches this template (#624). Locale-grouped via decimalPattern (#624)
  ///
  /// In en, this message translates to:
  /// **'{worked}/{planned}'**
  String journeyStatsHivesWorkedValue(int worked, String planned);

  /// Placeholder standing in for the hives-planned denominator (#391) when none of the journey's currently-planned apiaries has a hive counter row yet — a genuine "no data" state, never a fake 0
  ///
  /// In en, this message translates to:
  /// **'—'**
  String get journeyStatsHivesWorkedNoData;

  /// Button at the foot of the #49 stats section that opens the #391 per-apiary breakdown screen
  ///
  /// In en, this message translates to:
  /// **'More stats'**
  String get journeyStatsMoreAction;

  /// Shell app bar title for the #391 per-apiary breakdown route (/journeys/:id/stats)
  ///
  /// In en, this message translates to:
  /// **'More stats'**
  String get journeyStatsDetailTitle;

  /// The #391 breakdown screen's visited-filter segment showing every apiary in the journey's scope
  ///
  /// In en, this message translates to:
  /// **'All'**
  String get journeyStatsDetailFilterAll;

  /// The #391 breakdown screen's visited-filter segment showing only visited apiaries
  ///
  /// In en, this message translates to:
  /// **'Visited'**
  String get journeyStatsDetailFilterVisited;

  /// The #391 breakdown screen's visited-filter segment showing only apiaries with no attributed activity yet
  ///
  /// In en, this message translates to:
  /// **'Not visited'**
  String get journeyStatsDetailFilterNotVisited;

  /// Label on the #391 breakdown screen's sort field
  ///
  /// In en, this message translates to:
  /// **'Sort by'**
  String get journeyStatsDetailSortLabel;

  /// The #391 breakdown screen's sort option: alphabetical by apiary name (always offered, every journey type)
  ///
  /// In en, this message translates to:
  /// **'Name'**
  String get journeyStatsDetailSortName;

  /// The #391 breakdown screen's sort option for a harvest journey: kg of honey per hive, descending, nulls last
  ///
  /// In en, this message translates to:
  /// **'Kg/hive'**
  String get journeyStatsDetailSortKgPerHive;

  /// The #391 breakdown screen's sort option for a harvest journey: honey supers per hive, descending, nulls last
  ///
  /// In en, this message translates to:
  /// **'Supers/hive'**
  String get journeyStatsDetailSortSupersPerHive;

  /// The #391 breakdown screen's sort option for a feeding journey: total feed amount, descending
  ///
  /// In en, this message translates to:
  /// **'Feed amount'**
  String get journeyStatsDetailSortFeedAmount;

  /// The #391 breakdown screen's sort option for a treatment journey: hives involved in treatment, descending
  ///
  /// In en, this message translates to:
  /// **'Hives involved'**
  String get journeyStatsDetailSortHivesInvolved;

  /// The #391 breakdown screen's empty state when the visited/not-visited filter matches nothing
  ///
  /// In en, this message translates to:
  /// **'No apiaries match the current filter.'**
  String get journeyStatsDetailEmpty;

  /// The #391 breakdown screen's per-apiary card metric label for the apiary's current hive count
  ///
  /// In en, this message translates to:
  /// **'Current hives'**
  String get journeyStatsDetailHiveCountLabel;

  /// The #391 breakdown screen's per-apiary card metric label for the apiary's Σ honey_kg (harvest journeys)
  ///
  /// In en, this message translates to:
  /// **'Honey (kg)'**
  String get journeyStatsDetailHoneyKgLabel;

  /// The #391 breakdown screen's per-apiary card metric label for the apiary's Σ honey_supers (harvest journeys)
  ///
  /// In en, this message translates to:
  /// **'Supers'**
  String get journeyStatsDetailSupersLabel;

  /// The #391 breakdown screen's per-apiary card metric label for the apiary's own kg-of-honey-per-hive average (harvest journeys)
  ///
  /// In en, this message translates to:
  /// **'Kg/hive'**
  String get journeyStatsDetailKgPerHiveLabel;

  /// The #391 breakdown screen's per-apiary card metric label for the apiary's own supers-per-hive average (harvest journeys)
  ///
  /// In en, this message translates to:
  /// **'Supers/hive'**
  String get journeyStatsDetailSupersPerHiveLabel;

  /// The #391 breakdown screen's per-apiary card metric label for the apiary's Σ feed_amount (feeding journeys)
  ///
  /// In en, this message translates to:
  /// **'Feed amount'**
  String get journeyStatsDetailFeedAmountLabel;

  /// The #391 breakdown screen's per-apiary card metric label for the apiary's Σ hives_involved across its harvest or treatment activities
  ///
  /// In en, this message translates to:
  /// **'Hives involved'**
  String get journeyStatsDetailHivesInvolvedLabel;

  /// Placeholder for a per-apiary card's kg/hive or supers/hive metric (#391) when the apiary has no hive-count denominator yet — never a fake 0
  ///
  /// In en, this message translates to:
  /// **'—'**
  String get journeyStatsDetailNoDataValue;

  /// The #391 breakdown screen's header summary row for a feeding journey: Σ feed_amount across every apiary
  ///
  /// In en, this message translates to:
  /// **'Total feed amount: {amount}'**
  String journeyStatsDetailFeedingSummary(String amount);

  /// The #391 breakdown screen's header summary row for a treatment journey: how many planned apiaries have at least one treatment-type activity. Locale-grouped via decimalPattern (#624)
  ///
  /// In en, this message translates to:
  /// **'{treated}/{planned} apiaries treated'**
  String journeyStatsDetailTreatedSummary(int treated, int planned);

  /// Shell app bar title for the journey detail route (#48, FR-JO-3) — a generic, not per-instance, title mirroring apiaryDetailTitle/activityDetailTitle's own convention; the specific journey's name renders in the page body itself
  ///
  /// In en, this message translates to:
  /// **'Journey'**
  String get journeyDetailTitle;

  /// Floating action button on the journey detail page that opens the existing edit form (#48) — mirrors editApiaryAction
  ///
  /// In en, this message translates to:
  /// **'Edit journey'**
  String get editJourneyAction;

  /// Muted summary line under the type label on the journey detail page's hero card, listing the journey's set subtype attribute defaults (#385) — e.g. "Defaults: Apivar/amitraz · Varroose"; not rendered at all when the journey has none set
  ///
  /// In en, this message translates to:
  /// **'Defaults: {values}'**
  String journeyDetailDefaultAttributesLabel(String values);

  /// Section heading above the journey detail page's per-apiary list (#48, FR-JO-3)
  ///
  /// In en, this message translates to:
  /// **'Apiaries'**
  String get journeyDetailApiariesTitle;

  /// Placeholder apiary card title when an activity's apiary_id can't be resolved against the currently-loaded apiary list — e.g. the apiary was deleted since, or apiariesStreamProvider hasn't emitted yet (#48) — never a raw internal id
  ///
  /// In en, this message translates to:
  /// **'Unknown apiary'**
  String get journeyDetailApiaryNameUnknown;

  /// Badge on a journey detail apiary card once it has at least one activity attributed to this journey via the stored journey_id (#48 AC: planned vs. actual)
  ///
  /// In en, this message translates to:
  /// **'Visited'**
  String get journeyDetailApiaryVisitedBadge;

  /// Badge on a journey detail apiary card that's in the journey's plan but has no attributed activity yet (#48 AC: planned vs. actual)
  ///
  /// In en, this message translates to:
  /// **'Planned'**
  String get journeyDetailApiaryPlannedBadge;

  /// Placeholder shown under a planned-only apiary card on the journey detail page, in place of an activity list (#48 AC: planned items clearly distinguished from completed ones)
  ///
  /// In en, this message translates to:
  /// **'Not visited yet'**
  String get journeyDetailApiaryNotVisitedYet;

  /// Empty state on the journey detail page's apiaries section — the edge case of a journey with no plan and no attributed activities (#48)
  ///
  /// In en, this message translates to:
  /// **'No apiaries in this journey yet.'**
  String get journeyDetailApiariesEmpty;

  /// Empty state on the main Todos tab when the organization has no todos at all yet (#53, FR-TD-1)
  ///
  /// In en, this message translates to:
  /// **'No todos yet.'**
  String get todosEmpty;

  /// Shown instead of the plain empty state when status/priority/due-date filters are active but match nothing (#53 AC: combined filters + empty/no-results state)
  ///
  /// In en, this message translates to:
  /// **'No todos match your filters.'**
  String get todosFilterNoResults;

  /// Error state on the main Todos tab (#53)
  ///
  /// In en, this message translates to:
  /// **'Could not load todos.'**
  String get todosError;

  /// Field label for the Todos tab's status filter dropdown (#53, FR-TD-1)
  ///
  /// In en, this message translates to:
  /// **'Status'**
  String get todoFilterStatusLabel;

  /// The status filter's cleared/default option — no status filter applied (#53)
  ///
  /// In en, this message translates to:
  /// **'All'**
  String get todoFilterStatusAll;

  /// Status filter option / status word for a todo that is neither done nor overdue (#53 AC: distinguishes open, completed, overdue)
  ///
  /// In en, this message translates to:
  /// **'Open'**
  String get todoFilterStatusOpen;

  /// Status filter option for the overdue-or-due-soon preset — the same set Home's tasks section shows, per todo_due.dart's todoDueBucket (#661, D-35). A preset spanning two lifecycle states, not a status word for a single todo
  ///
  /// In en, this message translates to:
  /// **'Needs attention'**
  String get todoFilterStatusNeedsAttention;

  /// Status filter option / status word for an open todo whose due date has passed (#53 AC: overdue, feeds FR-AI-1's later "overdue todos" example)
  ///
  /// In en, this message translates to:
  /// **'Overdue'**
  String get todoFilterStatusOverdue;

  /// Status filter option / status word for a done todo — the display label for the underlying 'done' status value (#50/#53)
  ///
  /// In en, this message translates to:
  /// **'Completed'**
  String get todoFilterStatusDone;

  /// Field label for the Todos tab's priority filter dropdown (#53, FR-TD-1)
  ///
  /// In en, this message translates to:
  /// **'Priority'**
  String get todoFilterPriorityLabel;

  /// The priority filter's cleared/default option — no priority filter applied (#53)
  ///
  /// In en, this message translates to:
  /// **'All priorities'**
  String get todoFilterPriorityAll;

  /// Display label for the 'low' todo priority level (#50/#53, D-20)
  ///
  /// In en, this message translates to:
  /// **'Low'**
  String get todoPriorityLowLabel;

  /// Display label for the 'medium' todo priority level (#50/#53, D-20)
  ///
  /// In en, this message translates to:
  /// **'Medium'**
  String get todoPriorityMediumLabel;

  /// Display label for the 'high' todo priority level (#50/#53, D-20)
  ///
  /// In en, this message translates to:
  /// **'High'**
  String get todoPriorityHighLabel;

  /// Field label for the Todos tab's due-date filter dropdown (#53, FR-TD-1)
  ///
  /// In en, this message translates to:
  /// **'Due'**
  String get todoFilterDueLabel;

  /// The due-date filter's cleared/default option — no due-date filter applied (#53)
  ///
  /// In en, this message translates to:
  /// **'Any date'**
  String get todoFilterDueAny;

  /// Due-date filter preset matching todos due today (#53)
  ///
  /// In en, this message translates to:
  /// **'Due today'**
  String get todoFilterDueToday;

  /// Due-date filter preset matching todos due within the current calendar week, Monday–Sunday (#53, feeds FR-AI-1's later "due in the next week" example)
  ///
  /// In en, this message translates to:
  /// **'Due this week'**
  String get todoFilterDueThisWeek;

  /// Due-date filter preset matching todos due within the current calendar month (#53)
  ///
  /// In en, this message translates to:
  /// **'Due this month'**
  String get todoFilterDueThisMonth;

  /// Button that resets the status/priority/due-date filters at once, without touching the sort selection (#53, mirrors activityFilterClearAction)
  ///
  /// In en, this message translates to:
  /// **'Clear filters'**
  String get todoFilterClearAction;

  /// Field label for the Todos tab's sort-field dropdown (#53 AC: sortable by due date, priority, and status)
  ///
  /// In en, this message translates to:
  /// **'Sort by'**
  String get todoSortFieldLabel;

  /// Sort-field option: order by due date (#53)
  ///
  /// In en, this message translates to:
  /// **'Due date'**
  String get todoSortFieldDueDate;

  /// Sort-field option: order by priority level (#53)
  ///
  /// In en, this message translates to:
  /// **'Priority'**
  String get todoSortFieldPriority;

  /// Sort-field option: order by lifecycle status — overdue, then open, then completed (#53)
  ///
  /// In en, this message translates to:
  /// **'Status'**
  String get todoSortFieldStatus;

  /// Current sort direction — also the direction-toggle button's tooltip/semantic label while ascending is active (#53)
  ///
  /// In en, this message translates to:
  /// **'Ascending'**
  String get todoSortDirectionAscendingLabel;

  /// Current sort direction — also the direction-toggle button's tooltip/semantic label while descending is active (#53)
  ///
  /// In en, this message translates to:
  /// **'Descending'**
  String get todoSortDirectionDescendingLabel;

  /// Semantics label for the Todos filter bar's sort-direction icon button (#635, FR-AX-1) — a Tooltip alone populates the semantics tooltip, not the label, so this composes an announced label from the current direction. {direction} is todoSortDirectionAscendingLabel or todoSortDirectionDescendingLabel, already localized.
  ///
  /// In en, this message translates to:
  /// **'Sort direction: {direction}'**
  String todoSortDirectionAction(String direction);

  /// Composes a Todos filter bar chip's visible AND announced text from its category label (e.g. todoFilterPriorityLabel) and its currently selected value (#635, FR-AX-1) — used for the priority/due/sort menu chips once a non-default value is selected.
  ///
  /// In en, this message translates to:
  /// **'{label}: {value}'**
  String todoFilterChipLabel(String label, String value);

  /// Shown in a todo row's subtitle in place of a formatted date when the todo has no due date (#53)
  ///
  /// In en, this message translates to:
  /// **'No due date'**
  String get todoDueDateUnset;

  /// Text of the overdue badge on a todo row — paired with a warning icon, never color alone (#53 AC, WCAG 2.2 AA 1.4.1)
  ///
  /// In en, this message translates to:
  /// **'Overdue'**
  String get todoOverdueBadge;

  /// Screen-reader label for a todo row's leading status icon — an open (not overdue, not done) row has no other visible status text (#53, WCAG 2.2 AA). {status} is one of todoFilterStatusOpen/Overdue/Done, already localized.
  ///
  /// In en, this message translates to:
  /// **'Status: {status}'**
  String todoStatusSemanticLabel(String status);

  /// Floating action button label to quick-create a todo (#52, FR-TD-1) — shown on the Todos tab's own FAB, the Apiaries tab's secondary FAB, and the apiary detail page's add-todo action
  ///
  /// In en, this message translates to:
  /// **'Add todo'**
  String get addTodo;

  /// Header title for the standalone todo-create route (#293) — reachable by direct navigation/deep-linking, distinct from #52's own quick-create sheet
  ///
  /// In en, this message translates to:
  /// **'Add todo'**
  String get newTodoTitle;

  /// Header title for the todo detail route (#293, FR-TD-1)
  ///
  /// In en, this message translates to:
  /// **'Todo'**
  String get todoDetailTitle;

  /// Header title for the todo edit route (#293, FR-TD-1)
  ///
  /// In en, this message translates to:
  /// **'Edit todo'**
  String get editTodoTitle;

  /// Label of the todo detail screen's edit FAB, routing to the edit form (#293)
  ///
  /// In en, this message translates to:
  /// **'Edit todo'**
  String get editTodoAction;

  /// Field label for a todo's required title, on the create/edit form (#293, FR-TD-1)
  ///
  /// In en, this message translates to:
  /// **'Title'**
  String get todoTitleLabel;

  /// Validation message when a todo's title is left blank on save (#293)
  ///
  /// In en, this message translates to:
  /// **'Title is required.'**
  String get todoTitleRequired;

  /// Field label for a todo's optional free-text description, on the form and the detail screen (#293, FR-TD-1)
  ///
  /// In en, this message translates to:
  /// **'Description'**
  String get todoDescriptionLabel;

  /// Fallback shown on the todo detail screen when the todo has no description (#293)
  ///
  /// In en, this message translates to:
  /// **'No description'**
  String get todoDescriptionUnset;

  /// Field label for a todo's optional due date, on the form and the detail screen (#293, FR-TD-1) — due dates may be in the future, unlike an activity's occurred-at date
  ///
  /// In en, this message translates to:
  /// **'Due date'**
  String get todoDueDateFieldLabel;

  /// Tooltip/semantic label for the icon button that clears a set due date on the todo form (#293)
  ///
  /// In en, this message translates to:
  /// **'Clear due date'**
  String get todoDueDateClearAction;

  /// Field label for a todo's priority dropdown, on the form and the detail screen (#293, FR-TD-1, D-20) — distinct from todoFilterPriorityLabel, the Todos tab's own filter dropdown
  ///
  /// In en, this message translates to:
  /// **'Priority'**
  String get todoPriorityFieldLabel;

  /// Field label for a todo's assignee picker, on the form and the detail screen (#293, FR-TD-1)
  ///
  /// In en, this message translates to:
  /// **'Assignee'**
  String get todoAssigneeFieldLabel;

  /// Field label for a todo's apiary-association picker, on the form and the detail screen (#293, #51, FR-TD-1)
  ///
  /// In en, this message translates to:
  /// **'Apiary'**
  String get todoApiaryFieldLabel;

  /// The assignee picker's clear row label, and the detail screen's fallback when a todo has no assignee (#293, FR-TD-1)
  ///
  /// In en, this message translates to:
  /// **'Unassigned'**
  String get todoAssigneeUnassigned;

  /// Fallback label for an assignee id not (yet) resolvable to a real name — offline, pre-first-fetch, or a removed member (#293, mirrors activityPerformedByMember). {id} is a short, non-spoofable id fragment, not the full id.
  ///
  /// In en, this message translates to:
  /// **'Member {id}'**
  String todoAssigneeUnknown(String id);

  /// Shown in the assignee picker when the org member roster hasn't loaded yet (offline / pre-first-fetch) — the Unassigned clear row still renders alongside this (#293)
  ///
  /// In en, this message translates to:
  /// **'No members available yet.'**
  String get todoAssigneeNoneAvailable;

  /// The apiary picker's clear row label, and the detail screen's fallback for a general, org-level todo with no apiary association (#293, #51, FR-TD-1)
  ///
  /// In en, this message translates to:
  /// **'No apiary'**
  String get todoApiaryNone;

  /// Fallback label on the todo detail screen for an apiary id no longer in the locally-synced apiary set — a stale reference to a since-deleted apiary (#293, mirrors todos_repository.dart's own doc comment on this exact case)
  ///
  /// In en, this message translates to:
  /// **'Unknown apiary'**
  String get todoApiaryUnknown;

  /// Heading above the todo detail screen's read-only field list (#293, mirrors activityDetailAttributesHeader)
  ///
  /// In en, this message translates to:
  /// **'Details'**
  String get todoDetailFieldsHeader;

  /// Detail-screen row label for a done todo's completion timestamp (#293) — worded distinctly from the plain status word todoFilterStatusDone ("Completed") so the two never collide on the same screen
  ///
  /// In en, this message translates to:
  /// **'Completed at'**
  String get todoCompletedAtLabel;

  /// Label of the complete/reopen toggle button while the todo is open (#293, FR-TD-1) — on both the detail screen and the form
  ///
  /// In en, this message translates to:
  /// **'Mark as complete'**
  String get todoCompleteAction;

  /// Label of the complete/reopen toggle button while the todo is done (#293, FR-TD-1) — on both the detail screen and the form
  ///
  /// In en, this message translates to:
  /// **'Reopen'**
  String get todoReopenAction;

  /// Success toast after completing a todo via the toggle (#293)
  ///
  /// In en, this message translates to:
  /// **'Todo marked complete.'**
  String get todoCompleteSuccess;

  /// Error toast when completing a todo fails (#293)
  ///
  /// In en, this message translates to:
  /// **'Could not update the todo. Try again.'**
  String get todoCompleteError;

  /// Success toast after reopening a todo via the toggle (#293)
  ///
  /// In en, this message translates to:
  /// **'Todo reopened.'**
  String get todoReopenSuccess;

  /// Error toast when reopening a todo fails (#293)
  ///
  /// In en, this message translates to:
  /// **'Could not update the todo. Try again.'**
  String get todoReopenError;

  /// Success toast after creating or editing a todo (#293, mirrors activitySaveSuccess's own create-and-update-share-one-message precedent)
  ///
  /// In en, this message translates to:
  /// **'Todo saved.'**
  String get todoSaveSuccess;

  /// Error toast when creating or editing a todo fails (#293)
  ///
  /// In en, this message translates to:
  /// **'Could not save the todo. Try again.'**
  String get todoSaveError;

  /// Error toast when the edit form's initial load of an existing todo fails (#293)
  ///
  /// In en, this message translates to:
  /// **'Could not load the todo.'**
  String get todoLoadError;

  /// Label of the delete button on the todo form (#293 AC: delete the todo from the form)
  ///
  /// In en, this message translates to:
  /// **'Delete todo'**
  String get deleteTodo;

  /// Success toast after deleting a todo (#293)
  ///
  /// In en, this message translates to:
  /// **'Todo deleted.'**
  String get todoDeleteSuccess;

  /// Error toast when deleting a todo fails (#293)
  ///
  /// In en, this message translates to:
  /// **'Could not delete the todo. Try again.'**
  String get todoDeleteError;

  /// Title of the delete-confirmation dialog on the todo form (#293)
  ///
  /// In en, this message translates to:
  /// **'Delete todo?'**
  String get deleteTodoConfirmTitle;

  /// Body of the delete-confirmation dialog on the todo form (#293)
  ///
  /// In en, this message translates to:
  /// **'This permanently deletes this todo. This cannot be undone.'**
  String get deleteTodoConfirmMessage;

  /// Confirm action of the todo delete-confirmation dialog (#293)
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get deleteTodoConfirmAction;

  /// Cancel action of the todo delete-confirmation dialog (#293) — always a no-op
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get deleteTodoCancelAction;

  /// Header of the per-entity change-history timeline section on an apiary/activity detail screen (#60, FR-HIS-1)
  ///
  /// In en, this message translates to:
  /// **'History'**
  String get historySectionTitle;

  /// App-bar title of the full per-entity history screen reached from the detail-screen section's view-all link (#60, FR-HIS-1)
  ///
  /// In en, this message translates to:
  /// **'History'**
  String get historyScreenTitle;

  /// Empty state of the history timeline (#60) — also what an offline device with no synced history slice shows, which is a legitimate empty result, not an error
  ///
  /// In en, this message translates to:
  /// **'No changes recorded yet.'**
  String get historyEmpty;

  /// Error state of the history timeline (#60)
  ///
  /// In en, this message translates to:
  /// **'Could not load history.'**
  String get historyError;

  /// Link from the capped history section on a detail screen to the full history screen (#60) — mirrors the activities section's own view-all affordance (#42)
  ///
  /// In en, this message translates to:
  /// **'View all'**
  String get historyViewAllAction;

  /// Timeline label for an audit_log change_type=create row (#60, history.md §3)
  ///
  /// In en, this message translates to:
  /// **'Created'**
  String get historyEventCreated;

  /// Timeline label for an audit_log change_type=update row (#60, history.md §3)
  ///
  /// In en, this message translates to:
  /// **'Updated'**
  String get historyEventUpdated;

  /// Timeline label for an audit_log change_type=delete row — a soft-delete tombstone (#60, history.md §3)
  ///
  /// In en, this message translates to:
  /// **'Deleted'**
  String get historyEventDeleted;

  /// Timeline label for a sync_conflict_log row: an offline edit that lost last-write-wins and was preserved rather than dropped (#60, history.md §6)
  ///
  /// In en, this message translates to:
  /// **'Superseded'**
  String get historyEventSuperseded;

  /// Fallback timeline label for an event kind this client version doesn't recognize (#60) — the vocabulary is extensible server-side (D-20), so an unknown kind degrades to a generic label instead of breaking the timeline
  ///
  /// In en, this message translates to:
  /// **'Changed'**
  String get historyEventUnknown;

  /// Sub-line of an update entry listing which fields changed (#60) — fields is already localized and comma-joined by the caller
  ///
  /// In en, this message translates to:
  /// **'Changed: {fields}'**
  String historyChangedFieldsValue(String fields);

  /// Sub-line of a superseded entry (#60, history.md §6 'your offline change was superseded by a newer value') — explains that the edit was kept in the record, not lost
  ///
  /// In en, this message translates to:
  /// **'Replaced by a newer version from another device.'**
  String get historySupersededDetail;

  /// History-entry actor when it is the signed-in user (#60) — mirrors activityPerformedByYou
  ///
  /// In en, this message translates to:
  /// **'You'**
  String get historyActorYou;

  /// History-entry actor fallback when the org roster has no display name for the user id (#60) — mirrors activityPerformedByMember; id is a short trailing id fragment
  ///
  /// In en, this message translates to:
  /// **'Member {id}'**
  String historyActorMember(String id);

  /// History-entry actor when the row carries no actor_user_id at all (#60) — history.md §3 allows a null actor
  ///
  /// In en, this message translates to:
  /// **'Unknown'**
  String get historyActorUnknown;

  /// Screen-reader label for one history timeline entry (#60, WCAG 2.2 AA) — collapses the visually-separate event/actor/time into one announcement; all three parts are already localized and formatted by the caller
  ///
  /// In en, this message translates to:
  /// **'{event}, {actor}, {timestamp}'**
  String historyEntrySemanticLabel(
    String event,
    String actor,
    String timestamp,
  );

  /// Localized name of the apiaries.location column when it appears in an update entry's changed-fields list (#60). Columns whose user-facing name already has a form label reuse that key instead (name, notes, place_label, hive_count, occurred_at) — only the gaps get a historyField* key of their own
  ///
  /// In en, this message translates to:
  /// **'Location'**
  String get historyFieldLocation;

  /// Localized name of the activities.type column in a changed-fields list (#60)
  ///
  /// In en, this message translates to:
  /// **'Activity type'**
  String get historyFieldActivityType;

  /// Localized name of the activities.attributes column (the per-type attribute bag) in a changed-fields list (#60)
  ///
  /// In en, this message translates to:
  /// **'Details'**
  String get historyFieldAttributes;

  /// Localized name of the activities.apiary_id column in a changed-fields list (#60)
  ///
  /// In en, this message translates to:
  /// **'Apiary'**
  String get historyFieldApiary;

  /// Localized name of the journeys.status column in a changed-fields list (#315)
  ///
  /// In en, this message translates to:
  /// **'Status'**
  String get historyFieldStatus;

  /// Title of the confirm-discard dialog shown when leaving an edit/create screen with unsaved changes (#345, FR-UX-1/FR-UX-2)
  ///
  /// In en, this message translates to:
  /// **'Discard changes?'**
  String get discardChangesTitle;

  /// Body of the confirm-discard dialog shown when leaving an edit/create screen with unsaved changes (#345)
  ///
  /// In en, this message translates to:
  /// **'You have unsaved changes. If you leave now, they will be lost.'**
  String get discardChangesMessage;

  /// Confirm action in the discard-changes dialog: leave the screen and lose unsaved edits (#345)
  ///
  /// In en, this message translates to:
  /// **'Discard'**
  String get discardChangesConfirmAction;

  /// Cancel action in the discard-changes dialog: stay on the screen, keeping unsaved edits (#345)
  ///
  /// In en, this message translates to:
  /// **'Keep editing'**
  String get discardChangesCancelAction;

  /// In-app toast for a todo newly crossing into its due-soon reminder window (#82, D-24, FR-TD-1) — org-wide, fired for every member who opens the app regardless of the todo's assignee (D-23)
  ///
  /// In en, this message translates to:
  /// **'\"{title}\" is due soon.'**
  String notificationTodoDueSoon(String title);

  /// In-app toast for a todo newly crossing into overdue (#82, D-24, FR-TD-1) — same org-wide audience as notificationTodoDueSoon
  ///
  /// In en, this message translates to:
  /// **'\"{title}\" is overdue.'**
  String notificationTodoOverdue(String title);

  /// In-app toast fired once when the device's sync state transitions from not-fully-synced (pending writes or a needs-fix rejection) to fully synced (#82, D-24)
  ///
  /// In en, this message translates to:
  /// **'All your changes are synced.'**
  String get notificationSyncCompleted;

  /// Home summary section header over the todos that are overdue or due soon (#658, D-35)
  ///
  /// In en, this message translates to:
  /// **'Todos needing attention'**
  String get homeTasksSectionTitle;

  /// Screen-reader label for the Home tasks section's count badge, which shows the bare number visually (#658, D-35, FR-AX-1)
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 todo needs attention} other{{count} todos need attention}}'**
  String homeTasksCountLabel(int count);

  /// Home tasks section footer link into the Todos list, counted with the section's OWN full set — overdue plus due-soon — because the link now opens /todos?status=needsAttention, which shows exactly that set (#661, #658, D-35)
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{View the todo} other{View all {count} todos}}'**
  String homeTasksViewAllAction(int count);

  /// Compact trailing badge on an overdue Home task row, paired with a warning icon so it never relies on colour alone (#658, D-35, WCAG 2.2 AA 1.4.1)
  ///
  /// In en, this message translates to:
  /// **'{days, plural, =1{1 d late} other{{days} d late}}'**
  String homeTodoOverdueBadge(int days);

  /// Screen-reader expansion of the abbreviated homeTodoOverdueBadge (#658, D-35, FR-AX-1)
  ///
  /// In en, this message translates to:
  /// **'{days, plural, =1{1 day overdue} other{{days} days overdue}}'**
  String homeTodoOverdueLabel(int days);

  /// Compact trailing badge on a Home task row that is due soon but not yet overdue (#658, D-35)
  ///
  /// In en, this message translates to:
  /// **'Soon'**
  String get homeTodoDueSoonBadge;

  /// Screen-reader expansion of the abbreviated homeTodoDueSoonBadge (#658, D-35, FR-AX-1)
  ///
  /// In en, this message translates to:
  /// **'Due soon'**
  String get homeTodoDueSoonLabel;

  /// Home summary section header over the journeys that are still open (#658, D-35)
  ///
  /// In en, this message translates to:
  /// **'Journeys in progress'**
  String get homeJourneysSectionTitle;

  /// Screen-reader label for the Home journeys section's count badge, which shows the bare number visually (#658, D-35, FR-AX-1)
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 journey in progress} other{{count} journeys in progress}}'**
  String homeJourneysCountLabel(int count);

  /// Home journeys section footer link into the Journeys list (#658, D-35)
  ///
  /// In en, this message translates to:
  /// **'View all journeys'**
  String get homeJourneysViewAllAction;

  /// Home summary section header over the apiaries with no recorded activity inside the recency window (#658, D-35)
  ///
  /// In en, this message translates to:
  /// **'Not visited recently'**
  String get homeApiariesSectionTitle;

  /// Screen-reader label for the Home apiaries section's count badge, which shows the bare number visually (#658, D-35, FR-AX-1)
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 apiary not visited recently} other{{count} apiaries not visited recently}}'**
  String homeApiariesCountLabel(int count);

  /// Subtitle of a Home apiary row that has never been visited — its own state, never rendered as '0 days ago' (#658, D-35)
  ///
  /// In en, this message translates to:
  /// **'No activity recorded yet'**
  String get homeApiaryNeverVisitedSubtitle;

  /// Compact trailing badge on a Home apiary row that has never been visited (#658, D-35)
  ///
  /// In en, this message translates to:
  /// **'Never'**
  String get homeApiaryNeverVisitedBadge;

  /// Subtitle of a Home apiary row showing when it was last visited, already formatted for the active locale (#658, D-35, NFR-I18N-1)
  ///
  /// In en, this message translates to:
  /// **'Last visit {date}'**
  String homeApiaryLastVisitSubtitle(String date);

  /// Compact trailing badge on a Home apiary row: whole days since its last recorded activity (#658, D-35)
  ///
  /// In en, this message translates to:
  /// **'{days, plural, =1{1 d} other{{days} d}}'**
  String homeApiaryStaleBadge(int days);

  /// Screen-reader expansion of the abbreviated homeApiaryStaleBadge (#658, D-35, FR-AX-1)
  ///
  /// In en, this message translates to:
  /// **'{days, plural, =1{1 day since the last visit} other{{days} days since the last visit}}'**
  String homeApiaryStaleLabel(int days);

  /// Home's first-run state (#658, D-35): the org owns no records at all, so Home shows one message and one action instead of three empty sections
  ///
  /// In en, this message translates to:
  /// **'Let\'s set up your first apiary.\n\nOnce you add an apiary and start recording activities, this screen shows what needs your attention.'**
  String get homeFirstRunMessage;

  /// The single action on Home's first-run state, opening the apiary create form (#658, D-35)
  ///
  /// In en, this message translates to:
  /// **'Add your first apiary'**
  String get homeFirstRunAction;

  /// Home's all-clear state (#658, D-35): the org has data but nothing matched any section. Names the recency window so the threshold is discoverable; {days} is apiaryVisitRecencyDays, never hardcoded here. Pluralized because that constant is D-35's own adjustable default — at 1 an unpluralized placeholder reads 'the last 1 days'
  ///
  /// In en, this message translates to:
  /// **'Nothing needs your attention.\n\nNo todo is overdue or due soon, no journey is open, and every apiary has been visited in {days, plural, =1{the last day} other{the last {days} days}}.'**
  String homeAllClearMessage(int days);

  /// Home's data-unavailable state (#658 review, D-35): every local query failed, so Home knows nothing. Replaces the first-run state it used to settle on permanently — same notify-and-fix voice as the sync needs-fix screen, one honest sentence rather than an error dump
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t read the data stored on this device.\n\nHome can\'t show what needs your attention until that\'s fixed. Try again. If it still fails, reopen the app.'**
  String get homeUnavailableMessage;

  /// Notice above Home's sections when SOME local queries failed while others resolved (#658 review, D-35): the sections that loaded still show, but the screen admits the rest is missing or frozen rather than passing it off as empty
  ///
  /// In en, this message translates to:
  /// **'Some data couldn\'t be read on this device, so this may be incomplete.'**
  String get homeUnavailableNotice;

  /// Affordance on a confirmation toast whose message was capped at two lines; opens the full text (#790)
  ///
  /// In en, this message translates to:
  /// **'Details'**
  String get toastDetailsAction;

  /// Dismisses the dialog showing a toast's full message (#790)
  ///
  /// In en, this message translates to:
  /// **'Close'**
  String get toastDetailsCloseAction;

  /// The shell header's title on the not-found screen (#638). A short noun phrase like every other entry in app_shell's `_titleFor`, not a sentence: the body message carries the explanation. Replaces go_router's untranslated 'Page Not Found' fallback
  ///
  /// In en, this message translates to:
  /// **'Not found'**
  String get notFoundTitle;

  /// Body of the not-found screen (#638), rendered as the screen's EmptyState message: says what happened in the user's own terms and points at the shell's navigation, which this screen keeps. Deliberately does not name the attempted location — that is diagnostics, not something the user can act on
  ///
  /// In en, this message translates to:
  /// **'The link you followed doesn\'t lead anywhere in the app.\n\nIt may be out of date, or whatever it pointed to may have been deleted. Nothing else has changed — carry on from Home, or from any other area.'**
  String get notFoundMessage;

  /// Primary action on the not-found screen (#638) — the in-body exit, beside the shell's own back control
  ///
  /// In en, this message translates to:
  /// **'Go to Home'**
  String get notFoundHomeAction;

  /// Title of the message over the app while another tab has it open with another version of the sync library (#1067)
  ///
  /// In en, this message translates to:
  /// **'Close the other tabs to continue'**
  String get otherVersionTitle;

  /// Body of that message; the waiting tab may itself be the old one
  ///
  /// In en, this message translates to:
  /// **'Another tab or window has a different version of BeekeepingIT open. Save what you are doing there and close it, or reload this tab. This tab then opens by itself. Changes you already saved are safe on this device.'**
  String get otherVersionBody;

  /// Title of the message over the app after a link with a sign-in code opened where someone was already signed in (#1116)
  ///
  /// In en, this message translates to:
  /// **'You are signed in as {account}'**
  String linkKeptSessionTitle(String account);

  /// The same title when the account has no name to show
  ///
  /// In en, this message translates to:
  /// **'You are already signed in'**
  String get linkKeptSessionTitleNoName;

  /// Body of that message
  ///
  /// In en, this message translates to:
  /// **'The link you opened did not change the account in use here. To use another account, sign out and then sign in with it.'**
  String get linkKeptSessionBody;

  /// Warns, in that message, what the Sign out button also does
  ///
  /// In en, this message translates to:
  /// **'Signing out deletes from this device the changes that were not sent yet.'**
  String get linkKeptSessionUnsent;

  /// Closes that message and stays signed in
  ///
  /// In en, this message translates to:
  /// **'Continue'**
  String get linkKeptSessionContinue;

  /// Why a request failed: the server was not reached
  ///
  /// In en, this message translates to:
  /// **'No connection to the server. Check your internet connection.'**
  String get errorNetwork;

  /// Why a request failed: auth.unauthorized
  ///
  /// In en, this message translates to:
  /// **'Your session has ended. Sign in again.'**
  String get errorUnauthorized;

  /// Why a request failed: auth.forbidden
  ///
  /// In en, this message translates to:
  /// **'You do not have permission to do this.'**
  String get errorForbidden;

  /// Why a request failed: resource.not_found
  ///
  /// In en, this message translates to:
  /// **'This no longer exists.'**
  String get errorNotFound;

  /// Why a request failed: resource.conflict
  ///
  /// In en, this message translates to:
  /// **'It was changed in the meantime. Check the current values.'**
  String get errorConflict;

  /// Why a request failed: rate.limited
  ///
  /// In en, this message translates to:
  /// **'Too many requests. Wait a moment.'**
  String get errorRateLimited;

  /// Why a request failed: validation.failed
  ///
  /// In en, this message translates to:
  /// **'Some values were not accepted. Check them.'**
  String get errorValidation;

  /// Why a request failed: a server error
  ///
  /// In en, this message translates to:
  /// **'The server had a problem. Try again later.'**
  String get errorServer;

  /// A failure the app cannot explain
  ///
  /// In en, this message translates to:
  /// **'Something went wrong. Try again.'**
  String get errorGeneric;

  /// Follows a "Could not ..." sentence when the reason is not known
  ///
  /// In en, this message translates to:
  /// **'Try again.'**
  String get errorTryAgain;

  /// Button that loads again after a failed load
  ///
  /// In en, this message translates to:
  /// **'Try again'**
  String get errorRetryAction;

  /// An edit form whose record is not in the local store
  ///
  /// In en, this message translates to:
  /// **'This record is not on this device. It may not have synced yet.'**
  String get errorNotOnDevice;

  /// The profile failed to load
  ///
  /// In en, this message translates to:
  /// **'Could not load your profile.'**
  String get profileLoadError;

  /// The organisation failed to load
  ///
  /// In en, this message translates to:
  /// **'Could not load your organisation.'**
  String get organizationLoadError;

  /// Stock declarations failed to load
  ///
  /// In en, this message translates to:
  /// **'Could not load the declarations.'**
  String get stockDeclarationsLoadError;

  /// The assignee roster failed to load
  ///
  /// In en, this message translates to:
  /// **'Could not load the list of members.'**
  String get todoAssigneeLoadError;

  /// Server field error: required
  ///
  /// In en, this message translates to:
  /// **'Fill in this field.'**
  String get fieldErrorRequired;

  /// Server field error: too_long
  ///
  /// In en, this message translates to:
  /// **'This text is too long.'**
  String get fieldErrorTooLong;

  /// Server field error: any other code
  ///
  /// In en, this message translates to:
  /// **'This value is not valid.'**
  String get fieldErrorInvalid;

  /// Inviting an address that is already invited (409)
  ///
  /// In en, this message translates to:
  /// **'That person already has a pending invitation.'**
  String get invitationAlreadyPending;

  /// Inviting returned 404
  ///
  /// In en, this message translates to:
  /// **'You may no longer belong to this organisation.'**
  String get invitationOrganizationGone;

  /// Resend or revoke returned 404
  ///
  /// In en, this message translates to:
  /// **'This invitation is no longer available.'**
  String get invitationGone;

  /// Resend returned 409
  ///
  /// In en, this message translates to:
  /// **'It may have been answered already, or sent too many times. If it is still pending, revoke it and invite again.'**
  String get invitationResendRefused;

  /// Invite or resend returned 429
  ///
  /// In en, this message translates to:
  /// **'No more invitation emails can be sent right now. Try again later.'**
  String get invitationRateLimited;

  /// Invite or resend got a server error
  ///
  /// In en, this message translates to:
  /// **'We could not confirm whether the invitation was sent. Check the list.'**
  String get invitationUnconfirmed;

  /// Invite or resend failed without an answer
  ///
  /// In en, this message translates to:
  /// **'No connection to the server. We could not confirm whether the invitation was sent.'**
  String get invitationUnconfirmedOffline;

  /// An invitation action returned 403
  ///
  /// In en, this message translates to:
  /// **'Only an admin can do this.'**
  String get invitationAdminOnly;

  /// Followed by the reason or errorTryAgain
  ///
  /// In en, this message translates to:
  /// **'Could not revoke the invitation.'**
  String get membersRevokeError;

  /// Followed by the reason or errorTryAgain
  ///
  /// In en, this message translates to:
  /// **'Could not load more.'**
  String get membersLoadMoreError;

  /// A role or status this version of the app does not know
  ///
  /// In en, this message translates to:
  /// **'Unknown'**
  String get membersUnknownValue;

  /// Creating an organisation returned 403
  ///
  /// In en, this message translates to:
  /// **'Check that your email address is confirmed, then try again.'**
  String get organizationEmailUnconfirmed;

  /// Creating an organisation returned 409
  ///
  /// In en, this message translates to:
  /// **'You already belong to an organisation.'**
  String get organizationAlreadyMember;

  /// Title of the export screen and the button that opens it
  ///
  /// In en, this message translates to:
  /// **'Export data'**
  String get exportTitle;

  /// What is in the file
  ///
  /// In en, this message translates to:
  /// **'A copy of your organisation\'s data: apiaries and their hive counts, activities, journeys, stock declarations, and the organisation\'s name and registration number. Deleted apiaries and journeys are included, marked as deleted.'**
  String get exportIntro;

  /// What is not in the file
  ///
  /// In en, this message translates to:
  /// **'Not included: todos, members, who did each activity, and the change history.'**
  String get exportNotIncluded;

  /// What kind of file it is
  ///
  /// In en, this message translates to:
  /// **'The file is a zip. The CSV tables inside it open with a spreadsheet app.'**
  String get exportZipNote;

  /// A choice of format
  ///
  /// In en, this message translates to:
  /// **'CSV: tables for a spreadsheet'**
  String get exportFormatCsv;

  /// A choice of format
  ///
  /// In en, this message translates to:
  /// **'JSON: data for other programs'**
  String get exportFormatJson;

  /// Changes still waiting to be sent
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 change on this device is not sent yet and will not be in the file.} other{{count} changes on this device are not sent yet and will not be in the file.}}'**
  String exportUnsent(int count);

  /// Export screen (#69): warning when the changes waiting or rejected on this device could not be counted.
  ///
  /// In en, this message translates to:
  /// **'Could not check for changes on this device that have not reached the server. If there are any, they will not be in the file.'**
  String get exportUnchecked;

  /// Changes the server refused
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 change was rejected and will not be in the file.} other{{count} changes were rejected and will not be in the file.}}'**
  String exportRefused(int count);

  /// Builds the file
  ///
  /// In en, this message translates to:
  /// **'Export'**
  String get exportButton;

  /// Announced while the file is built
  ///
  /// In en, this message translates to:
  /// **'Preparing the file'**
  String get exportBusy;

  /// Saves the built file
  ///
  /// In en, this message translates to:
  /// **'Save file'**
  String get exportSaveButton;

  /// The file is built, not yet saved
  ///
  /// In en, this message translates to:
  /// **'The file {name} is ready.'**
  String exportReady(String name);

  /// After Save: the app cannot know whether it was saved
  ///
  /// In en, this message translates to:
  /// **'Check that the file is there, for example in Downloads or Files.'**
  String get exportCheckFile;

  /// Followed by the reason or errorTryAgain
  ///
  /// In en, this message translates to:
  /// **'Could not export.'**
  String get exportFailed;

  /// The member was moved during the export
  ///
  /// In en, this message translates to:
  /// **'Your organisation changed, so nothing was exported.'**
  String get exportOrganizationChanged;

  /// Saving failed
  ///
  /// In en, this message translates to:
  /// **'Could not save the file. Try again.'**
  String get exportSaveFailed;

  /// Account button that opens the leaving screen
  ///
  /// In en, this message translates to:
  /// **'Leave organisation'**
  String get leaveOrganizationButton;

  /// What leaving does while others stay
  ///
  /// In en, this message translates to:
  /// **'You will lose access to {name}. Its data is removed from this device.'**
  String leaveBody(String name);

  /// Ends the person's own membership
  ///
  /// In en, this message translates to:
  /// **'Leave'**
  String get leaveConfirmButton;

  /// Leaving is refused to the only admin of an organization with others
  ///
  /// In en, this message translates to:
  /// **'You are the only admin. Make another member an admin before you leave.'**
  String get leaveHandOverFirst;

  /// Heading for the only member
  ///
  /// In en, this message translates to:
  /// **'Leaving deletes {name}'**
  String leaveDeletesTitle(String name);

  /// Warning before the last member leaves
  ///
  /// In en, this message translates to:
  /// **'You are the only member. Leaving deletes the organisation and all its data: nobody can reach it from that moment and it is erased within a day. Copies in backups are kept until they expire. This cannot be undone.'**
  String get leaveDeletesBody;

  /// Before the last member leaves
  ///
  /// In en, this message translates to:
  /// **'Keeping the records that the law requires is your responsibility. Export your data first.'**
  String get leaveDeletesRecords;

  /// Tick box before deleting
  ///
  /// In en, this message translates to:
  /// **'I understand that this cannot be undone'**
  String get leaveDeletesTick;

  /// The last member's final button
  ///
  /// In en, this message translates to:
  /// **'Delete organisation and leave'**
  String get leaveDeleteButton;

  /// The request did not reach the server
  ///
  /// In en, this message translates to:
  /// **'You need a connection to leave.'**
  String get leaveOffline;

  /// The check before leaving failed
  ///
  /// In en, this message translates to:
  /// **'Could not check what leaving would do.'**
  String get leaveCouldNotCheck;

  /// Unsent changes, on the leaving screen
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 change on this device has not been sent yet.} other{{count} changes on this device have not been sent yet.}}'**
  String leaveUnsent(int count);

  /// Refused changes, on the leaving screen
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 change was rejected and is only on this device.} other{{count} changes were rejected and are only on this device.}}'**
  String leaveRefused(int count);

  /// The local queue could not be read
  ///
  /// In en, this message translates to:
  /// **'Could not check for changes on this device that have not been sent.'**
  String get leaveUnchecked;

  /// Confirmation before discarding changes
  ///
  /// In en, this message translates to:
  /// **'Changes that were not sent exist only on this device. They cannot be recovered.'**
  String get leaveDiscardConfirm;

  /// Added to the confirmation when the organization is deleted
  ///
  /// In en, this message translates to:
  /// **'What exists only here is not in the export.'**
  String get leaveDiscardNotExported;

  /// Confirms discarding changes
  ///
  /// In en, this message translates to:
  /// **'Leave and discard them'**
  String get leaveDiscardButton;

  /// Closes the discard confirmation
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get leaveCancelButton;

  /// Warning on the leaving screen
  ///
  /// In en, this message translates to:
  /// **'Changes on other devices that were not sent will be lost.'**
  String get leaveOtherDevices;

  /// The server refused because the outcome changed
  ///
  /// In en, this message translates to:
  /// **'Something changed in the organisation. Check again.'**
  String get leaveOutcomeChanged;

  /// Leaving failed and nothing changed
  ///
  /// In en, this message translates to:
  /// **'Could not leave the organisation.'**
  String get leaveError;

  /// The answer to leaving was lost
  ///
  /// In en, this message translates to:
  /// **'We could not confirm whether you left. Changes made now may be lost.'**
  String get leaveUnconfirmed;

  /// Toast after leaving
  ///
  /// In en, this message translates to:
  /// **'You left {name}.'**
  String leaveDone(String name);

  /// Toast after the last member left
  ///
  /// In en, this message translates to:
  /// **'You deleted {name}.'**
  String leaveDeletedDone(String name);

  /// Card of an invitation waiting
  ///
  /// In en, this message translates to:
  /// **'You have been invited to {name}'**
  String invitationCardTitle(String name);

  /// Opens the invitation
  ///
  /// In en, this message translates to:
  /// **'See invitation'**
  String get invitationCardButton;

  /// Accepts an invitation
  ///
  /// In en, this message translates to:
  /// **'Join {name}'**
  String invitationJoinButton(String name);

  /// On the screen that switches organization
  ///
  /// In en, this message translates to:
  /// **'Joining {newName} means leaving {oldName}.'**
  String switchBody(String oldName, String newName);

  /// Switches organization
  ///
  /// In en, this message translates to:
  /// **'Leave {oldName} and join {newName}'**
  String switchButton(String oldName, String newName);

  /// Switches organization, deleting the old one
  ///
  /// In en, this message translates to:
  /// **'Delete {oldName} and join {newName}'**
  String switchDeleteButton(String oldName, String newName);

  /// Accepting failed and nothing changed
  ///
  /// In en, this message translates to:
  /// **'Could not join the organisation.'**
  String get switchError;

  /// The answer to accepting was lost
  ///
  /// In en, this message translates to:
  /// **'We could not confirm whether you joined. Changes made now may be lost.'**
  String get switchUnconfirmed;

  /// Toast after joining
  ///
  /// In en, this message translates to:
  /// **'You joined {name}.'**
  String switchDone(String name);

  /// Creating is refused while 3 deletions wait
  ///
  /// In en, this message translates to:
  /// **'Organisations you deleted are still being erased. Try again tomorrow.'**
  String get organizationTooManyDeletions;

  /// Notice after the device was wiped
  ///
  /// In en, this message translates to:
  /// **'You no longer belong to {name}.'**
  String removedChangesTitle(String name);

  /// As removedChangesTitle, without the name
  ///
  /// In en, this message translates to:
  /// **'You no longer belong to your previous organisation.'**
  String get removedChangesTitleNoName;

  /// Notice after the device was wiped
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 unsent change on this device was removed.} other{{count} unsent changes on this device were removed.}}'**
  String removedChangesBody(int count);

  /// As removedChangesBody, when they could not be counted
  ///
  /// In en, this message translates to:
  /// **'Unsent changes on this device may have been removed.'**
  String get removedChangesBodyUnknown;

  /// Confirms discarding changes when the organization is deleted
  ///
  /// In en, this message translates to:
  /// **'Delete organisation and discard them'**
  String get leaveDeleteDiscardButton;

  /// The request to join did not reach the server
  ///
  /// In en, this message translates to:
  /// **'You need a connection to join.'**
  String get switchOffline;

  /// The answer to joining was lost, with nothing left behind
  ///
  /// In en, this message translates to:
  /// **'We could not confirm whether you joined.'**
  String get joinUnconfirmed;
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['en', 'pt'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when language+country codes are specified.
  switch (locale.languageCode) {
    case 'en':
      {
        switch (locale.countryCode) {
          case 'GB':
            return AppLocalizationsEnGb();
        }
        break;
      }
    case 'pt':
      {
        switch (locale.countryCode) {
          case 'PT':
            return AppLocalizationsPtPt();
        }
        break;
      }
  }

  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
    case 'pt':
      return AppLocalizationsPt();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
