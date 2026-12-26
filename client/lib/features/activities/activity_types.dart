import '../../l10n/gen/app_localizations.dart';

/// The known activity types (#38, FR-AC-1) — the client mirror of the owning
/// service's registry (services/activities/api/types.go's typeSchemas).
/// Adding a future activity type is a code-only append: a new const + list
/// entry here and in the Go registry, a label case in [activityTypeLabel]
/// with its EN/PT `.arb` strings, and an entry in
/// [activity_attributes.dart]'s schema map — no migration to the
/// `activities.activities` table or its `attributes` JSONB column (FR-AC-1
/// AC: "new types = code-only"), mirroring how
/// features/apiaries/counter_types.dart mirrors counters.go.
const activityTypeHarvest = 'harvest';
const activityTypeFeeding = 'feeding';
const activityTypeTreatment = 'treatment';
const activityTypeGeneric = 'generic';

/// Ordered as a type picker would list them: the three attribute-carrying
/// types first (harvest, feeding, treatment — prototype.md's Cresta /
/// Alimentação / Tratamento), generic last as the catch-all.
const knownActivityTypes = [
  activityTypeHarvest,
  activityTypeFeeding,
  activityTypeTreatment,
  activityTypeGeneric,
];

/// The localized display label for an activity type, or null for a type this
/// client version doesn't know (an unknown/newer type replicated down from a
/// newer server — degrade gracefully rather than rendering raw internals,
/// same convention as counter_types.dart's counterValueLabel).
String? activityTypeLabel(AppLocalizations l10n, String type) {
  return switch (type) {
    activityTypeHarvest => l10n.activityTypeHarvestLabel,
    activityTypeFeeding => l10n.activityTypeFeedingLabel,
    activityTypeTreatment => l10n.activityTypeTreatmentLabel,
    activityTypeGeneric => l10n.activityTypeGenericLabel,
    _ => null,
  };
}

/// Controlled candidate vocabularies (FR-AC-1 AC: "extensible, not a closed
/// enum") — the client mirror of services/activities/api/types.go's
/// FeedTypes/TreatmentTypes.
///
/// These strings are STORED/WIRE VALUES, not display text (#625): the
/// service validates against exactly this set and rows on staging already
/// carry them, so a value here is a stable identifier that happens to read
/// as Portuguese for historical reasons. Never rename one to translate it —
/// that would be a contract + data change. Localization happens at RENDER
/// time instead, via [feedTypeLabel] / [treatmentTypeLabel] /
/// [diseaseConditionLabel] and their `.arb` entries (NFR-I18N-1).
///
/// Extending a vocabulary is a code-only append here AND in the Go set,
/// kept in lockstep by the mirrored unit tests (activity_types_test.dart,
/// types_test.go) — plus a display label per new value.
const feedTypes = ['Xarope 1:1', 'Xarope 2:1', 'Candi', 'Pólen'];
const treatmentTypes = ['Apivar/amitraz', 'Ácido oxálico', 'Timol', 'Outro'];

/// The known disease/condition candidate vocabulary for Treatment
/// activities' "disease" attribute (#291, FR-AC-1, D-19) — the client mirror
/// of services/activities/api/types.go's DiseaseConditions, sourced from
/// DGAV's mandatory-notification bee-disease list (DDO) as enumerated in
/// docs/research/regulatory-pt-eu-beekeeping.md §B.6, plus an "Outro"
/// catch-all (mirroring treatmentTypes' own "Outro"). Extending this
/// vocabulary is a code-only append here AND in the Go set.
const diseaseConditions = [
  'Varroose',
  'Loque americana',
  'Loque europeia',
  'Nosemose',
  'Acariose',
  'Aethina tumida (pequeno besouro da colmeia)',
  'Tropilaelaps spp.',
  'Outro',
];

