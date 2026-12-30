// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Portuguese (`pt`).
class AppLocalizationsPt extends AppLocalizations {
  AppLocalizationsPt([String locale = 'pt']) : super(locale);

  @override
  String get appTitle => 'BeekeepingIT';

  @override
  String get appLogoLabel => 'Logótipo BeekeepingIT';

  @override
  String get brandLogoLabel => 'BeekeepingIT by Melargil';

  @override
  String get crashMessage => 'Ocorreu um erro.';

  @override
  String get loginPrompt => 'Inicie sessão para gerir os seus apiários.';

  @override
  String get loginButton => 'Iniciar sessão';

  @override
  String get loginWithGoogleButton => 'Continuar com a Google';

  @override
  String get loginCreateAccountButton => 'Criar conta';

  @override
  String get leavingSigningOut => 'A terminar a sessão';

  @override
  String get leavingSigningIn => 'A iniciar a sessão';

  @override
  String loginActionBusy(String action) {
    return '$action, aguarde';
  }

  @override
  String get loginError =>
      'Não foi possível iniciar sessão — verifique a ligação e tente novamente.';

  @override
  String get loginRevocationPending =>
      'A sessão foi terminada neste dispositivo, mas o acesso guardado ainda não foi cancelado no servidor. Volte a abrir a aplicação quando tiver ligação para concluir.';

  @override
  String get logout => 'Terminar sessão';

  @override
  String get apiariesTitle => 'Apiários';

  @override
  String get apiariesEmpty =>
      'Ainda não há apiários. Adicione o seu primeiro apiário para começar.';

  @override
  String get apiariesError => 'Não foi possível carregar os apiários.';

  @override
  String get addApiary => 'Adicionar apiário';

  @override
  String get actionsMenuLabel => 'Ações';

