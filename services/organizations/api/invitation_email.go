// Package api (this file) -- the invitation email itself: what it says, in
// which language, and how user-supplied text gets into it safely (#641,
// FR-ONB-3, FR-TEN-2, D-3).
//
// WHY THIS LIVES HERE AND NOT IN THE IdP. Authentik already sends mail
// (ADR-0019: verification/enrollment links, `AUTHENTIK_EMAIL__*` into the
// config Secret, the in-cluster Mailpit sink for dev/CI). It was still the
// wrong home for this one: an invitation is an ORGANIZATIONS-domain event --
// it names an organization and an inviter this service owns and the IdP has
// never heard of, it fires on an app API call rather than inside a flow, and
// its per-invitation delivery outcome has to land in a column this service
// reads back to the admin. Putting it in Authentik would have meant custom
// template volume mounts on the external gitops HelmRelease (ADR-0019 §5
// records that cost) plus a way to report a send result back across the
// boundary. The relay is shared infrastructure; the message is ours.
//
// LANGUAGE (FR-ONB-3 AC 3, NFR-I18N-1). The recipient's own profile locale
// wins when identity knows the address; otherwise the organization's locale
// (organizations.organizations.locale, migration 00008). Both narrow to the
// two locales the app ships, en-GB and pt-PT, and anything else normalizes to
// en-GB rather than failing a send over a language tag.
//
// UNTRUSTED INPUT. The organization name and the inviter's display name are
// free text a user typed; the invited address is free text an admin typed.
// They reach three different sinks with three different rules:
//   - the Subject header -- control characters and line breaks collapsed to
//     spaces and the whole thing length-capped here, with services/shared/mail
//     REJECTING any leftover CR/LF as a header injection (defense in depth:
//     sanitize where a weird-but-legitimate org name should still send, reject
//     at the boundary where it must never get through);
//   - the HTML part -- html/template's contextual auto-escaping;
//   - the text part -- no escaping needed (a body cannot inject a header once
//     the mailer encodes it), only the same scrub so a name cannot forge extra
//     lines of message text.
//
// A name may be written right to left (#971). Nothing adds a direction mark:
// each name ends a line that starts with our own words, the HTML also isolates
// it, and the scrub removes the marks a typed name carries.
//
// The link is built from server configuration alone (APP_BASE_URL + a fixed
// path), never from anything in the request, so there is no open-redirect or
// attacker-chosen-target surface: see signUpURL.
package api

import (
	"bytes"
	_ "embed" // the HTML frame
	"fmt"
	htmltemplate "html/template"
	"strings"
	texttemplate "text/template"
	"unicode"

	"github.com/TiagoJVO/beekeepingit/services/shared/mail"
)

// Locales this service renders email in -- the app's two shipped languages
// (NFR-I18N-1). Same domain as identity.users.locale and
// organizations.organizations.locale, so a value read from either column is
// always renderable.
const (
	localeEN = "en-GB"
	localePT = "pt-PT"
)

// maxSubjectNameRunes caps how much of a user-typed organization name is
// allowed into the Subject header. Long headers get folded or truncated
// unpredictably by receiving MTAs, and an unbounded name in a header is a
// gratuitous denial-of-service knob on a path an admin can trigger; the
// organization-name column itself is far longer than any subject line should be.
const maxSubjectNameRunes = 80

// invitationEmailData is everything the templates below interpolate. Every
// string field except SignUpURL and AppOrigin originates from user input -- see the package
// comment for how each sink handles that.
type invitationEmailData struct {
	OrganizationName string
	// InviterName is the inviting admin's display name, or "" when identity
	// has no name for them (an incomplete profile). The templates fall back
	// to an impersonal phrasing rather than rendering an empty name.
	InviterName  string
	InviteeEmail string
	SignUpURL    string
	// AppOrigin is where the logo is fetched from: the app's configured base URL.
	AppOrigin string
}

// normalizeLocale maps a stored or resolved locale onto one this service can
// actually render, defaulting to en-GB. Accepts the loose forms a locale can
// arrive in (`pt`, `pt_PT`, `PT-pt`) because the fallback chain crosses a
// service boundary (identity's profile locale) and a language tag is never
// worth failing a send over.
func normalizeLocale(locale string) string {
	l := strings.ToLower(strings.ReplaceAll(strings.TrimSpace(locale), "_", "-"))
	if l == "pt" || strings.HasPrefix(l, "pt-") {
		return localePT
	}
	return localeEN
}

// sanitizeHeaderText scrubs user-typed text destined for a header or a plain
// text body: direction marks are dropped, every Unicode control character (CR
// and LF included) becomes a space, runs of whitespace collapse to one, and the
// result is trimmed. This
// is the SANITIZING half of the two-layer defense described in the package
// comment -- services/shared/mail still rejects a CR/LF that reaches it, so a
// bug here fails the send rather than injecting a header.
func sanitizeHeaderText(s string) string {
	var b strings.Builder
	b.Grow(len(s))
	for _, r := range s {
		if unicode.Is(unicode.Bidi_Control, r) {
			continue
		}
		if unicode.IsControl(r) {
			b.WriteRune(' ')
			continue
		}
		b.WriteRune(r)
	}
	return strings.Join(strings.Fields(b.String()), " ")
}