/// Treatment-context values (#38, FR-AC-1, confirmed 2026-07-16 as committed
/// v1 scope): whether a treatment is general/preventive, tied to a specific
/// named disease/condition, or a detection-only report. Mirrors
/// services/activities/api/types.go's TreatmentContext* constants.
const treatmentContextGeneral = 'general_preventive';
const treatmentContextDiseaseSpecific = 'disease_specific';
const treatmentContextDetectionOnly = 'detection_only';

const treatmentContexts = [
  treatmentContextGeneral,
  treatmentContextDiseaseSpecific,
  treatmentContextDetectionOnly,
];

/// Whether [context] names a disease. A stored disease means nothing under
/// any other context, which hides the field.
bool treatmentContextRequiresDisease(Object? context) =>
    context == treatmentContextDiseaseSpecific ||
    context == treatmentContextDetectionOnly;

/// The localized display label for a treatment context, or null for an
/// unknown value (same graceful-degradation convention as
/// [activityTypeLabel]).
String? treatmentContextLabel(AppLocalizations l10n, String context) {
  return switch (context) {
    treatmentContextGeneral => l10n.treatmentContextGeneralLabel,
    treatmentContextDiseaseSpecific =>
      l10n.treatmentContextDiseaseSpecificLabel,
    treatmentContextDetectionOnly => l10n.treatmentContextDetectionOnlyLabel,
    _ => null,
  };
}

/// The localized display label for a stored [feedTypes] value (#625,
/// NFR-I18N-1, FR-AC-1).
///
/// Unlike [activityTypeLabel]/[treatmentContextLabel] — whose stored tokens
/// (`harvest`, `general_preventive`) are internals no user should ever see,
/// so an unknown one degrades to `null` — a vocabulary value IS already
/// human-readable. An unmapped one therefore falls back to the raw stored
/// string (a value captured while the attribute was still free text, or
/// replicated down from a newer server with a wider vocabulary): showing
/// what is stored beats a blank cell or a lookup key.
String feedTypeLabel(AppLocalizations l10n, String value) => switch (value) {
  'Xarope 1:1' => l10n.feedTypeSyrup11Label,
  'Xarope 2:1' => l10n.feedTypeSyrup21Label,
  'Candi' => l10n.feedTypeCandiLabel,
  'Pólen' => l10n.feedTypePollenLabel,
  _ => value,
};

/// The localized display label for a stored [treatmentTypes] value (#625,
/// NFR-I18N-1, FR-AC-1) — same stored-value-as-key contract and raw-value
/// fallback as [feedTypeLabel].
String treatmentTypeLabel(AppLocalizations l10n, String value) =>
    switch (value) {
      'Apivar/amitraz' => l10n.treatmentTypeApivarAmitrazLabel,
      'Ácido oxálico' => l10n.treatmentTypeOxalicAcidLabel,
      'Timol' => l10n.treatmentTypeThymolLabel,
      'Outro' => l10n.treatmentTypeOtherLabel,
      _ => value,
    };

/// The localized display label for a stored [diseaseConditions] value (#625,
/// NFR-I18N-1, FR-AC-1, D-19) — same stored-value-as-key contract and
/// raw-value fallback as [feedTypeLabel].
///
/// The Latin names (`Aethina tumida`, `Tropilaelaps spp.`) stay Latin in both
/// languages; only the parenthetical gloss on the small hive beetle is
/// translated.
String diseaseConditionLabel(AppLocalizations l10n, String value) =>
    switch (value) {
      'Varroose' => l10n.diseaseConditionVarroosisLabel,
      'Loque americana' => l10n.diseaseConditionAmericanFoulbroodLabel,
      'Loque europeia' => l10n.diseaseConditionEuropeanFoulbroodLabel,
      'Nosemose' => l10n.diseaseConditionNosemosisLabel,
      'Acariose' => l10n.diseaseConditionAcarapisosisLabel,
      'Aethina tumida (pequeno besouro da colmeia)' =>
        l10n.diseaseConditionSmallHiveBeetleLabel,
      'Tropilaelaps spp.' => l10n.diseaseConditionTropilaelapsLabel,
      'Outro' => l10n.diseaseConditionOtherLabel,
      _ => value,
    };