  @override
  String hiveCountValue(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$countString colmeias',
      one: '1 colmeia',
      zero: 'Sem colmeias',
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
      other: '$countString alças',
      one: '1 alça',
      zero: 'Sem alças',
    );
    return '$_temp0';
  }

  @override
  String get counterTypeHiveLabel => 'Colmeias';

  @override
  String get counterTypeSuperLabel => 'Alças';

  @override
  String emptyHiveCountValue(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$countString colmeias vazias',
      one: '1 colmeia vazia',
      zero: 'Sem colmeias vazias',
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
      other: '$countString enxames',
      one: '1 enxame',
      zero: 'Sem enxames',
    );
    return '$_temp0';
  }

  @override
  String get counterTypeEmptyHiveLabel => 'Colmeias vazias';

  @override
  String get counterTypeSwarmLabel => 'Enxames';

  @override
  String get apiaryAddCounterAction => 'Adicionar contador';

  @override
  String get apiaryAddCounterTitle => 'Adicionar um contador';

  @override
  String get apiaryNoCountersToAdd =>
      'Já existem contadores de todos os tipos.';

  @override
  String get counterDecrementLabel => 'Diminuir';

  @override
  String get counterIncrementLabel => 'Aumentar';

  @override
  String get newApiaryTitle => 'Adicionar apiário';

  @override
  String get editApiaryTitle => 'Editar apiário';

  @override
  String get apiaryNameLabel => 'Nome';

  @override
  String get apiaryNameRequired => 'Introduza um nome.';

  @override
  String get hiveCountLabel => 'Número de colmeias';

  @override
  String get hiveCountInvalid => 'Introduza um número igual ou superior a 0.';

  @override
  String get saveButton => 'Guardar';

  @override
  String get deleteApiary => 'Eliminar apiário';

  @override
  String get profileTitle => 'O seu perfil';

  @override
  String get profileOnboardingIntro =>
      'Conte-nos um pouco sobre si para começar.';

  @override
  String get profileNameLabel => 'Nome';

  @override
  String get profileNameRequired => 'Introduza o seu nome.';

  @override
  String get profileEmailLabel => 'Email';

  @override
  String get profileEmailRequired => 'Introduza o seu email.';

  @override
  String get profileEmailInvalid => 'Introduza um endereço de email válido.';

  @override
  String get profileLocaleLabel => 'Idioma preferido';

  @override
  String get profileSaveButton => 'Guardar perfil';

  @override
  String get profileSaveSuccess => 'Perfil guardado.';

  @override
  String get profileSaveError => 'Não foi possível guardar o seu perfil.';

  @override
  String get profileAccountEmailLabel => 'Email da conta';

  @override
  String get profileAccountEmailHint =>
      'É o email com que iniciou sessão. Altere-o na página da sua conta, num novo separador.';

  @override
  String get profileManageAccountButton => 'Gerir conta';

  @override
  String profileAccountEmailSemantics(String email) {
    return 'Email da conta: $email';
  }

  @override
  String get organizationTitle => 'A sua organização';

  @override
  String get organizationOnboardingIntro =>
      'Crie a sua organização para começar a gerir apiários.';

  @override
  String get organizationNameLabel => 'Nome da organização';

  @override
  String get organizationNameRequired => 'Introduza o nome da organização.';

  @override
  String get organizationAddressLabel => 'Morada (opcional)';

  @override
  String get organizationSaveButton => 'Criar organização';

  @override
  String get organizationSaveSuccess => 'Organização criada.';

  @override
  String get organizationSaveError =>
      'Não foi possível criar a sua organização.';

  @override
  String get organizationWaitingTitle => 'Juntar-se a uma organização';

  @override
  String get organizationWaitingIntro =>
      'Se está à espera de um convite para uma organização, não precisa de criar uma. Verifique novamente assim que o convite tiver sido enviado.';

  @override
  String get organizationWaitingHint =>
      'O convite tem de ser enviado para o email com que iniciou sessão. Peça ao administrador da organização para convidar esse endereço.';

  @override
  String get organizationWaitingCheckButton => 'Verificar novamente';

  @override
  String get organizationWaitingChecking => 'A verificar se existe um convite';

  @override
  String get organizationWaitingStillNone =>
      'Ainda não há nenhum convite. Tente novamente daqui a pouco ou crie a sua própria organização.';

  @override
  String get organizationWaitingCheckError =>
      'Não foi possível verificar se existe um convite agora. Tente novamente.';

  @override
  String get organizationWaitingCreateInsteadButton => 'Criar uma organização';

  @override
  String get organizationJoinInsteadButton => 'Estou à espera de um convite';

  @override
  String get membersTitle => 'Membros e convites';

  @override
  String get membersLoadError => 'Não foi possível carregar os membros.';

  @override
  String get membersInviteEmailLabel => 'Email a convidar';

  @override
  String get membersInviteEmailRequired => 'Introduza um endereço de email.';

  @override
  String get membersInviteEmailInvalid =>
      'Introduza um endereço de email válido.';

  @override
  String get membersInviteButton => 'Convidar';

  @override
  String get membersInviteSuccess => 'Convite enviado.';

  @override
  String get membersInviteError => 'Não foi possível enviar o convite.';

  @override
  String get membersSectionTitle => 'Membros';

  @override
  String get membersEmpty => 'Ainda não há membros.';

  @override
  String get invitationsSectionTitle => 'Convites';

  @override
  String get invitationsEmpty => 'Ainda não há convites.';

  @override
  String get membersRevokeButton => 'Revogar convite';

  @override
  String get membersRevokeSuccess => 'Convite revogado.';

  @override
  String memberNameFallback(String id) {
    return 'Membro $id';
  }

  @override
  String get memberRoleAdmin => 'Administrador';

  @override
  String get memberRoleUser => 'Membro';

  @override
  String get memberStatusActive => 'Ativo';

  @override
  String get memberStatusInvited => 'Convidado';

  @override
  String get memberStatusRemoved => 'Removido';

  @override
  String get invitationStatusPending => 'Pendente';

  @override
  String get invitationStatusAccepted => 'Aceite';

  @override
  String get invitationStatusExpired => 'Expirado';

  @override
  String get invitationStatusRevoked => 'Revogado';

  @override
  String get invitationDeliverySending => 'A enviar';

  @override
  String get invitationDeliveryFailed => 'Não enviado';

  @override
  String get invitationDeliveryErrorNotConfigured =>
      'O envio de email ainda não está configurado.';

  @override
  String get invitationDeliveryErrorRejected =>
      'O email foi recusado. Verifique o endereço.';

  @override
  String get invitationDeliveryErrorRelayUnavailable =>
      'Não foi possível enviar o email. Tente novamente mais tarde.';

  @override
  String get invitationDeliveryErrorRenderFailed =>
      'Não foi possível preparar o email do convite.';

  @override
  String get invitationDeliveryErrorNeverSent =>
      'Este convite foi criado antes de os convites serem enviados por email. Envie-o agora.';

  @override
  String get invitationDeliveryErrorUnknown =>
      'Não foi possível enviar o email.';

  @override
  String get membersResendButton => 'Enviar convite novamente';

  @override
  String get membersResendSuccess => 'Email do convite enviado.';

  @override
  String membersResendStillFailing(String reason) {
    return 'Continua a não ser possível enviar: $reason';
  }

  @override
  String membersInviteCreatedNotSent(String reason) {
    return 'Convite criado, mas não foi possível enviar o email: $reason';
  }

  @override
  String get membersLoadMoreButton => 'Carregar mais';

  @override
  String get manageMembers => 'Gerir membros';

  @override
  String get accountTitle => 'Definições da conta';

  @override
  String get accountProfileSectionTitle => 'Perfil';

  @override
  String get accountSecuritySectionTitle => 'Segurança';

  @override
  String get accountChangePasswordHint =>
      'A palavra-passe é alterada na página da sua conta, num novo separador.';

  @override
  String get accountChangePasswordButton => 'Alterar palavra-passe';

  @override
  String get accountTwoStepHint =>
      'Pede um segundo passo ao iniciar sessão, com uma aplicação de autenticação ou uma chave de acesso. Na página da sua conta, num novo separador, escolha Inscrever e depois TOTP Device, para uma aplicação, ou WebAuthn device, para uma chave de acesso. Para a desligar, apague todos os dispositivos dessa lista, incluindo Static Token (os códigos de recuperação).';

  @override
  String get accountTwoStepButton => 'Verificação em dois passos';

  @override
  String get accountOrganizationSectionTitle => 'Organização';

  @override
  String get activitiesTitle => 'Atividades';

  @override
  String get homeTitle => 'Início';

  @override
  String get journeysTitle => 'Jornadas';

  @override
  String get todosTitle => 'Tarefas';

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
    return 'Estado de sincronização: $label. Abre as definições de sincronização.';
  }

  @override
  String offlineBannerMessage(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          'Sem ligação — alterações guardadas localmente ($count por sincronizar).',
      one: 'Sem ligação — alterações guardadas localmente (1 por sincronizar).',
      zero: 'Sem ligação — alterações guardadas localmente.',
    );
    return '$_temp0';
  }

  @override
  String get apiarySaveSuccess => 'Apiário guardado.';

  @override
  String get apiaryDeleteSuccess => 'Apiário eliminado.';

  @override
  String get apiarySaveError =>
      'Não foi possível guardar o apiário. Tente novamente.';

  @override
  String get apiaryDeleteError =>
      'Não foi possível eliminar o apiário. Tente novamente.';

  @override
  String get apiaryLoadError => 'Não foi possível carregar o apiário.';

  @override
  String get apiaryCountersLoadError =>
      'Não foi possível carregar os contadores.';

  @override
  String get apiariesSearchHint => 'Pesquisar por nome';

  @override
  String get accountLicencesButton => 'Licenças';

  @override
  String get licencesLoadError => 'Não foi possível carregar as licenças.';

  @override
  String get apiariesSearchClearAction => 'Limpar pesquisa';

  @override
  String get apiariesSearchNoResults =>
      'Nenhum apiário corresponde à pesquisa.';

  @override
  String get apiariesLocationServicesDisabled =>
      'Os serviços de localização estão desativados — a mostrar apiários por nome.';

  @override
  String get apiariesLocationPermissionDenied =>
      'Acesso à localização negado — a mostrar apiários por nome.';

  @override
  String get apiariesLocationUnavailable =>
      'Localização indisponível — a mostrar apiários por nome.';

  @override
  String get apiariesLocationRetry => 'Tentar novamente';

  @override
  String get apiariesViewToggleLabel => 'Vista dos apiários';

  @override
  String get apiariesViewListAction => 'Vista de lista';

  @override
  String get apiariesViewMapAction => 'Vista de mapa';

  @override
  String get syncStatusSyncing => 'A sincronizar…';

  @override
  String get syncStatusWaitingForSignal => 'A aguardar melhor sinal';

  @override
  String get syncStatusError => 'Erro de sincronização';

  @override
  String get offlineBannerErrorMessage =>
      'Algumas alterações ainda não foram sincronizadas — a tentar novamente.';

  @override
  String get syncSupersededNotice =>
      'Uma das suas alterações offline foi substituída por uma edição mais recente.';

  @override
  String get syncRejectedNotice =>
      'Uma das suas alterações foi rejeitada e precisa de correção.';

  @override
  String get syncNeedsFixTitle => 'Alterações a corrigir';

  @override
  String get syncNeedsFixEmpty => 'Não há alterações a corrigir.';

  @override
  String get syncNeedsFixLoadError =>
      'Não foi possível carregar as alterações a corrigir.';

  @override
  String syncNeedsFixCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count alterações a corrigir',
      one: '1 alteração a corrigir',
    );
    return '$_temp0';
  }

  @override
  String get syncNeedsFixApiaryLabel => 'Alteração de apiário';

  @override
  String get syncNeedsFixCounterLabel => 'Alteração do número de colmeias';

  @override
  String syncNeedsFixNamedCounterLabel(String type) {
    return 'Alteração de contagem: $type';
  }

  @override
  String get syncNeedsFixDeclarationLabel =>
      'Alteração de declaração de existências';

  @override
  String get syncNeedsFixActivityLabel => 'Alteração de atividade';

  @override
  String get syncNeedsFixJourneyLabel => 'Alteração de jornada';

  @override
  String get syncNeedsFixJourneyPlanLabel => 'Alteração do plano da jornada';

  @override
  String get syncNeedsFixTodoLabel => 'Alteração de tarefa';

  @override
  String syncNeedsFixTitleWithName(String label, String name) {
    return '$label · $name';
  }

  @override
  String get syncNeedsFixRecordNotFound =>
      'Este registo já não existe no servidor, por isso a alteração não foi guardada.';

  @override
  String get syncNeedsFixRecordDeleted =>
      'Este registo foi eliminado, por isso a alteração não foi guardada.';

  @override
  String get syncNeedsFixParentApiaryFirst =>
      'Corrija primeiro o apiário: ainda não foi guardado.';

  @override
  String get syncNeedsFixParentJourneyFirst =>
      'Corrija primeiro a jornada: ainda não foi guardada.';

  @override
  String get syncNeedsFixCreateAgainAction => 'Criar de novo';

  @override
  String get syncNeedsFixDismissTitle => 'Dispensar esta alteração?';

  @override
  String get syncNeedsFixDismissBody =>
      'Esta é a única cópia. Não é possível recuperá-la.';

  @override
  String get syncNeedsFixDismissCancelAction => 'Cancelar';

  @override
  String get syncNeedsFixApiaryDeleted => 'O apiário foi eliminado.';

  @override
  String get syncNeedsFixJourneyDeleted => 'A jornada foi eliminada.';

  @override
  String get syncNeedsFixCreatedAgain => 'Registo criado de novo.';

  @override
  String get syncNeedsFixApiaryNotRecreated =>
      'As atividades, tarefas e planos de jornada não são criados de novo.';

  @override
  String get syncNeedsFixJourneyNotRecreated =>
      'Os apiários planeados e as atividades não voltam a ficar associados.';

  @override
  String get syncNeedsFixValueUnknown => 'não disponível';

  @override
  String get syncNeedsFixGenericProblem =>
      'Esta alteração foi rejeitada e precisa da sua atenção.';

  @override
  String syncNeedsFixFieldProblem(String field, String problem) {
    return '$field: $problem';
  }

  @override
  String get syncNeedsFixRuleRequired => 'isto é obrigatório.';

  @override
  String get syncNeedsFixRuleInvalid => 'este valor não é válido.';

  @override
  String get syncNeedsFixRuleOutOfRange =>
      'este valor está fora do intervalo permitido.';

  @override
  String get syncNeedsFixRuleTooLong => 'este texto é demasiado longo.';

  @override
  String get syncNeedsFixRuleNotFound => 'já não existe ou já não tem acesso.';

  @override
  String get syncNeedsFixRuleAttributeRequired =>
      'falta preencher um dos campos aqui.';

  @override
  String get syncNeedsFixRuleAttributeInvalid =>
      'um dos campos aqui não é válido.';

  @override
  String get syncNeedsFixRuleAttributeTooLong =>
      'um dos campos aqui é demasiado longo.';

  @override
  String get syncNeedsFixRuleAttributeOutOfRange =>
      'um dos campos aqui está fora do intervalo permitido.';

  @override
  String get syncNeedsFixRuleNonNegative => 'isto tem de ser 0 ou mais.';

  @override
  String get syncNeedsFixRuleCounterTooLarge => 'o valor máximo é 1000.';

  @override
  String get syncNeedsFixRuleLatitudeRange =>
      'isto tem de estar entre -90 e 90.';

  @override
  String get syncNeedsFixRuleLongitudeRange =>
      'isto tem de estar entre -180 e 180.';

  @override
  String get syncNeedsFixFieldName => 'Nome';

  @override
  String get syncNeedsFixFieldTitle => 'Título';

  @override
  String get syncNeedsFixFieldDescription => 'Descrição';

  @override
  String get syncNeedsFixFieldNotes => 'Notas';

  @override
  String get syncNeedsFixFieldPlace => 'Nome do local';

  @override
  String get syncNeedsFixFieldLocation => 'Localização';

  @override
  String get syncNeedsFixFieldLatitude => 'Latitude';

  @override
  String get syncNeedsFixFieldLongitude => 'Longitude';

  @override
  String get syncNeedsFixFieldHiveCount => 'Número de colmeias';

  @override
  String get syncNeedsFixFieldCount => 'Contagem';

  @override
  String get syncNeedsFixFieldCountType => 'Tipo de contagem';

  @override
  String get syncNeedsFixFieldApiary => 'Apiário';

  @override
  String get syncNeedsFixFieldJourney => 'Jornada';

  @override
  String get syncNeedsFixFieldAssignee => 'Responsável';

  @override
  String get syncNeedsFixFieldActivityType => 'Tipo de atividade';

  @override
  String get syncNeedsFixFieldMainActivityType => 'Atividade principal';

  @override
  String get syncNeedsFixFieldDate => 'Data';

  @override
  String get syncNeedsFixFieldDueDate => 'Prazo';

  @override
  String get syncNeedsFixFieldCompletedAt => 'Concluída em';

  @override
  String get syncNeedsFixFieldPriority => 'Prioridade';

  @override
  String get syncNeedsFixFieldStatus => 'Estado';

  @override
  String get syncNeedsFixFieldDetails => 'Detalhes';

  @override
  String get syncNeedsFixFieldActivityDefaults =>
      'Predefinições para atividades';

  @override
  String get syncNeedsFixFieldDeclarationDate => 'Data da declaração';

  @override
  String get syncNeedsFixFieldTotalHiveCount => 'Total de colmeias';

  @override
  String get syncNeedsFixFieldRegistrationNumber => 'Número de registo';

  @override
  String get syncNeedsFixLocalProblem =>
      'Esta alteração ainda não foi enviada — corrija-a, por favor.';

  @override
  String get syncSaveCheckGenericProblem =>
      'Não é possível guardar assim — verifique este valor.';

  @override
  String get syncNeedsFixFixAction => 'Corrigir';

  @override
  String get syncNeedsFixDismissAction => 'Dispensar';

  @override
  String get accountSyncSectionTitle => 'Sincronização';

  @override
  String accountSyncStatusLabel(String status) {
    return 'Estado: $status';
  }

  @override
  String accountSyncPendingCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count alterações por sincronizar.',
      one: '1 alteração por sincronizar.',
      zero: 'Tudo sincronizado.',
    );
    return '$_temp0';
  }

  @override
  String accountSyncNeedsFixStatus(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count alterações foram rejeitadas e precisam de correção.',
      one: '1 alteração foi rejeitada e precisa de correção.',
    );
    return '$_temp0';
  }

  @override
  String get accountSyncNowButton => 'Sincronizar agora';

  @override
  String get accountSyncNowTriggered => 'Sincronização pedida.';

  @override
  String get accountSyncNowError =>
      'Não foi possível sincronizar agora. Tente novamente.';

  @override
  String get settingsAutoSyncLabel => 'Sincronização automática';

  @override
  String get settingsAutoSyncHint =>
      'Sincronizar automaticamente com uma boa ligação. Desative para sincronizar apenas ao tocar em “Sincronizar agora”.';

  @override
  String get accountNotificationsSectionTitle => 'Notificações';

  @override
  String get settingsNotificationsEnabledLabel => 'Ativar notificações';

  @override
  String get settingsNotificationsEnabledHint =>
      'Mostrar avisos na aplicação para tarefas a vencer ou atrasadas e para resultados de sincronização.';

  @override
  String get settingsNotificationEventsComingSoon =>
      'Os tipos de notificação individuais vão aparecer aqui.';

  @override
  String get notificationEventTodoDueLabel => 'Lembretes de prazo das tarefas';

  @override
  String get notificationEventTodoDueHint =>
      'Avisar quando uma tarefa vence brevemente ou está atrasada.';

  @override
  String get notificationEventSyncFailureLabel => 'Falhas de sincronização';

  @override
  String get notificationEventSyncFailureHint =>
      'Avisar quando uma alteração é rejeitada e precisa de correção.';

  @override
  String get notificationEventSyncSuccessLabel => 'Sincronização concluída';

  @override
  String get notificationEventSyncSuccessHint =>
      'Avisar quando todas as alterações terminam de sincronizar.';

  @override
  String get notificationEventSyncConflictLabel => 'Conflitos de sincronização';

  @override
  String get notificationEventSyncConflictHint =>
      'Avisar quando uma edição offline é substituída por uma alteração mais recente.';

  @override
  String get apiaryDetailTitle => 'Apiário';

  @override
  String get activityDetailTitle => 'Atividade';

  @override
  String get activityDetailAttributesHeader => 'Detalhes';

  @override
  String get activityPerformedByLabel => 'Quem realizou';

  @override
  String get editActivityAction => 'Editar atividade';

  @override
  String get editActivityTitle => 'Editar atividade';

  @override
  String apiaryLocationValue(String lat, String lon) {
    return '$lat, $lon';
  }

  @override
  String get apiaryLocationNotSet => 'Sem localização definida';

  @override
  String get apiaryNotesLabel => 'Notas';

  @override
  String get apiaryNotesHint => 'Flora, acessos, observações…';

  @override
  String get editApiaryAction => 'Editar apiário';

  @override
  String get apiaryMapEmpty => 'Ainda não há apiários com localização.';

  @override
  String get apiaryMapUserLocationLabel => 'A sua localização';

  @override
  String get apiaryMapLocationPermissionDenied =>
      'Localização indisponível — ative o acesso à localização para ver a sua posição no mapa.';

  @override
  String get apiaryMapMeasureHintSelectFirst =>
      'Toque em dois apiários para medir a distância entre eles.';

  @override
  String apiaryMapMeasureHintSelectSecond(String name) {
    return 'Selecionado: $name. Toque noutro apiário para medir.';
  }

  @override
  String apiaryMapMeasureResult(String from, String to, String distanceKm) {
    return '$from a $to: $distanceKm km';
  }

  @override
  String get apiaryMapMeasureClear => 'Limpar seleção';

  @override
  String get apiaryMapLayerToggleLabel => 'Camada do mapa';

  @override
  String get apiaryMapLayerSatelliteAction => 'Satélite';

  @override
  String get apiaryMapLayerStreetsAction => 'Ruas';

  @override
  String get apiaryMapAttributionEsri =>
      'Powered by Esri — Fonte: Esri, Maxar, Earthstar Geographics e a comunidade de utilizadores GIS';

  @override
  String get apiaryMapAttributionOsm => '© Colaboradores do OpenStreetMap';

  @override
  String get apiaryMapRulerToggleAction => 'Medir distância';

  @override
  String get apiaryMapMeasureFromMyLocation => 'Usar a minha localização';

  @override
  String get apiaryMapRecenterAction => 'Centrar na minha localização';

  @override
  String apiaryMapInfoOpenTodos(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count tarefas em aberto',
      one: '1 tarefa em aberto',
      zero: 'Nenhuma tarefa em aberto',
    );
    return '$_temp0';
  }

  @override
  String get apiaryMapInfoViewApiary => 'Ver apiário';

  @override
  String get apiaryPlaceLabelLabel => 'Nome do local';

  @override
  String get apiaryPlaceLabelHint => 'ex.: Montargil';

  @override
  String get apiaryRegistrationNumberLabel => 'Número de registo';

  @override
  String get apiaryRegistrationNumberHint =>
      'Só se for diferente do da organização';

  @override
  String get apiaryRegistrationNumberInherited => 'Da organização';

  @override
  String get organizationDetailsTitle => 'Dados da organização';

  @override
  String get organizationRegistrationNumberLabel => 'Número de registo';

  @override
  String get organizationRegistrationNumberHint =>
      'O número de apicultor afixado nos seus apiários';

  @override
  String get organizationDetailsSaved => 'Dados da organização guardados.';

  @override
  String get organizationDetailsNoChanges => 'Sem alterações para guardar.';

  @override
  String get organizationDetailsSaveFailed =>
      'Não foi possível guardar os dados da organização.';

  @override
  String get organizationDetailsSaveConflict =>
      'Outra pessoa alterou estes dados. Volte a abrir este ecrã para ver a versão mais recente e faça a sua alteração de novo.';

  @override
  String get organizationDetailsAdminOnly =>
      'Apenas um administrador da organização pode alterar estes dados.';

  @override
  String get stockDeclarationsTitle => 'Declarações de existências';

  @override
  String get stockDeclarationsIntro =>
      'Registo opcional para apoiar as suas obrigações de declaração de existências. A aplicação nunca submete nada por si.';

  @override
  String get stockDeclarationsNoApiaries =>
      'Adicione um apiário para poder registar uma declaração.';

  @override
  String get stockDeclarationsEmpty => 'Ainda não há declarações registadas.';

  @override
  String get stockDeclarationsNoRegistrationNumber => 'Sem número de registo';

  @override
  String get stockDeclarationRecordAction => 'Registar declaração';

  @override
  String get stockDeclarationSaved => 'Declaração registada.';

  @override
  String get stockDeclarationDeleteAction => 'Eliminar declaração';

  @override
  String stockDeclarationSummary(String date, int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count colmeias',
      one: '1 colmeia',
    );
    return '$date — $_temp0';
  }

  @override
  String stockDeclarationApiaryCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count apiários',
      one: '1 apiário',
      zero: 'sem apiários',
    );
    return '$_temp0';
  }

  @override
  String stockDeclarationsCurrentHiveCount(int count) {
    return 'Colmeias atuais: $count';
  }

  @override
  String get stockDeclarationRecordDialogTitle => 'Registar declaração';

  @override
  String get stockDeclarationDetailTitle => 'Declaração';

  @override
  String get stockDeclarationNotFound =>
      'Esta declaração não está neste dispositivo.';

  @override
  String get historyFieldBreakdown => 'Detalhe por apiário';

  @override
  String get stockDeclarationDateLabel => 'Data da declaração';

  @override
  String get stockDeclarationNoteTitle => 'Nota';

  @override
  String get stockDeclarationNotesLabel => 'Nota (opcional)';

  @override
  String get stockDeclarationNotesHint =>
      'ex.: submetida no portal da autoridade';

  @override
  String get stockDeclarationRecordDialogCancelAction => 'Cancelar';

  @override
  String get stockDeclarationRecordDialogConfirmAction => 'Registar';

  @override
  String stockDeclarationHiveTotal(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count colmeias',
      one: '1 colmeia',
    );
    return '$_temp0';
  }

  @override
  String get apiaryLocationSectionLabel => 'Localização';

  @override
  String get apiaryUseCurrentLocationAction => 'Usar localização atual';

  @override
  String get apiarySetOnMapAction => 'Definir no mapa';

  @override
  String get apiaryHideMapAction => 'Ocultar mapa';

  @override
  String get apiaryLocationClearAction => 'Limpar localização';

  @override
  String get apiaryFormLocationPermissionDenied =>
      'Acesso à localização negado — ainda pode colocar um alfinete no mapa.';

  @override
  String apiaryFormLocationSet(String lat, String lon) {
    return 'Localização definida: $lat, $lon';
  }

  @override
  String get apiaryFormLocationNotSet =>
      'Sem localização definida — toque no mapa para colocar um alfinete.';

  @override
  String get apiaryLocationRequired =>
      'Defina a localização do apiário antes de guardar.';

  @override
  String get apiaryMapPickerLabel =>
      'Mapa: toque para colocar o alfinete do apiário';

  @override
  String get apiaryMapPickerRecenterAction => 'Centrar no alfinete';

  @override
  String get apiaryMapPickerMaximizeAction => 'Maximizar mapa';

  @override
  String get apiaryLocationPickerFullScreenTitle =>
      'Colocar o alfinete do apiário';

  @override
  String get apiaryLocationPickerConfirmAction => 'Confirmar localização';

  @override
  String get apiaryLocationPickerCancelAction => 'Cancelar';

  @override
  String get apiaryLocationPickerFullScreenLabel =>
      'Mapa em ecrã inteiro: toque para colocar o alfinete do apiário';

  @override
  String apiaryDistanceValue(String distanceKm) {
    return 'a $distanceKm km';
  }

  @override
  String get deleteApiaryConfirmTitle => 'Eliminar apiário?';

  @override
  String deleteApiaryConfirmMessage(String name) {
    return 'Isto elimina permanentemente “$name”. Esta ação não pode ser desfeita.';
  }

  @override
  String get deleteApiaryConfirmAction => 'Eliminar';

  @override
  String get deleteApiaryCancelAction => 'Cancelar';

  @override
  String get activityTypeHarvestLabel => 'Cresta';

  @override
  String get activityTypeFeedingLabel => 'Alimentação';

  @override
  String get activityTypeTreatmentLabel => 'Tratamento';

  @override
  String get activityTypeGenericLabel => 'Genérica';

  @override
  String get treatmentContextGeneralLabel => 'Geral / preventivo';

  @override
  String get treatmentContextDiseaseSpecificLabel =>
      'Doença/condição específica';

  @override
  String get treatmentContextDetectionOnlyLabel =>
      'Deteção apenas (sem tratamento ainda)';

  @override
  String get diseaseConditionVarroosisLabel => 'Varroose';

  @override
  String get diseaseConditionAmericanFoulbroodLabel => 'Loque americana';

  @override
  String get diseaseConditionEuropeanFoulbroodLabel => 'Loque europeia';

  @override
  String get diseaseConditionNosemosisLabel => 'Nosemose';

  @override
  String get diseaseConditionAcarapisosisLabel => 'Acariose';

  @override
  String get diseaseConditionSmallHiveBeetleLabel =>
      'Aethina tumida (pequeno besouro da colmeia)';

  @override
  String get diseaseConditionTropilaelapsLabel => 'Tropilaelaps spp.';

  @override
  String get diseaseConditionOtherLabel => 'Outra';

  @override
  String get treatmentTypeApivarAmitrazLabel => 'Apivar/amitraz';

  @override
  String get treatmentTypeOxalicAcidLabel => 'Ácido oxálico';

  @override
  String get treatmentTypeThymolLabel => 'Timol';

  @override
  String get treatmentTypeOtherLabel => 'Outro';

  @override
  String get feedTypeSyrup11Label => 'Xarope 1:1';

  @override
  String get feedTypeSyrup21Label => 'Xarope 2:1';

  @override
  String get feedTypeCandiLabel => 'Candi';

  @override
  String get feedTypePollenLabel => 'Pólen';

  @override
  String get newActivityTitle => 'Adicionar atividade';

  @override
  String get addActivityAction => 'Adicionar atividade';

  @override
  String get activityTypeFieldLabel => 'Tipo de atividade';

  @override
  String get activityOccurredAtLabel => 'Data';

  @override
  String get activityHoneySupersLabel => 'Alças de mel colhidas';

  @override
  String get activityHoneyKgLabel => 'Mel colhido (kg)';

  @override
  String get activityHivesInvolvedLabel => 'Colmeias envolvidas';

  @override
  String get activityFeedTypeLabel => 'Tipo de alimento';

  @override
  String get activityFeedAmountLabel => 'Quantidade de alimento';

  @override
  String get activityTreatmentContextFieldLabel => 'Contexto do tratamento';

  @override
  String get activityTreatmentTypeLabel => 'Produto de tratamento';

  @override
  String get activityDiseaseLabel => 'Doença / condição';

  @override
  String get activityTreatmentTypeOptionalForDetectionHint =>
      'Opcional para um registo de deteção apenas';

  @override
  String get activityLotBatchLabel => 'Identificador de lote';

  @override
  String get activityNotesLabel => 'Notas';

  @override
  String get activityFieldRequired => 'Este campo é obrigatório.';

  @override
  String get activityFieldTooLong => 'Este texto é demasiado longo.';

  @override
  String get activityFieldInvalid => 'Este valor não é válido.';

  @override
  String get activitySaveSuccess => 'Atividade guardada.';

  @override
  String get activitySaveError =>
      'Não foi possível guardar a atividade. Tente novamente.';

  @override
  String get apiaryActivitiesEmpty =>
      'Ainda não há atividades registadas para este apiário.';

  @override
  String apiaryActivitiesViewAll(int count) {
    return 'Ver todas as $count atividades';
  }

  @override
  String get activitiesEmpty =>
      'Ainda não há atividades. Adicione a sua primeira atividade com o botão abaixo.';

  @override
  String get newActivityApiaryTitle => 'Que apiário?';

  @override
  String get newActivityApiaryPrompt =>
      'Escolha o apiário a que esta atividade pertence.';

  @override
  String get newActivityNoApiaries =>
      'Uma atividade é sempre registada num apiário e ainda não tem nenhum. Adicione o seu primeiro apiário para começar.';

  @override
  String get activitiesFilterNoResults =>
      'Nenhuma atividade corresponde aos filtros.';

  @override
  String get activitiesError => 'Não foi possível carregar as atividades.';

  @override
  String get activityFilterTypeLabel => 'Tipo';

  @override
  String get activityFilterTypeAll => 'Todos os tipos';

  @override
  String get activityFilterDateRangeLabel => 'Intervalo de datas';

  @override
  String get activityFilterDateRangeUnset => 'Qualquer data';

  @override
  String activityFilterDateRangeValue(String start, String end) {
    return '$start – $end';
  }

  @override
  String get activityFilterClearAction => 'Limpar filtros';

  @override
  String get activityPerformedByYou => 'Eu';

  @override
  String activityPerformedByMember(String id) {
    return 'Membro $id';
  }

  @override
  String get activityPerformedByUnknown => 'Desconhecido';

  @override
  String activityPerformedBySemanticLabel(String who) {
    return 'Quem realizou: $who';
  }

  @override
  String get activityNoAttributesSummary => 'Sem detalhes adicionais';

  @override
  String get activityHeadlineSupersLabel => 'Alças';

  @override
  String activityHeadlineHoneyKgValue(String value) {
    return '$value kg';
  }

  @override
  String get activityHeadlineFeedAmountLabel => 'Quantidade';

  @override
  String get activityLoadError => 'Não foi possível carregar a atividade.';

  @override
  String get deleteActivity => 'Eliminar atividade';

  @override
  String get activityDeleteSuccess => 'Atividade eliminada.';

  @override
  String get activityDeleteError =>
      'Não foi possível eliminar a atividade. Tente novamente.';

  @override
  String get deleteActivityConfirmTitle => 'Eliminar atividade?';

  @override
  String get deleteActivityConfirmMessage =>
      'Isto elimina permanentemente esta atividade. Esta ação não pode ser desfeita.';

  @override
  String get deleteActivityConfirmAction => 'Eliminar';

  @override
  String get deleteActivityCancelAction => 'Cancelar';

  @override
  String get addJourney => 'Adicionar jornada';

  @override
  String get newJourneyTitle => 'Adicionar jornada';

  @override
  String get editJourneyTitle => 'Editar jornada';

  @override
  String get journeysEmpty =>
      'Ainda não há jornadas. Toque em “Adicionar jornada” para criar uma.';

  @override
  String get journeysError => 'Não foi possível carregar as jornadas.';

  @override
  String get journeysFilterNoResults =>
      'Nenhuma jornada corresponde aos filtros.';

  @override
  String get journeyFilterTypeLabel => 'Tipo';

  @override
  String get journeyFilterTypeAll => 'Todos';

  @override
  String get journeyFilterStatusLabel => 'Estado';

  @override
  String get journeyFilterStatusAll => 'Todos';

  @override
  String get journeyFilterDateRangeLabel => 'Intervalo de datas';

  @override
  String get journeyFilterDateRangeUnset => 'Qualquer data';

  @override
  String journeyFilterDateRangeValue(String start, String end) {
    return '$start – $end';
  }

  @override
  String get journeyFilterClearAction => 'Limpar filtros';

  @override
  String journeyProgressBadge(int done, int planned) {
    return '$done/$planned apiários visitados';
  }

  @override
  String get journeyNameLabel => 'Nome';

  @override
  String get journeyNameRequired => 'O nome é obrigatório.';

  @override
  String get journeyMainActivityTypeLabel => 'Atividade principal';

  @override
  String get journeyApiariesLabel => 'Apiários a visitar';

  @override
  String get journeyApiariesNoneAvailable =>
      'Ainda não há apiários — adicione um no separador Apiários primeiro.';

  @override
  String get journeyApiariesSelectAll => 'Selecionar todos';

  @override
  String get journeyApiariesClearAll => 'Limpar tudo';

  @override
  String journeyApiariesSelectedCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count apiários selecionados',
      one: '1 apiário selecionado',
      zero: 'Nenhum apiário selecionado',
    );
    return '$_temp0';
  }

  @override
  String get journeyDefaultAttributesSectionLabel =>
      'Predefinições para atividades';

  @override
  String get journeyDefaultsNotSetOption => 'Não definido';

  @override
  String get journeyLoadError => 'Não foi possível carregar a jornada.';

  @override
  String get journeySaveSuccess => 'Jornada guardada.';

  @override
  String get journeySaveError =>
      'Não foi possível guardar a jornada. Tente novamente.';

  @override
  String get closeJourneyAction => 'Fechar jornada';

  @override
  String get journeyCloseSuccess => 'Jornada fechada.';

  @override
  String get journeyCloseError =>
      'Não foi possível fechar a jornada. Tente novamente.';

  @override
  String get closeJourneyConfirmTitle => 'Fechar jornada?';

  @override
  String get closeJourneyConfirmMessage =>
      'Deixa de aparecer por predefinição ao registar uma atividade. Pode reabri-la mais tarde.';

  @override
  String get closeJourneyCancelAction => 'Cancelar';

  @override
  String get reopenJourneyAction => 'Reabrir jornada';

  @override
  String get journeyReopenSuccess => 'Jornada reaberta.';

  @override
  String get journeyReopenError =>
      'Não foi possível reabrir a jornada. Tente novamente.';

  @override
  String get journeyStatusOpenLabel => 'Aberta';

  @override
  String get journeyStatusClosedLabel => 'Fechada';

  @override
  String journeyStatusSemanticLabel(String label) {
    return 'Estado: $label';
  }

  @override
  String get deleteJourney => 'Eliminar jornada';

  @override
  String get journeyDeleteSuccess => 'Jornada eliminada.';

  @override
  String get journeyDeleteError =>
      'Não foi possível eliminar a jornada. Tente novamente.';

  @override
  String get deleteJourneyConfirmTitle => 'Eliminar jornada?';

  @override
  String get deleteJourneyConfirmMessage =>
      'Isto elimina permanentemente esta jornada. Esta ação não pode ser desfeita.';

  @override
  String get deleteJourneyConfirmAction => 'Eliminar';

  @override
  String get deleteJourneyCancelAction => 'Cancelar';

  @override
  String get journeyAttachmentLabel => 'Jornada';

  @override
  String get journeyAttachmentNone => 'Nenhuma jornada associada';

  @override
  String get journeyAttachmentAutoSelectedHint =>
      'Selecionada automaticamente — corresponde a este apiário e tipo de atividade.';

  @override
  String get journeyAttachmentChangeAction => 'Alterar';

  @override
  String get journeyAttachmentRemoveAction => 'Remover';

  @override
  String get journeyPickerTitle => 'Escolher uma jornada';

  @override
  String get journeyPickerError => 'Não foi possível carregar as jornadas.';

  @override
  String get journeyPickerNoneOption => 'Nenhuma jornada';

  @override
  String get journeyPickerNoOpenMatches =>
      'Ainda não há jornadas abertas correspondentes a este apiário e tipo de atividade.';

  @override
  String get journeyPickerShowHiddenToggle => 'Mostrar jornadas ocultas';

  @override
  String get journeyPickerShowUnplannedToggle =>
      'Mostrar jornadas que não planearam este apiário';

  @override
  String journeyPickerUnplannedOptionSemanticLabel(String name) {
    return '$name, irá adicionar este apiário ao plano';
  }

  @override
  String get journeyPickerAddsApiaryBadge => 'Adiciona apiário';

  @override
  String journeyPickerClosedOptionSemanticLabel(String name) {
    return '$name, jornada fechada';
  }

  @override
  String get journeyPickerCreateNewAction => 'Adicionar nova jornada';

  @override
  String get journeyQuickCreateTitle => 'Adicionar jornada';

  @override
  String get journeyQuickCreateCancelAction => 'Cancelar';

  @override
  String get closedJourneyConfirmTitle => 'Esta jornada está fechada';

  @override
  String closedJourneyConfirmMessage(String journeyName) {
    return '\"$journeyName\" está fechada. Adicionar esta atividade mesmo assim?';
  }

  @override
  String get closedJourneyConfirmCancelAction => 'Cancelar';

  @override
  String get closedJourneyConfirmAddAction => 'Adicionar mesmo assim';

  @override
  String get journeyRelinkConfirmTitle => 'Alterar a jornada associada?';

  @override
  String journeyRelinkConfirmMessage(
    String oldJourneyName,
    String newJourneyName,
  ) {
    return 'Esta atividade vai passar de \"$oldJourneyName\" para \"$newJourneyName\".';
  }

  @override
  String get journeyRelinkConfirmCancelAction => 'Cancelar';

  @override
  String get journeyRelinkConfirmConfirmAction => 'Confirmar';

  @override
  String get journeyStatsSectionTitle => 'Estatísticas da jornada';

  @override
  String get journeyStatsError =>
      'Não foi possível carregar as estatísticas da jornada.';

  @override
  String get journeyStatsApiariesVisitedLabel => 'Apiários visitados';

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
  String get journeyStatsHivesHarvestedLabel => 'Colmeias colhidas';

  @override
  String get journeyStatsHoneyCollectedLabel => 'Mel colhido';

  @override
  String journeyStatsHoneyCollectedValue(String kg) {
    return '$kg kg';
  }

  @override
  String get journeyStatsAverageSupersLabel => 'Média alças/colmeia';

  @override
  String get journeyStatsAverageSupersNoData => 'Ainda sem dados';

  @override
  String journeyStatsMissingLabel(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Faltam $countString apiários',
      one: 'Falta 1 apiário',
      zero: 'Todos os apiários planeados foram visitados',
    );
    return '$_temp0';
  }

  @override
  String get journeyStatsHivesWorkedLabel => 'Colmeias trabalhadas';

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
  String get journeyStatsMoreAction => 'Mais estatísticas';

  @override
  String get journeyStatsDetailTitle => 'Mais estatísticas';

  @override
  String get journeyStatsDetailFilterAll => 'Todos';

  @override
  String get journeyStatsDetailFilterVisited => 'Visitados';

  @override
  String get journeyStatsDetailFilterNotVisited => 'Não visitados';

  @override
  String get journeyStatsDetailSortLabel => 'Ordenar por';

  @override
  String get journeyStatsDetailSortName => 'Nome';

  @override
  String get journeyStatsDetailSortKgPerHive => 'Kg/colmeia';

  @override
  String get journeyStatsDetailSortSupersPerHive => 'Alças/colmeia';

  @override
  String get journeyStatsDetailSortFeedAmount => 'Quantidade de alimento';

  @override
  String get journeyStatsDetailSortHivesInvolved => 'Colmeias envolvidas';

  @override
  String get journeyStatsDetailEmpty =>
      'Nenhum apiário corresponde ao filtro atual.';

  @override
  String get journeyStatsDetailHiveCountLabel => 'Colmeias atuais';

  @override
  String get journeyStatsDetailHoneyKgLabel => 'Mel (kg)';

  @override
  String get journeyStatsDetailSupersLabel => 'Alças';

  @override
  String get journeyStatsDetailKgPerHiveLabel => 'Kg/colmeia';

  @override
  String get journeyStatsDetailSupersPerHiveLabel => 'Alças/colmeia';

  @override
  String get journeyStatsDetailFeedAmountLabel => 'Quantidade de alimento';

  @override
  String get journeyStatsDetailHivesInvolvedLabel => 'Colmeias envolvidas';

  @override
  String get journeyStatsDetailNoDataValue => '—';

  @override
  String journeyStatsDetailFeedingSummary(String amount) {
    return 'Quantidade total de alimento: $amount';
  }

  @override
  String journeyStatsDetailTreatedSummary(int treated, int planned) {
    final intl.NumberFormat treatedNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String treatedString = treatedNumberFormat.format(treated);
    final intl.NumberFormat plannedNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String plannedString = plannedNumberFormat.format(planned);

    return '$treatedString/$plannedString apiários tratados';
  }

  @override
  String get journeyDetailTitle => 'Jornada';

  @override
  String get editJourneyAction => 'Editar jornada';

  @override
  String journeyDetailDefaultAttributesLabel(String values) {
    return 'Predefinições: $values';
  }

  @override
  String get journeyDetailApiariesTitle => 'Apiários';

  @override
  String get journeyDetailApiaryNameUnknown => 'Apiário desconhecido';

  @override
  String get journeyDetailApiaryVisitedBadge => 'Visitado';

  @override
  String get journeyDetailApiaryPlannedBadge => 'Planeado';

  @override
  String get journeyDetailApiaryNotVisitedYet => 'Ainda não visitado';

  @override
  String get journeyDetailApiariesEmpty =>
      'Ainda não há apiários nesta jornada.';

  @override
  String get todosEmpty => 'Ainda não há tarefas.';

  @override
  String get todosFilterNoResults => 'Nenhuma tarefa corresponde aos filtros.';

  @override
  String get todosError => 'Não foi possível carregar as tarefas.';

  @override
  String get todoFilterStatusLabel => 'Estado';

  @override
  String get todoFilterStatusAll => 'Todas';

  @override
  String get todoFilterStatusOpen => 'Em aberto';

  @override
  String get todoFilterStatusNeedsAttention => 'A tratar';

  @override
  String get todoFilterStatusOverdue => 'Atrasada';

  @override
  String get todoFilterStatusDone => 'Concluída';

  @override
  String get todoFilterPriorityLabel => 'Prioridade';

  @override
  String get todoFilterPriorityAll => 'Todas as prioridades';

  @override
  String get todoPriorityLowLabel => 'Baixa';

  @override
  String get todoPriorityMediumLabel => 'Média';

  @override
  String get todoPriorityHighLabel => 'Alta';

  @override
  String get todoFilterDueLabel => 'Prazo';

  @override
  String get todoFilterDueAny => 'Qualquer data';

  @override
  String get todoFilterDueToday => 'Vence hoje';

  @override
  String get todoFilterDueThisWeek => 'Vence esta semana';

  @override
  String get todoFilterDueThisMonth => 'Vence este mês';

  @override
  String get todoFilterClearAction => 'Limpar filtros';

  @override
  String get todoSortFieldLabel => 'Ordenar por';

  @override
  String get todoSortFieldDueDate => 'Prazo';

  @override
  String get todoSortFieldPriority => 'Prioridade';

  @override
  String get todoSortFieldStatus => 'Estado';

  @override
  String get todoSortDirectionAscendingLabel => 'Crescente';

  @override
  String get todoSortDirectionDescendingLabel => 'Decrescente';

  @override
  String todoSortDirectionAction(String direction) {
    return 'Sentido da ordenação: $direction';
  }

  @override
  String todoFilterChipLabel(String label, String value) {
    return '$label: $value';
  }

  @override
  String get todoDueDateUnset => 'Sem prazo';

  @override
  String get todoOverdueBadge => 'Atrasada';

  @override
  String todoStatusSemanticLabel(String status) {
    return 'Estado: $status';
  }

  @override
  String get addTodo => 'Adicionar tarefa';

  @override
  String get newTodoTitle => 'Adicionar tarefa';

  @override
  String get todoDetailTitle => 'Tarefa';

  @override
  String get editTodoTitle => 'Editar tarefa';

  @override
  String get editTodoAction => 'Editar tarefa';

  @override
  String get todoTitleLabel => 'Título';

  @override
  String get todoTitleRequired => 'O título é obrigatório.';

  @override
  String get todoDescriptionLabel => 'Descrição';

  @override
  String get todoDescriptionUnset => 'Sem descrição';

  @override
  String get todoDueDateFieldLabel => 'Prazo';

  @override
  String get todoDueDateClearAction => 'Limpar prazo';

  @override
  String get todoPriorityFieldLabel => 'Prioridade';

  @override
  String get todoAssigneeFieldLabel => 'Responsável';

  @override
  String get todoApiaryFieldLabel => 'Apiário';

  @override
  String get todoAssigneeUnassigned => 'Sem responsável';

  @override
  String todoAssigneeUnknown(String id) {
    return 'Membro $id';
  }

  @override
  String get todoAssigneeNoneAvailable => 'Ainda não há membros disponíveis.';

  @override
  String get todoApiaryNone => 'Sem apiário';

  @override
  String get todoApiaryUnknown => 'Apiário desconhecido';

  @override
  String get todoDetailFieldsHeader => 'Detalhes';

  @override
  String get todoCompletedAtLabel => 'Concluída em';

  @override
  String get todoCompleteAction => 'Marcar como concluída';

  @override
  String get todoReopenAction => 'Reabrir';

  @override
  String get todoCompleteSuccess => 'Tarefa concluída.';

  @override
  String get todoCompleteError =>
      'Não foi possível atualizar a tarefa. Tente novamente.';

  @override
  String get todoReopenSuccess => 'Tarefa reaberta.';

  @override
  String get todoReopenError =>
      'Não foi possível atualizar a tarefa. Tente novamente.';

  @override
  String get todoSaveSuccess => 'Tarefa guardada.';

  @override
  String get todoSaveError =>
      'Não foi possível guardar a tarefa. Tente novamente.';

  @override
  String get todoLoadError => 'Não foi possível carregar a tarefa.';

  @override
  String get deleteTodo => 'Eliminar tarefa';

  @override
  String get todoDeleteSuccess => 'Tarefa eliminada.';

  @override
  String get todoDeleteError =>
      'Não foi possível eliminar a tarefa. Tente novamente.';

  @override
  String get deleteTodoConfirmTitle => 'Eliminar tarefa?';

  @override
  String get deleteTodoConfirmMessage =>
      'Isto elimina permanentemente esta tarefa. Esta ação não pode ser desfeita.';

  @override
  String get deleteTodoConfirmAction => 'Eliminar';

  @override
  String get deleteTodoCancelAction => 'Cancelar';

  @override
  String get historySectionTitle => 'Histórico';

  @override
  String get historyScreenTitle => 'Histórico';

  @override
  String get historyEmpty => 'Ainda não há alterações registadas.';

  @override
  String get historyError => 'Não foi possível carregar o histórico.';

  @override
  String get historyViewAllAction => 'Ver tudo';

  @override
  String get historyEventCreated => 'Criação';

  @override
  String get historyEventUpdated => 'Alteração';

  @override
  String get historyEventDeleted => 'Eliminação';

  @override
  String get historyEventSuperseded => 'Substituição';

  @override
  String get historyEventUnknown => 'Alteração';

  @override
  String historyChangedFieldsValue(String fields) {
    return 'Campos alterados: $fields';
  }

  @override
  String get historySupersededDetail =>
      'Substituído por uma versão mais recente de outro dispositivo.';

  @override
  String get historyActorYou => 'Eu';

  @override
  String historyActorMember(String id) {
    return 'Membro $id';
  }

  @override
  String get historyActorUnknown => 'Desconhecido';

  @override
  String historyEntrySemanticLabel(
    String event,
    String actor,
    String timestamp,
  ) {
    return '$event, $actor, $timestamp';
  }

  @override
  String get historyFieldLocation => 'Localização';

  @override
  String get historyFieldActivityType => 'Tipo de atividade';

  @override
  String get historyFieldAttributes => 'Detalhes';

  @override
  String get historyFieldApiary => 'Apiário';

  @override
  String get historyFieldStatus => 'Estado';

  @override
  String get discardChangesTitle => 'Descartar alterações?';

  @override
  String get discardChangesMessage =>
      'Tem alterações por guardar. Se sair agora, serão perdidas.';

  @override
  String get discardChangesConfirmAction => 'Descartar';

  @override
  String get discardChangesCancelAction => 'Continuar a editar';

  @override
  String notificationTodoDueSoon(String title) {
    return '\"$title\" vence brevemente.';
  }

  @override
  String notificationTodoOverdue(String title) {
    return 'A tarefa \"$title\" está atrasada.';
  }

  @override
  String get notificationSyncCompleted =>
      'Todas as alterações foram sincronizadas.';

  @override
  String get homeTasksSectionTitle => 'Tarefas a tratar';

  @override
  String homeTasksCountLabel(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count tarefas a precisar de atenção',
      one: '1 tarefa a precisar de atenção',
    );
    return '$_temp0';
  }

  @override
  String homeTasksViewAllAction(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Ver as $count tarefas',
      one: 'Ver a tarefa',
    );
    return '$_temp0';
  }

  @override
  String homeTodoOverdueBadge(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: '$days d de atraso',
      one: '1 d de atraso',
    );
    return '$_temp0';
  }

  @override
  String homeTodoOverdueLabel(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: '$days dias de atraso',
      one: '1 dia de atraso',
    );
    return '$_temp0';
  }

  @override
  String get homeTodoDueSoonBadge => 'Breve';

  @override
  String get homeTodoDueSoonLabel => 'Vence brevemente';

  @override
  String get homeJourneysSectionTitle => 'Jornadas em curso';

  @override
  String homeJourneysCountLabel(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count jornadas em curso',
      one: '1 jornada em curso',
    );
    return '$_temp0';
  }

  @override
  String get homeJourneysViewAllAction => 'Ver todas as jornadas';

  @override
  String get homeApiariesSectionTitle => 'Sem visita recente';

  @override
  String homeApiariesCountLabel(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count apiários sem visita recente',
      one: '1 apiário sem visita recente',
    );
    return '$_temp0';
  }

  @override
  String get homeApiaryNeverVisitedSubtitle =>
      'Ainda sem atividades registadas';

  @override
  String get homeApiaryNeverVisitedBadge => 'Nunca';

  @override
  String homeApiaryLastVisitSubtitle(String date) {
    return 'Última visita a $date';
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
      other: '$days dias desde a última visita',
      one: '1 dia desde a última visita',
    );
    return '$_temp0';
  }

  @override
  String get homeFirstRunMessage =>
      'Vamos criar o seu primeiro apiário.\n\nDepois de adicionar um apiário e começar a registar atividades, este ecrã mostra o que precisa da sua atenção.';

  @override
  String get homeFirstRunAction => 'Adicionar o primeiro apiário';

  @override
  String homeAllClearMessage(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'nos últimos $days dias',
      one: 'no último dia',
    );
    return 'Nada precisa da sua atenção.\n\nNenhuma tarefa está atrasada ou a vencer, nenhuma jornada está aberta e todos os apiários foram visitados $_temp0.';
  }

  @override
  String get homeUnavailableMessage =>
      'Não foi possível ler os dados guardados neste dispositivo.\n\nO Início não consegue mostrar o que precisa da sua atenção até isso ser resolvido. Tente novamente. Se continuar a falhar, reabra a aplicação.';

  @override
  String get homeUnavailableNotice =>
      'Não foi possível ler alguns dados neste dispositivo, por isso isto pode estar incompleto.';

  @override
  String get toastDetailsAction => 'Detalhes';

  @override
  String get toastDetailsCloseAction => 'Fechar';

  @override
  String get notFoundTitle => 'Não encontrado';

  @override
  String get notFoundMessage =>
      'A ligação que seguiu não leva a lado nenhum na aplicação.\n\nPode estar desatualizada ou aquilo para onde apontava pode ter sido eliminado. O resto não mudou — continue a partir do Início ou de qualquer outra área.';

  @override
  String get notFoundHomeAction => 'Ir para o Início';

  @override
  String get otherVersionTitle => 'Feche os outros separadores para continuar';

  @override
  String get otherVersionBody =>
      'Há outro separador ou janela com uma versão diferente do BeekeepingIT. Guarde o que estiver a fazer lá e feche-o, ou recarregue este separador. Depois, este abre sozinho. As alterações que já guardou estão seguras neste dispositivo.';

  @override
  String linkKeptSessionTitle(String account) {
    return 'Tem a sessão iniciada como $account';
  }

  @override
  String get linkKeptSessionTitleNoName => 'Já tem a sessão iniciada';

  @override
  String get linkKeptSessionBody =>
      'A ligação que abriu não mudou a conta em uso aqui. Para usar outra conta, termine a sessão e inicie sessão com essa conta.';

  @override
  String get linkKeptSessionUnsent =>
      'Terminar a sessão apaga deste dispositivo as alterações que ainda não foram enviadas.';

  @override
  String get linkKeptSessionContinue => 'Continuar';

  @override
  String get errorNetwork =>
      'Sem ligação ao servidor. Verifique a ligação à Internet.';

  @override
  String get errorUnauthorized => 'A sessão terminou. Inicie sessão novamente.';

  @override
  String get errorForbidden => 'Não tem permissão para fazer isto.';

  @override
  String get errorNotFound => 'Isto já não existe.';

  @override
  String get errorConflict =>
      'Foi alterado entretanto. Verifique os valores atuais.';

  @override
  String get errorRateLimited => 'Demasiados pedidos. Aguarde um momento.';

  @override
  String get errorValidation =>
      'Alguns valores não foram aceites. Verifique-os.';

  @override
  String get errorServer =>
      'Ocorreu um problema no servidor. Tente novamente mais tarde.';

  @override
  String get errorGeneric => 'Ocorreu um erro. Tente novamente.';

  @override
  String get errorTryAgain => 'Tente novamente.';

  @override
  String get errorRetryAction => 'Tentar novamente';

  @override
  String get errorNotOnDevice =>
      'Este registo não está neste dispositivo. Pode ainda não ter sido sincronizado.';

  @override
  String get profileLoadError => 'Não foi possível carregar o seu perfil.';

  @override
  String get organizationLoadError =>
      'Não foi possível carregar a sua organização.';

  @override
  String get stockDeclarationsLoadError =>
      'Não foi possível carregar as declarações.';

  @override
  String get todoAssigneeLoadError =>
      'Não foi possível carregar a lista de membros.';

  @override
  String get fieldErrorRequired => 'Preencha este campo.';

  @override
  String get fieldErrorTooLong => 'Este texto é demasiado longo.';

  @override
  String get fieldErrorInvalid => 'Este valor não é válido.';

  @override
  String get invitationAlreadyPending =>
      'Essa pessoa já tem um convite pendente.';

  @override
  String get invitationOrganizationGone =>
      'Pode já não pertencer a esta organização.';

  @override
  String get invitationGone => 'Este convite já não está disponível.';

  @override
  String get invitationResendRefused =>
      'Pode já ter tido resposta ou ter sido enviado demasiadas vezes. Se continuar pendente, revogue-o e convide novamente.';

  @override
  String get invitationRateLimited =>
      'De momento não é possível enviar mais emails de convite. Tente novamente mais tarde.';

  @override
  String get invitationUnconfirmed =>
      'Não foi possível confirmar se o convite foi enviado. Verifique a lista.';

  @override
  String get invitationUnconfirmedOffline =>
      'Sem ligação ao servidor. Não foi possível confirmar se o convite foi enviado.';

  @override
  String get invitationAdminOnly => 'Só um administrador pode fazer isto.';

  @override
  String get membersRevokeError => 'Não foi possível revogar o convite.';

  @override
  String get membersLoadMoreError => 'Não foi possível carregar mais.';

  @override
  String get membersUnknownValue => 'Desconhecido';

  @override
  String get organizationEmailUnconfirmed =>
      'Verifique se o seu endereço de email está confirmado e tente novamente.';

  @override
  String get organizationAlreadyMember => 'Já pertence a uma organização.';

  @override
  String get exportTitle => 'Exportar dados';

  @override
  String get exportIntro =>
      'Uma cópia dos dados da sua organização: apiários e respetivas contagens de colmeias, atividades, jornadas, declarações de existências, e o nome e o número de registo da organização. Os apiários e as jornadas eliminados estão incluídos, marcados como eliminados.';

  @override
  String get exportNotIncluded =>
      'Não inclui tarefas, membros, quem fez cada atividade nem o histórico de alterações.';

  @override
  String get exportZipNote =>
      'O ficheiro é um zip. As tabelas CSV que contém abrem numa aplicação de folha de cálculo.';

  @override
  String get exportFormatCsv => 'CSV: tabelas para uma folha de cálculo';

  @override
  String get exportFormatJson => 'JSON: dados para outros programas';

  @override
  String exportUnsent(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          '$count alterações neste dispositivo ainda não foram enviadas e não ficarão no ficheiro.',
      one: '1 alteração neste dispositivo ainda não foi enviada e não ficará no ficheiro.',
    );
    return '$_temp0';
  }

  @override
  String get exportUnchecked =>
      'Não foi possível verificar se há alterações neste dispositivo que não chegaram ao servidor. Se houver, não ficarão no ficheiro.';

  @override
  String exportRefused(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count alterações foram rejeitadas e não ficarão no ficheiro.',
      one: '1 alteração foi rejeitada e não ficará no ficheiro.',
    );
    return '$_temp0';
  }

  @override
  String get exportButton => 'Exportar';

  @override
  String get exportBusy => 'A preparar o ficheiro';

  @override
  String get exportSaveButton => 'Guardar ficheiro';

  @override
  String exportReady(String name) {
    return 'O ficheiro $name está pronto.';
  }

  @override
  String get exportCheckFile =>
      'Confirme que o ficheiro lá está, por exemplo em Transferências ou Ficheiros.';

  @override
  String get exportFailed => 'Não foi possível exportar.';

  @override
  String get exportOrganizationChanged =>
      'A sua organização mudou, por isso nada foi exportado.';

  @override
  String get exportSaveFailed =>
      'Não foi possível guardar o ficheiro. Tente novamente.';

  @override
  String get leaveOrganizationButton => 'Sair da organização';

  @override
  String leaveBody(String name) {
    return 'Deixa de ter acesso a $name. Os dados são removidos deste dispositivo.';
  }

  @override
  String get leaveConfirmButton => 'Sair';

  @override
  String get leaveHandOverFirst =>
      'Mais ninguém administra esta organização. Dê a função de administrador a outro membro antes de sair.';

  @override
  String leaveDeletesTitle(String name) {
    return 'Sair elimina $name';
  }

  @override
  String get leaveDeletesBody =>
      'Não há mais membros. Ao sair, a organização e todos os seus dados são eliminados: deixam de estar acessíveis de imediato e são apagados no prazo de um dia. As cópias de segurança mantêm-se até expirarem. Esta ação não pode ser desfeita.';

  @override
  String get leaveDeletesRecords =>
      'Guardar os registos que a lei exige é da sua responsabilidade. Exporte primeiro os seus dados.';

  @override
  String get leaveDeletesTick =>
      'Compreendo que esta ação não pode ser desfeita';

  @override
  String get leaveDeleteButton => 'Eliminar a organização e sair';

  @override
  String get leaveOffline => 'Precisa de ligação para sair.';

  @override
  String get leaveCouldNotCheck =>
      'Não foi possível verificar o que acontece ao sair.';

  @override
  String leaveUnsent(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count alterações neste dispositivo ainda não foram enviadas.',
      one: '1 alteração neste dispositivo ainda não foi enviada.',
    );
    return '$_temp0';
  }

  @override
  String leaveRefused(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          '$count alterações foram rejeitadas e só existem neste dispositivo.',
      one: '1 alteração foi rejeitada e só existe neste dispositivo.',
    );
    return '$_temp0';
  }

  @override
  String get leaveUnchecked =>
      'Não foi possível verificar se há alterações por enviar neste dispositivo.';

  @override
  String get leaveDiscardConfirm =>
      'As alterações por enviar só existem neste dispositivo. Não é possível recuperá-las.';

  @override
  String get leaveDiscardNotExported =>
      'O que só existe aqui não está na exportação.';

  @override
  String get leaveDiscardButton => 'Sair e descartá-las';

  @override
  String get leaveCancelButton => 'Cancelar';

  @override
  String get leaveOtherDevices =>
      'As alterações noutros dispositivos que não foram enviadas perdem-se.';

  @override
  String get leaveOutcomeChanged =>
      'Algo mudou na organização. Verifique novamente.';

  @override
  String get leaveError => 'Não foi possível sair da organização.';

  @override
  String get leaveUnconfirmed =>
      'Não foi possível confirmar se saiu. As alterações feitas agora podem perder-se.';

  @override
  String leaveDone(String name) {
    return 'Saiu de $name.';
  }

  @override
  String leaveDeletedDone(String name) {
    return 'Eliminou $name.';
  }

  @override
  String invitationCardTitle(String name) {
    return 'Recebeu um convite para $name';
  }

  @override
  String get invitationCardButton => 'Ver convite';

  @override
  String invitationJoinButton(String name) {
    return 'Juntar-se a $name';
  }

  @override
  String switchBody(String oldName, String newName) {
    return 'Juntar-se a $newName implica sair de $oldName.';
  }

  @override
  String switchButton(String oldName, String newName) {
    return 'Sair de $oldName e juntar-se a $newName';
  }

  @override
  String switchDeleteButton(String oldName, String newName) {
    return 'Eliminar $oldName e juntar-se a $newName';
  }

  @override
  String get switchError => 'Não foi possível juntar-se à organização.';

  @override
  String get switchUnconfirmed =>
      'Não foi possível confirmar se se juntou à organização. As alterações feitas agora podem perder-se.';

  @override
  String switchDone(String name) {
    return 'Juntou-se a $name.';
  }

  @override
  String get organizationTooManyDeletions =>
      'As organizações que eliminou ainda estão a ser apagadas. Tente novamente amanhã.';

  @override
  String removedChangesTitle(String name) {
    return 'Já não pertence a $name.';
  }

  @override
  String get removedChangesTitleNoName =>
      'Já não pertence à organização anterior.';

  @override
  String removedChangesBody(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count alterações por enviar neste dispositivo foram removidas.',
      one: '1 alteração por enviar neste dispositivo foi removida.',
    );
    return '$_temp0';
  }

  @override
  String get removedChangesBodyUnknown =>
      'Podem ter sido removidas alterações por enviar neste dispositivo.';

  @override
  String get leaveDeleteDiscardButton =>
      'Eliminar a organização e descartá-las';

  @override
  String get switchOffline =>
      'Precisa de ligação para se juntar à organização.';

  @override
  String get joinUnconfirmed =>
      'Não foi possível confirmar se se juntou à organização.';
}

/// The translations for Portuguese, as used in Portugal (`pt_PT`).
class AppLocalizationsPtPt extends AppLocalizationsPt {
  AppLocalizationsPtPt() : super('pt_PT');
}