// truncateRunes shortens s to at most n runes, appending an ellipsis when it
// actually had to cut. Rune-based, not byte-based, so a Portuguese name is
// never sliced through the middle of a multi-byte character.
func truncateRunes(s string, n int) string {
	runes := []rune(s)
	if len(runes) <= n {
		return s
	}
	return strings.TrimSpace(string(runes[:n])) + "…"
}

// signUpURL builds the link the invitation points at: the app's own sign-in /
// sign-up entry (client/lib/routing/app_router.dart's `/login`, which is where
// the IdP enrollment link is surfaced -- auth.md §8.11).
//
// SECURITY: composed from the service's own APP_BASE_URL configuration plus a
// constant path, with NOTHING from the request or the database in it. There is
// deliberately no token, no invitation id and no email in the URL:
//
//   - acceptance is still the accept-on-login step (auth.md §8.7) -- the
//     invitation is claimed by the JWT's VERIFIED email claim, so a link that
//     leaked (forwarded mail, a proxy log, a shared inbox) grants nothing on
//     its own. Adding a bearer-style accept token would have created exactly
//     the credential-in-a-URL this design does not need;
//   - with no caller-controlled component there is no open-redirect or
//     attacker-chosen-target surface to allow-list against. The one URL this
//     service can ever emit is the one its operator configured.
func signUpURL(appBaseURL string) string {
	return strings.TrimSuffix(appBaseURL, "/") + "/login"
}

// invitationEmail renders the invitation message for locale. Returns a
// mail.Message ready to send: subject sanitized and capped, a text/plain part
// and an HTML part.
func invitationEmail(locale string, d invitationEmailData) (mail.Message, error) {
	lang := normalizeLocale(locale)
	t := invitationTexts[lang]

	orgName := truncateRunes(sanitizeHeaderText(d.OrganizationName), maxSubjectNameRunes)
	inviterName := truncateRunes(sanitizeHeaderText(d.InviterName), maxSubjectNameRunes)

	view := struct {
		Lang             string
		Title            string
		OrganizationName string
		InviterName      string
		InviteeEmail     string
		SignUpURL        string
		AppOrigin        string
		HasInviter       bool
	}{
		Lang:             lang,
		Title:            t.title,
		OrganizationName: orgName,
		InviterName:      inviterName,
		InviteeEmail:     d.InviteeEmail,
		SignUpURL:        d.SignUpURL,
		AppOrigin:        d.AppOrigin,
		HasInviter:       inviterName != "",
	}

	subject, err := renderText(t.subject, view)
	if err != nil {
		return mail.Message{}, fmt.Errorf("render invitation subject: %w", err)
	}
	text, err := renderText(t.text, view)
	if err != nil {
		return mail.Message{}, fmt.Errorf("render invitation text body: %w", err)
	}
	html, err := renderHTML(t.html, view)
	if err != nil {
		return mail.Message{}, fmt.Errorf("render invitation html body: %w", err)
	}

	return mail.Message{
		To:       d.InviteeEmail,
		Subject:  sanitizeHeaderText(subject),
		TextBody: text,
		HTMLBody: html,
	}, nil
}

func renderText(tpl string, view any) (string, error) {
	t, err := texttemplate.New("m").Parse(tpl)
	if err != nil {
		return "", fmt.Errorf("parse template: %w", err)
	}
	var buf bytes.Buffer
	if err := t.Execute(&buf, view); err != nil {
		return "", fmt.Errorf("execute template: %w", err)
	}
	return buf.String(), nil
}

// emailFrame is the shell of the HTML part: the same as the sign-in server's
// files/email/beekeepingit_frame.html, which check-authentik-brand-posture.sh
// compares it with.
//
//go:embed email_frame.html
var emailFrame string

var frameTemplate = htmltemplate.Must(htmltemplate.New("frame").Parse(emailFrame))

// renderHTML puts the content of one language into the frame. It uses
// html/template (never text/template) so the user-typed organization and
// inviter names are contextually auto-escaped -- an org literally named
// `<script>alert(1)</script>` renders as text in the mail client, not as markup.
func renderHTML(content string, view any) (string, error) {
	t, err := frameTemplate.Clone()
	if err != nil {
		return "", fmt.Errorf("copy frame: %w", err)
	}
	if _, err := t.Parse(content); err != nil {
		return "", fmt.Errorf("parse template: %w", err)
	}
	var buf bytes.Buffer
	if err := t.Execute(&buf, view); err != nil {
		return "", fmt.Errorf("execute template: %w", err)
	}
	return buf.String(), nil
}

type invitationText struct {
	title   string
	subject string
	text    string
	html    string // defines the frame's "content" and "small"
}

