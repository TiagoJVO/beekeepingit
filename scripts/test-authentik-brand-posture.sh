#!/usr/bin/env bash
# Negative cases for scripts/check-authentik-brand-posture.sh (#648).
#
# A textual guard can stop looking without saying so — the same reason
# test-logout-invalidation-posture.sh and test-authorization-redirect-posture.sh run
# alongside their guards rather than on trust. Each case below is a way the Authentik
# surfaces silently go back to looking like a different product (or the branding stops
# being the app's own), applied to a COPY of the tree in a temp dir. Nothing here mutates
# the working tree.
#
# Also asserts the unmutated copy PASSES — a guard that fails on everything kills every
# mutant and protects nothing.
#
# Run by `task repo:authentik-brand-posture` -> `task repo:lint` -> `task ci`.
#
# Exit codes: 0 = every mutant rejected and the clean tree accepted, 1 = a gap.
#
# shellcheck disable=SC2016
# Every mutation below is a shell snippet passed to an inner `bash -c`, so its `$BP`/`$CV`/
# `$ET`/`$RT`/`$TX`/`$FR`/`$GF`/`$GO`/`$MK`/`$MC`/`$R` are DELIBERATELY single-quoted: they must expand in that inner shell
# against the temp-tree paths exported for it, not in this one.
set -uo pipefail

repo_root="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
guard="${repo_root}/scripts/check-authentik-brand-posture.sh"
chart_rel="infra/helm/beekeepingit/charts/authentik"

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

