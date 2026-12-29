package authn

import (
	"context"
	"net/http"

	"github.com/google/uuid"

	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/problem"
)

// An offline change is made for one organization, and its sender may have been
// moved since (#1124, FR-TEN-2).
const (
	// ExpectedOrganizationHeader names the organization a request was made
	// for. It is only compared, never the tenant's source (ADR-0002).
	ExpectedOrganizationHeader = "X-Expected-Organization"
	// CodeOrganizationMismatch is the problem code of the 409 it can cause.
	CodeOrganizationMismatch = "organization.mismatch"
)

// SetExpectedOrganization names on req the organization resolved for ctx's
// caller, for a service that resolves it again (and may remember another).
func SetExpectedOrganization(ctx context.Context, req *http.Request) {
	if c, ok := FromContext(ctx); ok && c.OrganizationID != "" {
		req.Header.Set(ExpectedOrganizationHeader, c.OrganizationID)
	}
}

// isExpected reports whether the header values name orgID. A malformed or
// repeated value never does.
func isExpected(values []string, orgID string) bool {
	if len(values) != 1 {
		return false
	}
	want, err := uuid.Parse(values[0])
	if err != nil {
		return false
	}
	got, err := uuid.Parse(orgID)
	return err == nil && got == want
}

// organizationMismatch is one answer for every value, naming no organization.
func organizationMismatch() problem.Problem {
	return problem.Problem{
		Title:  "Conflict",
		Status: http.StatusConflict,
		Detail: "the request was made for another organization",
		Code:   CodeOrganizationMismatch,
	}
}