// invitationHTML is the layout both languages fill. The arguments are, in order:
// heading, organization label, inviter label, how to accept, button, address
// label, what happens then, if unexpected, and the line under the card.
func invitationHTML(w ...any) string {
	return fmt.Sprintf(`{{define "content"}}
<h1 style="margin:0 0 16px 0;font-family:'Playfair Display',Georgia,'Times New Roman',serif;font-size:24px;line-height:32px;font-weight:700;">%s</h1>
<p style="margin:0;overflow-wrap:break-word;">%s <strong><span dir="auto">{{.OrganizationName}}</span></strong></p>
{{if .HasInviter}}<p style="margin:0;overflow-wrap:break-word;">%s <strong><span dir="auto">{{.InviterName}}</span></strong></p>
{{end}}<p style="margin:16px 0 24px 0;">%s</p>
<table role="presentation" align="center" cellpadding="0" cellspacing="0" border="0" style="margin:0 auto;">
<tr><td bgcolor="#FCAE1A" style="border-radius:10px;mso-padding-alt:14px 28px;"><a href="{{.SignUpURL}}" rel="noopener noreferrer" target="_blank" style="display:inline-block;padding:14px 28px;color:#3A2E14;font-size:16px;font-weight:600;text-decoration:none;border-radius:10px;">%s</a></td></tr>
</table>
<p style="margin:24px 0 0 0;overflow-wrap:break-word;">%s <strong>{{.InviteeEmail}}</strong></p>
<p style="margin:0;">%s</p>
<p style="margin:16px 0 0 0;">%s</p>
{{end}}{{define "small"}}%s <span style="word-break:break-all;">{{.SignUpURL}}</span>{{end}}`, w...)
}

// invitationTexts holds the EN/PT catalogs. They are Go templates rather than
// gen-l10n ARB entries on purpose: ARB is the Flutter client's catalog, and
// this message is composed server-side, in a service that has no Flutter
// runtime. Keeping the two languages side by side here is what makes it obvious
// when one language is edited and the other is not.
//
// Deliberate content choices, both of them #641 acceptance criteria:
//   - the message names the ORGANIZATION and the INVITER (AC 2), and points at
//     the sign-up flow. The subject names no person: the relay keeps subjects
//     (#417, NFR-CMP-1);
//   - it says "sign in or create an account" and never anything conditional on
//     whether the address already has one. The wording is byte-identical for a
//     known and an unknown address, so the mail cannot be used to probe whether
//     someone has a BeekeepingIT account (account-enumeration, #641 security
//     review).
//
// Portuguese guesses nobody's gender (#1085).
var invitationTexts = map[string]invitationText{
	localeEN: {
		title:   "Invitation to BeekeepingIT",
		subject: `Invitation to join {{.OrganizationName}}`,
		text: `Invitation to BeekeepingIT

Organisation: {{.OrganizationName}}
{{if .HasInviter}}Invited by: {{.InviterName}}
{{end}}
To accept, open BeekeepingIT and sign in, or create an account if you do not have one yet.

{{.SignUpURL}}

Use this email address: {{.InviteeEmail}}
If you do not belong to an organisation yet, you join this one when you sign in with that address. If you already belong to one, nothing changes until you accept: open Account settings in BeekeepingIT to see the invitation.

If you were not expecting this invitation, you can ignore this message.

BeekeepingIT
`,
		html: invitationHTML(
			"Invitation to BeekeepingIT",
			"Organisation:",
			"Invited by:",
			"To accept, open BeekeepingIT and sign in, or create an account if you do not have one yet.",
			"Open BeekeepingIT",
			"Use this email address:",
			"If you do not belong to an organisation yet, you join this one when you sign in with that address. If you already belong to one, nothing changes until you accept: open Account settings in BeekeepingIT to see the invitation.",
			"If you were not expecting this invitation, you can ignore this message.",
			"If the button does not work, copy this link into your browser:",
		),
	},
	localePT: {
		title:   "Convite para o BeekeepingIT",
		subject: `Convite para a organização {{.OrganizationName}}`,
		text: `Convite para o BeekeepingIT

Organização: {{.OrganizationName}}
{{if .HasInviter}}Convite enviado por: {{.InviterName}}
{{end}}
Para aceitar, abra o BeekeepingIT e inicie sessão, ou crie uma conta, caso ainda não tenha.

{{.SignUpURL}}

Utilize este endereço de email: {{.InviteeEmail}}
Se ainda não pertence a nenhuma organização, passa a fazer parte desta quando iniciar sessão com esse endereço. Se já pertence a uma, nada muda enquanto não aceitar: abra as Definições da conta no BeekeepingIT para ver o convite.

Se não estava à espera deste convite, pode ignorar esta mensagem.

BeekeepingIT
`,
		html: invitationHTML(
			"Convite para o BeekeepingIT",
			"Organização:",
			"Convite enviado por:",
			"Para aceitar, abra o BeekeepingIT e inicie sessão, ou crie uma conta, caso ainda não tenha.",
			"Abrir o BeekeepingIT",
			"Utilize este endereço de email:",
			"Se ainda não pertence a nenhuma organização, passa a fazer parte desta quando iniciar sessão com esse endereço. Se já pertence a uma, nada muda enquanto não aceitar: abra as Definições da conta no BeekeepingIT para ver o convite.",
			"Se não estava à espera deste convite, pode ignorar esta mensagem.",
			"Se o botão não funcionar, copie esta ligação para o navegador:",
		),
	},
}
