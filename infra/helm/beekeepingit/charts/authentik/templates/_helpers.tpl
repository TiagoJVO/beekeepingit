{{/*
Shared secret-value resolution for the two Authentik Secrets this subchart owns.

The bundled-Postgres password must be IDENTICAL in both `beekeepingit-authentik-config`
(as `AUTHENTIK_POSTGRESQL__PASSWORD`, read by the server/worker) and
`beekeepingit-authentik-postgresql` (as `password`, read by the bundled Postgres). It
must also PERSIST across `helm upgrade` — regenerating it would lock Authentik out of
its own database.

Same `lookup` (preserve existing) + `randAlphaNum` (generate on first install) idiom as
the other subcharts' credential Secrets, but with one extra twist for the cross-Secret
consistency: because two templates that each called `randAlphaNum` independently would
diverge on a fresh install (no cluster state for `lookup` to find), the generated values
are computed ONCE here and MEMOIZED on the shared root context (`$.Values.__authentikGenerated`),
so whichever of the two Secret templates renders first wins and the other reads back the
exact same value. On `helm upgrade`, `lookup` finds the persisted Secret and reuses it, so
`randAlphaNum` is never reached. During `helm template`/`helm lint` (no live cluster)
`lookup` always returns nil, so a fresh value is generated every render — harmless, since
nothing is applied.
*/}}
{{- define "authentik.secrets" -}}
{{- if not (hasKey .Values "__authentikGenerated") -}}
  {{- $ns := .Values.global.namespace -}}
  {{- $config := lookup "v1" "Secret" $ns "beekeepingit-authentik-config" -}}
  {{- $pg := lookup "v1" "Secret" $ns "beekeepingit-authentik-postgresql" -}}
  {{- $secretKey := "" -}}
  {{- $bootstrapPassword := "" -}}
  {{- $bootstrapToken := "" -}}
  {{- $pgPassword := "" -}}
  {{- if $config -}}
    {{- $secretKey = index $config.data "AUTHENTIK_SECRET_KEY" | b64dec -}}
    {{- $bootstrapPassword = index $config.data "AUTHENTIK_BOOTSTRAP_PASSWORD" | b64dec -}}
    {{- $bootstrapToken = index $config.data "AUTHENTIK_BOOTSTRAP_TOKEN" | b64dec -}}
    {{- $pgPassword = index $config.data "AUTHENTIK_POSTGRESQL__PASSWORD" | b64dec -}}
  {{- else -}}
    {{- $secretKey = randAlphaNum 50 -}}
    {{- $bootstrapPassword = randAlphaNum 32 -}}
    {{- $bootstrapToken = randAlphaNum 60 -}}
    {{- /* Prefer an already-persisted Postgres password even if the config Secret is
           somehow missing, so a partial-recreate can't orphan the database. */ -}}
    {{- if $pg -}}
      {{- $pgPassword = index $pg.data "password" | b64dec -}}
    {{- else -}}
      {{- $pgPassword = randAlphaNum 32 -}}
    {{- end -}}
  {{- end -}}
  {{- $_ := set .Values "__authentikGenerated" (dict
        "secretKey" $secretKey
        "bootstrapPassword" $bootstrapPassword
        "bootstrapToken" $bootstrapToken
        "pgPassword" $pgPassword) -}}
{{- end -}}
{{- end -}}
{{/*
First credentials of the platform operator (#899), memoized like `authentik.secrets` because the
Secret and the blueprint's hash of it must agree. In order of precedence:
  1. what `beekeepingit-platform-operator` already holds: the account is created once, so later
     input could not change it, and a stable hash keeps the blueprint file unchanged;
  2. the owner's `beekeepingit-authentik-operator-credentials` (keys email, password), created by
     infra/cluster/scaleway-up.sh, either key optional;
  3. a random password and an address in the reserved `.invalid` domain, which nobody can own.
A password that is too short stops the render: never an empty or weak operator password.
*/}}
{{- define "authentik.operator" -}}
{{- if not (hasKey .Values "__authentikOperator") -}}
  {{- $ns := .Values.global.namespace -}}
  {{- $own := dig "data" dict (lookup "v1" "Secret" $ns "beekeepingit-platform-operator" | default dict) -}}
  {{- $input := dig "data" dict (lookup "v1" "Secret" $ns "beekeepingit-authentik-operator-credentials" | default dict) -}}
  {{- $email := coalesce (get $own "email" | b64dec) (get $input "email" | b64dec) "platform-operator@beekeepingit.invalid" -}}
  {{- $password := coalesce (get $own "password" | b64dec) (get $input "password" | b64dec) (randAlphaNum 40) -}}
  {{- if lt (len $password) 16 -}}
    {{- fail "the platform operator password must have at least 16 characters (PLATFORM_OPERATOR_PASSWORD, #899)" -}}
  {{- end -}}
  {{- if not (regexMatch "^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+$" $email) -}}
    {{- fail "the platform operator email is not a plain email address (PLATFORM_OPERATOR_EMAIL, #899)" -}}
  {{- end -}}
  {{- $hash := get $own "password-hash" | b64dec -}}
  {{- if not $hash -}}
    {{- $hash = printf "bcrypt_sha256$%s" (bcrypt (sha256sum $password)) -}}
  {{- end -}}
  {{- $_ := set .Values "__authentikOperator" (dict
        "email" $email
        "password" $password
        "passwordHash" $hash
        "subject" (get $own "subject" | b64dec | default uuidv4)) -}}
{{- end -}}
{{- end -}}