# The exact set of files the guard reads. Rebuilt fresh per case so mutations never stack.
seed_tree() {
  local root="$1"
  rm -rf "${root}"
  mkdir -p "${root}/${chart_rel}/files/email" "${root}/${chart_rel}/templates" \
    "${root}/infra/helm/beekeepingit/environments" \
    "${root}/client/lib/theming" "${root}/client/web/icons" "${root}/docs/brand/logos" "${root}/client/fonts"
  cp -R "${repo_root}/client/fonts/Archivo" "${repo_root}/client/fonts/PlayfairDisplay" "${root}/client/fonts/"
  cp -R "${repo_root}/${chart_rel}/files/fonts" "${root}/${chart_rel}/files/" 2>/dev/null || true
  cp "${repo_root}/docs/brand/logos/beekeepingit-on-dark.svg" "${root}/docs/brand/logos/"
  cp "${repo_root}/${chart_rel}/files/beekeepingit-logo.svg" "${root}/${chart_rel}/files/" 2>/dev/null || true
  cp "${repo_root}/.sourceignore" "${root}/"
  cp "${repo_root}/${chart_rel}/files/beekeepingit.blueprint.yaml" "${root}/${chart_rel}/files/"
  cp "${repo_root}/${chart_rel}/files/beekeepingit-mark.png" "${root}/${chart_rel}/files/"
  cp "${repo_root}/${chart_rel}"/files/email/* "${root}/${chart_rel}/files/email/"
  mkdir -p "${root}/services/organizations/api"
  cp "${repo_root}/services/organizations/api/email_frame.html" \
    "${repo_root}/services/organizations/api/invitation_email.go" "${root}/services/organizations/api/"
  cp "${repo_root}/${chart_rel}/templates/email-templates-configmap.yaml" "${root}/${chart_rel}/templates/"
  cp "${repo_root}/${chart_rel}/values.yaml" "${root}/${chart_rel}/"
  cp "${repo_root}/${chart_rel}/templates/config-secret.yaml" "${root}/${chart_rel}/templates/"
  cp "${repo_root}/${chart_rel}/templates/media-configmap.yaml" "${root}/${chart_rel}/templates/" 2>/dev/null || true
  cp "${repo_root}/infra/helm/beekeepingit/values.yaml" "${root}/infra/helm/beekeepingit/"
  cp "${repo_root}"/infra/helm/beekeepingit/environments/*.yaml "${root}/infra/helm/beekeepingit/environments/"
  cp "${repo_root}/client/lib/theming/brand_tokens.dart" "${root}/client/lib/theming/"
  cp "${repo_root}/client/web/icons/Icon-192.png" "${root}/client/web/icons/"
}

killed=0
survived=0
accepted=0
false_positives=0

# expect_reject <description> <mutation shell snippet, with $R as the tree root>
expect_reject() {
  local desc="$1" mutation="$2"
  local root="${work}/case"
  seed_tree "${root}"
  R="${root}" BP="${root}/${chart_rel}/files/beekeepingit.blueprint.yaml" \
    CV="${root}/${chart_rel}/values.yaml" \
    CS="${root}/${chart_rel}/templates/config-secret.yaml" \
    ET="${root}/${chart_rel}/files/email/account_confirmation.html" \
    RT="${root}/${chart_rel}/files/email/password_reset.html" \
    TX="${root}/${chart_rel}/files/email/password_reset.txt" \
    FR="${root}/${chart_rel}/files/email/beekeepingit_frame.html" \
    GF="${root}/services/organizations/api/email_frame.html" \
    GO="${root}/services/organizations/api/invitation_email.go" \
    MK="${root}/${chart_rel}/files/beekeepingit-mark.png" \
    MC="${root}/${chart_rel}/templates/media-configmap.yaml" \
    bash -c "${mutation}"
  if "${guard}" "${root}" >/dev/null 2>&1; then
    printf '✗ [authentik-brand/test] MUTANT SURVIVED: %s\n' "${desc}" >&2
    survived=$((survived + 1))
  else
    killed=$((killed + 1))
  fi
}

# expect_accept <description> <mutation shell snippet, with $R as the tree root>
# The mirror of expect_reject, for edits that are LEGITIMATE. A guard whose only test is
# "does it reject" drifts towards rejecting everything, and here that would be a real cost:
# these are the values #859 has to be free to choose from, so the guard has to stay a
# gatekeeper and not become the blocker.
expect_accept() {
  local desc="$1" mutation="$2"
  local root="${work}/case"
  seed_tree "${root}"
  R="${root}" BP="${root}/${chart_rel}/files/beekeepingit.blueprint.yaml" \
    CV="${root}/${chart_rel}/values.yaml" \
    CS="${root}/${chart_rel}/templates/config-secret.yaml" \
    ET="${root}/${chart_rel}/files/email/account_confirmation.html" \
    RT="${root}/${chart_rel}/files/email/password_reset.html" \
    TX="${root}/${chart_rel}/files/email/password_reset.txt" \
    FR="${root}/${chart_rel}/files/email/beekeepingit_frame.html" \
    GF="${root}/services/organizations/api/email_frame.html" \
    GO="${root}/services/organizations/api/invitation_email.go" \
    MK="${root}/${chart_rel}/files/beekeepingit-mark.png" \
    MC="${root}/${chart_rel}/templates/media-configmap.yaml" \
    bash -c "${mutation}"
  if "${guard}" "${root}" >/dev/null 2>&1; then
    accepted=$((accepted + 1))
  else
    printf '✗ [authentik-brand/test] FALSE POSITIVE (a legitimate value was rejected): %s\n' "${desc}" >&2
    "${guard}" "${root}" >&2 || true
    false_positives=$((false_positives + 1))
  fi
}

# --- the entry itself ---------------------------------------------------------------------
expect_reject "brand entry removed (model renamed)" \
  'sed -i "s/^  - model: authentik_brands\.brand\$/  - model: authentik_brands.brandX/" "$BP"'
expect_reject "brand model name quoted (a different string to the importer)" \
  'sed -i "s/^  - model: authentik_brands\.brand\$/  - model: \"authentik_brands.brand\"/" "$BP"'
expect_reject "a second brand entry appended (last-wins)" \
  'printf "  - model: authentik_brands.brand\n    identifiers: { domain: authentik-default }\n    attrs: { branding_title: authentik }\n" >> "$BP"'
expect_reject "state: absent on the brand entry (deleted on apply)" \
  'sed -i "s/^    identifiers: { domain: authentik-default }\$/    state: absent\n    identifiers: { domain: authentik-default }/" "$BP"'
expect_reject "conditions: on the brand entry (gated off)" \
  'sed -i "s/^    identifiers: { domain: authentik-default }\$/    conditions: [false]\n    identifiers: { domain: authentik-default }/" "$BP"'
expect_reject "brand entry re-pointed at another domain" \
  'sed -i "s/domain: authentik-default/domain: example-default/" "$BP"'
expect_reject "branding_title back to authentik" \
  'sed -i "s/^      branding_title: BeekeepingIT\$/      branding_title: authentik/" "$BP"'
expect_reject "branding_custom_css emptied" \
  'sed -i "s/^      branding_custom_css: |\$/      branding_custom_css: \"\"/" "$BP"'

# --- the brand is the default, with all three flows (#957) ----------------------------------------
expect_reject "brand entry no longer says when it is the default" \
  'sed -i "/^      default:\$/,/^        \]\$/d" "$BP"'
expect_reject "brand entry takes the default from an operator's brand" \
  'sed -i "/^      default:\$/,/^        \]\$/d; s/^      branding_title: BeekeepingIT\$/      default: true\n&/" "$BP"'
expect_reject "invalidation flow no longer pinned on the brand" \
  'sed -i "/^      flow_invalidation:/d" "$BP"'
expect_reject "user-settings flow looked up with !Find (null when missing)" \
  'sed -i "s/^      flow_user_settings:.*/      flow_user_settings: !Find [authentik_flows.flow, [slug, default-user-settings-flow]]/" "$BP"'
expect_reject "sign-in flow no longer pinned on the brand" \
  'sed -i "/^      flow_authentication:/d" "$BP"'
expect_reject "the lookup of the invalidation flow writes to it" \
  'sed -i "/^    id: flow-default-invalidation\$/,+1{/state: created/d}" "$BP"'

# --- the honey primary action --------------------------------------------------------------
expect_reject "primary button back to a Bootstrap blue" \
  'sed -i "s/\.pf-c-button\.pf-m-primary{background:#FCAE1A/.pf-c-button.pf-m-primary{background:#0066CC/" "$BP"'
expect_reject "primary-button rule deleted outright" \
  'sed -i "/^        \.pf-c-button\.pf-m-primary{background:/d" "$BP"'

# --- brand values stay tokens ---------------------------------------------------------------
expect_reject "an invented ground hex on the flow pages" \
  'sed -i "s/--bkit-ground:#50446D/--bkit-ground:#1a120b/" "$BP"'
expect_reject "an invented hex in the branded email" \
  'sed -i "s/#3A2E14/#3A2E99/g" "$ET"'

# --- the two silent rewrites found in review -------------------------------------------------
expect_reject "a child combinator in the CSS (authentik rewrites > to a literal \\u003E)" \
  'sed -i "s/\.pf-c-login__main-footer-links-item a/.pf-c-login__main-footer-links-item>a/" "$BP"'
expect_reject "an @import in the CSS (off-origin fetch on the password page)" \
  'sed -i "s|^        \.pf-c-login__footer|        @import url(https://fonts.googleapis.com/css2?family=Archivo);\n        .pf-c-login__footer|" "$BP"'
expect_reject "a webfont added next to the inlined mark" \
  'sed -i "s|^        \.pf-c-login__footer|        @font-face{font-family:Archivo;src:url(https://fonts.gstatic.com/s/archivo.woff2)}\n        .pf-c-login__footer|" "$BP"'
expect_reject "a comment of several lines in the {# #} form (its text is mailed, its tags run)" \
  'printf "{# first line\n   last line #}\n" >> "$ET"'
expect_reject "a comment of several lines in the {# #} form in a text part" \
  'printf "{# first line\n   last line #}\n" >> "$TX"'

# --- the logo and the tab icon ------------------------------------------------------------------
expect_reject ".Files.Get path renamed (renders an EMPTY data URI, no error)" \
  'sed -i "s|files/beekeepingit-logo.svg|files/missing-logo.svg|" "$BP"'
expect_reject "logo swapped for a remote URL (off-origin fetch on the password page)" \
  'sed -i "s|url(\"data:image/svg+xml;base64.*b64enc }}\")|url(\"https://example.invalid/logo.svg\")|" "$BP"'
expect_reject "logo inlined without a size" \
  'sed -i "s/ | replace \"viewBox=\".*| b64enc }}/ | b64enc }}/" "$BP"'
expect_reject "logo without its text alternative" \
  'sed -i "s|content:var(--bkit-logo) / \"BeekeepingIT by Melargil\"|content:var(--bkit-logo)|" "$BP"'
expect_reject "chart copy of the mark drifts from the client icon" \
  'printf drift >> "$MK"'
expect_reject "Flux no longer keeps the chart's images" \
  ': > "$R/.sourceignore"'

# --- the email override ------------------------------------------------------------------------
expect_reject "AUTHENTIK_EMAIL__TEMPLATE_DIR dropped (branded template goes inert)" \
  'sed -i "/AUTHENTIK_EMAIL__TEMPLATE_DIR/d" "$CS"'
expect_reject "templateDir dropped from chart values" \
  'sed -i "/^  templateDir:/d" "$CV"'
expect_reject "templateDir moved off /templates (breaks the gitops mount, #858)" \
  'sed -i "s|^  templateDir: /templates\$|  templateDir: /srv/templates|" "$CV"'
expect_reject "branded email template deleted" \
  'rm -f "$ET"'

# --- the mails' words ------------------------------------------------------------------------------
expect_reject "a mail no longer in our frame" \
  'sed -i "1d" "$ET"'
expect_reject "a comment before the extends tag (an error to Django)" \
  'sed -i "1i {% comment %}notes{% endcomment %}" "$ET"'
expect_reject "a mail without its text part" \
  'rm -f "${ET%.html}.txt"'
expect_reject "a mail names the sign-in server" \
  'sed -i "s/BeekeepingIT account/authentik account/" "$ET"'
expect_reject "a catalogue string back (its words are not ours)" \
  'printf "{%% trans \"Welcome!\" %%}\n" >> "$ET"'
expect_reject "a blocktrans block in a text part" \
  'printf "{%% blocktrans %%}Hi{%% endblocktrans %%}\n" >> "$TX"'
expect_reject "the confirmation mail loses its Portuguese" \
  'sed -i "s/== \"pt\"/== \"xx\"/g" "$ET"'
expect_reject "the reset text never reads the language (always English)" \
  'sed -i "s/{% get_current_language as LANGUAGE_CODE %}//" "$TX"'
expect_reject "a text part that escapes the link" \
  'sed -i "s/{% autoescape off %}//; s/{% endautoescape %}//" "$TX"'
expect_accept "the sign-in server named in a comment" \
  'printf "{%% comment %%}\nauthentik sends this.\n{%% endcomment %%}\n" >> "$ET"'

# --- the shared frame ------------------------------------------------------------------------------
expect_reject "the Go frame drifts from the sign-in server's" \
  'sed -i "s/max-width:520px/max-width:600px/" "$GF"'
expect_reject "the frame loses its language" \
  'sed -i "/<html /s/ lang=.* dir=/ dir=/" "$FR" "$GF"'
expect_reject "the language is not repeated inside the body (webmail drops <html>)" \
  'sed -i "/<div lang=/s/ lang=.* dir=/ dir=/" "$FR" "$GF"'
expect_reject "the frame loses its title" \
  'sed -i "/<title>/d" "$FR" "$GF"'
expect_reject "the colour schemes are no longer declared" \
  'sed -i "/name=\"color-scheme\"/d" "$FR" "$GF"'
expect_reject "the dark rules are gone" \
  'sed -i "s/prefers-color-scheme: dark/prefers-color-scheme: none/" "$FR" "$GF"'
expect_reject "a button that differs from the others" \
  'sed -i "s/mso-padding-alt:14px 28px;/mso-padding-alt:10px 20px;/" "$RT"'
expect_reject "a heading that differs from the others in the invitation" \
  'sed -i "s/<h1 style=\"margin:0 0 16px 0;/<h1 style=\"margin:0;/" "$GO"'

# --- the mails' logo (#1079) ----------------------------------------------------------------------
EC="${chart_rel}/templates/email-templates-configmap.yaml"
expect_reject "the logo dropped from the frame" \
  'sed -i "/<img /d" "$FR" "$GF"'
expect_reject "the logo carries a query (says who opened the mail)" \
  'sed -i "s|email-logo\.png|email-logo.png?u={{ user.pk }}|" "$FR"'
expect_reject "the logo loses its text alternative" \
  'sed -i "s| alt=\"BeekeepingIT by Melargil\"||" "$FR"'
expect_reject "the logo sends a referrer" \
  'sed -i "s| referrerpolicy=\"no-referrer\"||" "$FR"'
expect_reject "an image in a mail" \
  'printf "<img src=\"https://example.invalid/p.gif\">\n" >> "$ET"'
expect_reject "the ConfigMap no longer fills in the app's address" \
  'sed -i "s/ | replace \"__APP_ORIGIN__\".*| nindent 2 }}/ | nindent 2 }}/" "$R/'"${EC}"'"'

# --- the sender -----------------------------------------------------------------------------------
expect_reject "fromName removed" \
  'sed -i "/^  fromName: BeekeepingIT\$/d" "$CV"'
expect_reject "fromName is not the product name" \
  'sed -i "s/^  fromName: BeekeepingIT\$/  fromName: authentik/" "$CV"'
expect_reject "sender un-split back to a single from: key" \
  'sed -i "s/^  fromAddress: no-reply@beekeepingit.local\$/  from: no-reply@beekeepingit.local/" "$CV"'
expect_reject "retired from: key reintroduced in an environment overlay" \
  'printf "\nauthentik:\n  email:\n    from: no-reply@example.com\n" >> "$R/infra/helm/beekeepingit/environments/staging.yaml"'
expect_accept "the organizations sender, services.smtp.from, in an environment overlay" \
  'printf "\nservices:\n  smtp:\n    from: no-reply@example.com\n" >> "$R/infra/helm/beekeepingit/environments/dev.yaml"'
expect_reject "AUTHENTIK_EMAIL__FROM no longer composed from name + address" \
  'sed -i "s|^  AUTHENTIK_EMAIL__FROM:.*|  AUTHENTIK_EMAIL__FROM: {{ .fromAddress \| quote }}|" "$CS"'

# --- the brand's image FileFields (#859) -------------------------------------------------------------
# Every one of these is a value someone could reasonably reach for to brand the browser-tab
# favicon, and every one of them fails Authentik's `validate_file_name` — which does not lose
# an icon, it rolls the WHOLE blueprint back (Importer.apply is atomic: no provider, no
# application, no login). The guard has to be the thing that says so, because on a feature
# branch nothing else can.
expect_reject "branding_default_flow_background as a data: URI (the guess #648's comment warned about)" \
  'sed -i "s|^      branding_title: BeekeepingIT\$|      branding_default_flow_background: data:image/png;base64,AAAA\n      branding_title: BeekeepingIT|" "$BP"'
expect_reject "branding_default_flow_background as an absolute pod path (rides the #858 mount)" \
  'sed -i "s|^      branding_title: BeekeepingIT\$|      branding_default_flow_background: /templates/email/favicon.png\n      branding_title: BeekeepingIT|" "$BP"'
expect_reject "branding_default_flow_background as a Helm expression the guard cannot evaluate" \
  'sed -i "s|^      branding_title: BeekeepingIT\$|      branding_default_flow_background: \"{{ .Values.global.appOrigin }}/icons/Icon-192.png\"\n      branding_title: BeekeepingIT|" "$BP"'
expect_reject "branding_default_flow_background emptied" \
  'sed -i "s|^      branding_title: BeekeepingIT\$|      branding_default_flow_background: \"\"\n      branding_title: BeekeepingIT|" "$BP"'
expect_reject "branding_default_flow_background with a parent-directory escape" \
  'sed -i "s|^      branding_title: BeekeepingIT\$|      branding_default_flow_background: ../etc/passwd\n      branding_title: BeekeepingIT|" "$BP"'
# Authentik ACCEPTS these two; this deployment must not. An off-origin subresource on the
# credential page is a per-sign-in request logged by whoever serves it (NFR-SEC-1) — the same
# invariant that keeps the mark inlined and a Google Fonts <link> out of the CSS.
expect_reject "branding_default_flow_background on another origin (off-origin fetch on the password page)" \
  'sed -i "s|^      branding_title: BeekeepingIT\$|      branding_default_flow_background: https://app.beekeepingit.local:8443/favicon.png\n      branding_title: BeekeepingIT|" "$BP"'
expect_reject "branding_default_flow_background over plaintext http (the validator's prefix test is literally http:)" \
  'sed -i "s|^      branding_title: BeekeepingIT\$|      branding_default_flow_background: http://example.test/logo.svg\n      branding_title: BeekeepingIT|" "$BP"'

# ...and the three shapes the serializer DOES accept must not be rejected — a guard that says
# no to everything would just move #859's blocker from the cluster to the lint gate.
expect_accept "branding_default_flow_background as a /static path (StaticBackend)" \
  'sed -i "s|^      branding_title: BeekeepingIT\$|      branding_default_flow_background: /static/dist/assets/icons/icon.png\n      branding_title: BeekeepingIT|" "$BP"'
expect_accept "branding_default_flow_background as a relative media name (FileBackend)" \
  'sed -i "s|^      branding_title: BeekeepingIT\$|      branding_default_flow_background: beekeepingit-favicon.png\n      branding_title: BeekeepingIT|" "$BP"'
expect_accept "branding_default_flow_background as an fa:// icon (bundled Font Awesome, no fetch)" \
  'sed -i "s|^      branding_title: BeekeepingIT\$|      branding_default_flow_background: fa://fa-hive\n      branding_title: BeekeepingIT|" "$BP"'
expect_accept "branding_default_flow_background as a themed media name (%(theme)s is folded before the charset check)" \
  'sed -i "s|^      branding_title: BeekeepingIT\$|      branding_default_flow_background: icons/favicon-%(theme)s.png\n      branding_title: BeekeepingIT|" "$BP"'

# --- the tab icon (#859) -----------------------------------------------------------------------
expect_reject "tab icon no longer set (authentik's own icon comes back)" \
  'sed -i "/^      branding_favicon:/d" "$BP"'
expect_reject "tab icon pointed at a file that is not mounted" \
  'sed -i "s|^      branding_favicon: .*|      branding_favicon: beekeepingit-favicon.png|" "$BP"'
expect_reject "tab icon set twice (last wins)" \
  'sed -i "s|^      branding_favicon: .*|&\n&|" "$BP"'
expect_reject "icon ConfigMap renamed (the external release mounts it by name)" \
  'sed -i "s|^  name: beekeepingit-authentik-media\$|  name: beekeepingit-authentik-icons|" "$MC"'
expect_reject "icon ConfigMap key renamed (the brand asks for favicon.png)" \
  'sed -i "s|^  favicon.png: |  icon.png: |" "$MC"'
expect_reject "icon read from a path not in the chart (renders an EMPTY file, no error)" \
  'sed -i "s|files/beekeepingit-mark.png|files/missing-mark.png|" "$MC"'
expect_reject "icon ConfigMap deleted" \
  'rm -f "$MC"'

# --- the dark theme, the logo and the one honey button (#1082) ---------------------------------
expect_reject "theme written as a plain word (authentik reads theme.base)" \
  'sed -i "s/^          theme: { base: dark }\$/          theme: dark/" "$BP"'
expect_reject "logo no longer set (the account page shows authentik's logo)" \
  'sed -i "/^      branding_logo:/d" "$BP"'
expect_reject "logo pointed at a file that is not mounted" \
  'sed -i "s|^      branding_logo: .*|      branding_logo: beekeepingit/brand.svg|" "$BP"'
expect_reject "logo ConfigMap key renamed" \
  'sed -i "s|^  logo.svg: |  brand.svg: |" "$MC"'
expect_reject "logo read from a path not in the chart" \
  'sed -i "s|files/beekeepingit-logo.svg|files/missing-logo.svg|" "$MC"'
expect_reject "chart copy of the logo drifts from the brand's" \
  'printf drift >> "$R/'"${chart_rel}"'/files/beekeepingit-logo.svg"'
expect_reject "the Google button is honey again" \
  'sed -i "/source-item-promoted/d" "$BP"'

# --- the app's ground and faces (#1082) ----------------------------------------------------------
F="${chart_rel}/files/fonts"
expect_reject "the ground is not the app's plum" \
  'sed -i "s/--bkit-ground:#50446D/--bkit-ground:#221D31/" "$BP"'
expect_reject "a chart font differs from what was made of the client's" \
  'printf drift >> "$R/'"$F"'/Archivo-Regular.woff2"'
expect_reject "the client's font changed and the chart's copy was not remade" \
  'printf drift >> "$R/client/fonts/Archivo/Archivo-Regular.ttf"'
expect_reject "a font in the chart that no line of SOURCES.txt accounts for" \
  'cp "$R/'"$F"'/Archivo-Bold.woff2" "$R/'"$F"'/Other.woff2"'
expect_reject "a font licence that is not the client's" \
  'printf drift >> "$R/'"$F"'/OFL-PlayfairDisplay.txt"'
expect_reject "a font no longer inlined" \
  'sed -i "/files\/fonts\/Archivo-Bold.woff2/d" "$BP"'
expect_reject "text hidden while a font loads" \
  'sed -i "s/font-display:swap;//" "$BP"'

# --- and the clean tree must PASS ------------------------------------------------------------------
clean="${work}/clean"
seed_tree "${clean}"
if ! "${guard}" "${clean}" >/dev/null 2>&1; then
  printf '✗ [authentik-brand/test] the UNMUTATED tree is rejected — the guard fails on everything\n' >&2
  "${guard}" "${clean}" >&2 || true
  exit 1
fi

if [ "${survived}" -ne 0 ] || [ "${false_positives}" -ne 0 ]; then
  printf '✗ [authentik-brand/test] %s of %s mutants survived; %s of %s legitimate values rejected\n' \
    "${survived}" "$((killed + survived))" \
    "${false_positives}" "$((accepted + false_positives))" >&2
  exit 1
fi
printf '✓ [authentik-brand/test] %s mutants rejected, %s legitimate values accepted, clean tree accepted\n' \
  "${killed}" "${accepted}"
