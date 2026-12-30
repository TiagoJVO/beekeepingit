// Unit tests for the invitation email's CONTENT and its handling of
// user-supplied text (#641, FR-ONB-3 AC 2/AC 3). These are deliberately
// package-level tests with no database and no SMTP server: the rest of this
// service's suite runs against a containerized Postgres (main_test.go), which
// cannot run on a machine without Docker, and the rules this file pins --
// which language, what the message says, what happens to a hostile
// organization name -- are exactly the ones worth being able to run anywhere.
package api

import (
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/TiagoJVO/beekeepingit/services/shared/mail"
)

func TestNormalizeLocale(t *testing.T) {
	cases := map[string]string{
		"pt-PT": localePT,
		"pt_PT": localePT,
		"PT-pt": localePT,
		"pt":    localePT,
		"en-GB": localeEN,
		"en":    localeEN,
		"":      localeEN,
		// A locale this service does not ship must degrade to English rather
		// than fail the send (FR-ONB-3 AC 3 names EN and PT only).
		"fr-FR":     localeEN,
		"  pt-PT  ": localePT,
	}
	for in, want := range cases {
		if got := normalizeLocale(in); got != want {
			t.Errorf("normalizeLocale(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestInvitationEmail_NamesOrganizationInviterAndLinksToSignUp(t *testing.T) {
	msg, err := invitationEmail("en-GB", invitationEmailData{
		OrganizationName: "Dev Apiary Co.",
		InviterName:      "Ana Admin",
		InviteeEmail:     "invitee@example.com",
		SignUpURL:        "https://app.beekeepingit.local:8443/login",
	})
	if err != nil {
		t.Fatalf("invitationEmail: %v", err)
	}

	if msg.To != "invitee@example.com" {
		t.Errorf("To = %q, want the invited address", msg.To)
	}
	// AC 2: the email identifies the organization and the inviter, and links
	// to the sign-up flow. Assert it in every part a recipient can read.
	for _, part := range []struct{ name, body string }{
		{"subject", msg.Subject},
		{"text", msg.TextBody},
		{"html", msg.HTMLBody},
	} {
		if !strings.Contains(part.body, "Dev Apiary Co.") {
			t.Errorf("%s does not name the organization: %q", part.name, part.body)
		}
	}
	// D-34: the English copy is British.
	for _, part := range []struct{ name, body string }{
		{"text", msg.TextBody},
		{"html", msg.HTMLBody},
	} {
		if !strings.Contains(part.body, "organisation") || strings.Contains(part.body, "organization") {
			t.Errorf("%s does not use the British spelling: %q", part.name, part.body)
		}
	}
	for _, part := range []struct{ name, body string }{
		{"text", msg.TextBody},
		{"html", msg.HTMLBody},
	} {
		if !strings.Contains(part.body, "Ana Admin") {
			t.Errorf("%s does not name the inviter: %q", part.name, part.body)
		}
	}
	for _, part := range []struct{ name, body string }{
		{"text", msg.TextBody},
		{"html", msg.HTMLBody},
	} {
		if !strings.Contains(part.body, "https://app.beekeepingit.local:8443/login") {
			t.Errorf("%s does not link to the sign-up flow: %q", part.name, part.body)
		}
		// The invitee must be told WHICH address to use -- accept-on-login
		// matches the verified email claim (auth.md §8.7), so signing up with
		// a different address silently fails to join.
		if !strings.Contains(part.body, "invitee@example.com") {
			t.Errorf("%s does not state the address to sign up with: %q", part.name, part.body)
		}
	}
}

func TestInvitationEmail_PortugueseWhenLocaleIsPT(t *testing.T) {
	pt, err := invitationEmail("pt-PT", invitationEmailData{
		OrganizationName: "Apiário São João",
		InviterName:      "Ana",
		InviteeEmail:     "convidado@example.com",
		SignUpURL:        "https://app.example/login",
	})
	if err != nil {
		t.Fatalf("invitationEmail(pt): %v", err)
	}
	en, err := invitationEmail("en-GB", invitationEmailData{
		OrganizationName: "Apiário São João",
		InviterName:      "Ana",
		InviteeEmail:     "convidado@example.com",
		SignUpURL:        "https://app.example/login",
	})
	if err != nil {
		t.Fatalf("invitationEmail(en): %v", err)
	}

	if pt.Subject == en.Subject || pt.TextBody == en.TextBody {
		t.Fatalf("pt-PT rendered identically to en-GB — the catalog is not being selected")
	}
	if !strings.Contains(pt.TextBody, "organização") || !strings.Contains(pt.TextBody, "iniciar sessão") {
		t.Errorf("pt body does not read as Portuguese: %q", pt.TextBody)
	}
	if !strings.Contains(en.TextBody, "sign in") {
		t.Errorf("en body does not read as English: %q", en.TextBody)
	}
	// Both catalogs must interpolate every field -- a template typo in one
	// language is otherwise invisible until a Portuguese user is invited.
	for _, body := range []string{pt.Subject, pt.TextBody, pt.HTMLBody} {
		if !strings.Contains(body, "Apiário São João") {
			t.Errorf("pt part does not name the organization: %q", body)
		}
	}
}

// A missing inviter name (identity has no display name for the admin) must
// not render an empty gap or the word "undefined" -- the message falls back to
// an impersonal phrasing that still names the organization.
func TestInvitationEmail_NoInviterName_FallsBackWithoutAGap(t *testing.T) {
	for _, locale := range []string{"en-GB", "pt-PT"} {
		msg, err := invitationEmail(locale, invitationEmailData{
			OrganizationName: "Dev Apiary Co.",
			InviteeEmail:     "invitee@example.com",
			SignUpURL:        "https://app.example/login",
		})
		if err != nil {
			t.Fatalf("invitationEmail(%s): %v", locale, err)
		}
		if strings.Contains(msg.Subject, "  ") || strings.HasPrefix(msg.Subject, " ") {
			t.Errorf("%s subject has a gap where the inviter name would be: %q", locale, msg.Subject)
		}
		if !strings.Contains(msg.Subject, "Dev Apiary Co.") {
			t.Errorf("%s subject lost the organization name: %q", locale, msg.Subject)
		}
		if strings.Contains(msg.TextBody, "<no value>") || strings.Contains(msg.HTMLBody, "<no value>") {
			t.Errorf("%s body rendered a template zero value: %q", locale, msg.TextBody)
		}
	}
}

// SECURITY (#641 review): the organization and inviter names are free text a
// user typed. A name carrying CR/LF must never produce extra header lines --
// here they are collapsed to spaces before the subject is built, and
// services/shared/mail rejects any that survive.
func TestInvitationEmail_HeaderInjectionInNamesIsNeutralized(t *testing.T) {
	msg, err := invitationEmail("en-GB", invitationEmailData{
		OrganizationName: "Evil Co\r\nBcc: attacker@evil.test",
		InviterName:      "Mallory\nX-Injected: yes",
		InviteeEmail:     "invitee@example.com",
		SignUpURL:        "https://app.example/login",
	})
	if err != nil {
		t.Fatalf("invitationEmail: %v", err)
	}
	if strings.ContainsAny(msg.Subject, "\r\n") {
		t.Fatalf("subject still contains a line break: %q", msg.Subject)
	}
	if strings.Contains(msg.Subject, "Bcc:") && strings.ContainsAny(msg.Subject, "\r\n") {
		t.Fatalf("subject could inject a Bcc header: %q", msg.Subject)
	}
}

// SECURITY: an organization name containing markup must render as TEXT in the
// HTML part, never as live markup (html/template contextual escaping).
func TestInvitationEmail_HTMLPartEscapesUserSuppliedNames(t *testing.T) {
	msg, err := invitationEmail("en-GB", invitationEmailData{
		OrganizationName: `<script>alert(1)</script>`,
		InviterName:      `<img src=x onerror=alert(2)>`,
		InviteeEmail:     "invitee@example.com",
		SignUpURL:        "https://app.example/login",
	})
	if err != nil {
		t.Fatalf("invitationEmail: %v", err)
	}
	// The escaped text legitimately still CONTAINS the substring "onerror=";
	// what must not survive is a real tag, i.e. an unescaped `<`.
	if strings.Contains(msg.HTMLBody, "<script>") || strings.Contains(msg.HTMLBody, "<img src=x") {
		t.Fatalf("html body contains unescaped user markup: %q", msg.HTMLBody)
	}
	if !strings.Contains(msg.HTMLBody, "&lt;script&gt;") {
		t.Errorf("html body did not escape the organization name: %q", msg.HTMLBody)
	}
	if !strings.Contains(msg.HTMLBody, "&lt;img") {
		t.Errorf("html body did not escape the inviter name: %q", msg.HTMLBody)
	}
}

// A pathologically long organization name must not produce an unbounded
// Subject header (a knob any admin could turn).
func TestInvitationEmail_LongOrganizationNameIsCapped(t *testing.T) {
	msg, err := invitationEmail("en-GB", invitationEmailData{
		OrganizationName: strings.Repeat("á", 500),
		InviterName:      "Ana",
		InviteeEmail:     "invitee@example.com",
		SignUpURL:        "https://app.example/login",
	})
	if err != nil {
		t.Fatalf("invitationEmail: %v", err)
	}
	if n := len([]rune(msg.Subject)); n > maxSubjectNameRunes+80 {
		t.Fatalf("subject is %d runes, want it capped near %d", n, maxSubjectNameRunes)
	}
	// Truncation must not slice a multi-byte rune in half.
	if !strings.HasSuffix(msg.Subject, "á…") {
		t.Errorf("subject = %q, want it to end with the cut name", msg.Subject)
	}
}

// AC: the message must not disclose whether the invited address already has an
// account -- the rendered bytes are identical either way, because nothing in
// the render depends on that fact. Pinned as a test so a future "welcome
// back"/"create your account" split cannot be added without failing here.
func TestInvitationEmail_SaysNothingAboutWhetherTheAddressHasAnAccount(t *testing.T) {
	msg, err := invitationEmail("en-GB", invitationEmailData{
		OrganizationName: "Dev Apiary Co.",
		InviterName:      "Ana",
		InviteeEmail:     "invitee@example.com",
		SignUpURL:        "https://app.example/login",
	})
	if err != nil {
		t.Fatalf("invitationEmail: %v", err)
	}
	for _, leak := range []string{
		"existing account", "already have an account", "your account",
		"no account", "new account for you",
	} {
		if strings.Contains(strings.ToLower(msg.TextBody), leak) {
			t.Errorf("text body leaks account existence via %q: %q", leak, msg.TextBody)
		}
	}
}

func TestSignUpURL_BuiltFromConfiguredBaseOnly(t *testing.T) {
	cases := map[string]string{
		"https://app.example":       "https://app.example/login",
		"https://app.example/":      "https://app.example/login",
		"https://app.example:8443/": "https://app.example:8443/login",
	}
	for base, want := range cases {
		if got := signUpURL(base); got != want {
			t.Errorf("signUpURL(%q) = %q, want %q", base, got, want)
		}
	}
}

// The relay keeps subjects for as long as the sending domain is active, so a subject names no
// person (#417, NFR-CMP-1). The body still names the inviter (#641).
func TestInvitationEmail_SubjectDoesNotNameTheInviter(t *testing.T) {
	for _, locale := range []string{localeEN, localePT} {
		msg, err := invitationEmail(locale, invitationEmailData{
			OrganizationName: "Dev Apiary Co.",
			InviterName:      "Ana Admin",
			InviteeEmail:     "invitee@example.com",
			SignUpURL:        "https://app.test/login",
		})
		if err != nil {
			t.Fatalf("%s: %v", locale, err)
		}
		if strings.Contains(msg.Subject, "Ana") {
			t.Errorf("%s subject names the inviter: %q", locale, msg.Subject)
		}
		if !strings.Contains(msg.Subject, "Dev Apiary Co.") {
			t.Errorf("%s subject does not name the organization: %q", locale, msg.Subject)
		}
		if !strings.Contains(msg.TextBody, "Ana Admin") {
			t.Errorf("%s body does not name the inviter: %q", locale, msg.TextBody)
		}
	}
}

func sampleData() invitationEmailData {
	return invitationEmailData{
		OrganizationName: "Dev Apiary Co.",
		InviterName:      "Ana Admin",
		InviteeEmail:     "invitee@example.com",
		SignUpURL:        "https://app.example/login",
		AppOrigin:        "https://app.example",
	}
}

func render(t *testing.T, locale string, d invitationEmailData) mail.Message {
	t.Helper()
	msg, err := invitationEmail(locale, d)
	if err != nil {
		t.Fatalf("invitationEmail(%s): %v", locale, err)
	}
	return msg
}

func parts(msg mail.Message) map[string]string {
	return map[string]string{"subject": msg.Subject, "text": msg.TextBody, "html": msg.HTMLBody}
}

// Portuguese does not guess the reader's or the inviter's gender.
func TestInvitationEmail_PortugueseIsGenderNeutral(t *testing.T) {
	for _, inviter := range []string{"Ana", ""} {
		d := sampleData()
		d.InviterName = inviter
		for name, body := range parts(render(t, localePT, d)) {
			for _, gendered := range []string{"Foi convidado", "convidou-o", "Convidado por"} {
				if strings.Contains(body, gendered) {
					t.Errorf("%s says %q: %q", name, gendered, body)
				}
			}
		}
	}
}

const directionMarks = "\u202a\u202b\u202c\u202d\u202e\u2066\u2067\u2068\u2069\u200e\u200f\u061c"

// A right-to-left name does not reorder the line around it: every line with a name starts with
// our own Latin words and ends with the name, and the HTML isolates the name.
func TestInvitationEmail_RightToLeftNamesKeepTheLineOrder(t *testing.T) {
	const inviter, org = "דנה כהן", "مناحل الوادي"
	for locale, words := range map[string]struct{ subject, org, inviter string }{
		localeEN: {"Invitation to join ", "Organisation: ", "Invited by: "},
		localePT: {"Convite para a organização ", "Organização: ", "Convite enviado por: "},
	} {
		d := sampleData()
		d.InviterName, d.OrganizationName = inviter, org
		msg := render(t, locale, d)
		if msg.Subject != words.subject+org {
			t.Errorf("%s subject = %q", locale, msg.Subject)
		}
		lines := strings.Split(msg.TextBody, "\n")
		for _, want := range []string{words.org + org, words.inviter + inviter} {
			if !slices.Contains(lines, want) {
				t.Errorf("%s text has no line %q: %q", locale, want, msg.TextBody)
			}
		}
		for _, name := range []string{org, inviter} {
			isolated := `<span dir="auto">` + name + `</span>`
			if !strings.Contains(msg.HTMLBody, isolated) {
				t.Errorf("%s html does not isolate %q", locale, name)
			}
		}
		for name, body := range parts(msg) {
			if strings.ContainsAny(body, directionMarks) {
				t.Errorf("%s %s adds a direction mark", locale, name)
			}
		}
	}
}

// A direction override typed into a name could reorder the subject.
func TestInvitationEmail_DirectionMarksAreRemovedFromNames(t *testing.T) {
	for _, mark := range directionMarks {
		d := sampleData()
		d.OrganizationName = "Dev " + string(mark) + "Apiary"
		d.InviterName = "An" + string(mark) + "a"
		msg := render(t, localeEN, d)
		for name, body := range parts(msg) {
			if strings.ContainsRune(body, mark) {
				t.Errorf("%s keeps U+%04X: %q", name, mark, body)
			}
		}
		if !strings.Contains(msg.TextBody, "Organisation: Dev Apiary\n") || !strings.Contains(msg.TextBody, "Invited by: Ana\n") {
			t.Errorf("U+%04X: the names changed: %q", mark, msg.TextBody)
		}
	}
}

func TestInvitationEmail_HTMLUsesTheBrandFrame(t *testing.T) {
	for locale, lang := range map[string]string{localeEN: "en-GB", localePT: "pt-PT"} {
		title := map[string]string{localeEN: "Invitation to BeekeepingIT", localePT: "Convite para o BeekeepingIT"}[locale]
		html := render(t, locale, sampleData()).HTMLBody
		for _, want := range []string{
			`<html lang="` + lang + `" dir="ltr">`,
			`<div lang="` + lang + `" dir="ltr">`,
			"<title>" + title + "</title>",
			`<meta name="color-scheme" content="light dark">`,
			`<meta name="supported-color-schemes" content="light dark">`,
			"@media (prefers-color-scheme: dark)",
			`<img src="https://app.example/brand/email-logo.png" alt="BeekeepingIT by Melargil"`,
			`referrerpolicy="no-referrer"`,
			`<td bgcolor="#FCAE1A"`,
			`<a href="https://app.example/login"`,
		} {
			if !strings.Contains(html, want) {
				t.Errorf("%s html lacks %q", locale, want)
			}
		}
		if n := strings.Count(html, "<img "); n != 1 {
			t.Errorf("%s html has %d images, want the logo only", locale, n)
		}
	}
}

func TestInvitationEmail_TextPartStandsAlone(t *testing.T) {
	for _, locale := range []string{localeEN, localePT} {
		text := render(t, locale, sampleData()).TextBody
		for _, want := range []string{"Dev Apiary Co.", "invitee@example.com", "\nhttps://app.example/login\n"} {
			if !strings.Contains(text, want) {
				t.Errorf("%s text lacks %q: %q", locale, want, text)
			}
		}
		if strings.ContainsAny(text, "<>{}") || !strings.HasSuffix(text, "\nBeekeepingIT\n") {
			t.Errorf("%s text holds markup or is not signed: %q", locale, text)
		}
	}
}

// EMAIL_SAMPLES_DIR=<dir> writes the mails, to look at them.
func TestInvitationEmail_Samples(t *testing.T) {
	dir := os.Getenv("EMAIL_SAMPLES_DIR")
	if dir == "" {
		t.Skip("EMAIL_SAMPLES_DIR is not set")
	}
	rtl := sampleData()
	rtl.InviterName, rtl.OrganizationName = "דנה כהן", "مناحل الوادي"
	for name, sample := range map[string]struct {
		locale string
		data   invitationEmailData
	}{
		"invitation-en":  {localeEN, sampleData()},
		"invitation-pt":  {localePT, sampleData()},
		"invitation-rtl": {localePT, rtl},
	} {
		msg := render(t, sample.locale, sample.data)
		for ext, body := range map[string]string{".html": msg.HTMLBody, ".txt": msg.Subject + "\n\n" + msg.TextBody} {
			if err := os.WriteFile(filepath.Join(dir, name+ext), []byte(body), 0o600); err != nil {
				t.Fatalf("write sample: %v", err)
			}
		}
	}
}

// A person who already belongs to an organisation is not moved at sign-in (#506, D-3): the
// message must not promise it, and says where the invitation is.
func TestInvitationEmail_TellsMembersToAcceptFromAccount(t *testing.T) {
	for locale, want := range map[string]struct {
		say    []string
		unsaid []string
	}{
		localeEN: {
			say: []string{
				"If you do not belong to an organisation yet, you join this one when you sign in with that address.",
				"If you already belong to one, nothing changes until you accept: open Account settings in BeekeepingIT to see the invitation.",
			},
			unsaid: []string{"nothing else to do", "Nothing happens until you sign in"},
		},
		localePT: {
			say: []string{
				"Se ainda não pertence a nenhuma organização, passa a fazer parte desta quando iniciar sessão com esse endereço.",
				"Se já pertence a uma, nada muda enquanto não aceitar: abra as Definições da conta no BeekeepingIT para ver o convite.",
			},
			unsaid: []string{"Não há mais nada a fazer", "Nada acontece enquanto não iniciar sessão"},
		},
	} {
		msg := render(t, locale, sampleData())
		for name, body := range map[string]string{"text": msg.TextBody, "html": msg.HTMLBody} {
			for _, say := range want.say {
				if !strings.Contains(body, say) {
					t.Errorf("%s %s does not say %q: %q", locale, name, say, body)
				}
			}
			for _, unsaid := range want.unsaid {
				if strings.Contains(body, unsaid) {
					t.Errorf("%s %s still says %q", locale, name, unsaid)
				}
			}
		}
	}
}
