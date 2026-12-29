package api

import (
	"os"
	"testing"

	"gopkg.in/yaml.v3"
)

// The description states the text limits the server enforces (#1041, D-12).
func TestSpecStatesTheServersTextLimits(t *testing.T) {
	data, err := os.ReadFile("../../../contracts/openapi/organizations.openapi.yaml")
	if err != nil {
		t.Fatalf("read spec: %v", err)
	}
	var spec any
	if err := yaml.Unmarshal(data, &spec); err != nil {
		t.Fatalf("parse spec: %v", err)
	}

	for _, tc := range []struct {
		schema, property string
		want             int
	}{
		{"Organization", "name", maxOrgNameLength},
		{"Organization", "address", maxOrgAddressLength},
		{"Organization", "registration_number", maxRegistrationNumberLength},
		{"OrganizationCreate", "name", maxOrgNameLength},
		{"OrganizationCreate", "address", maxOrgAddressLength},
		{"OrganizationUpdate", "name", maxOrgNameLength},
		{"OrganizationUpdate", "address", maxOrgAddressLength},
		{"OrganizationUpdate", "registration_number", maxRegistrationNumberLength},
		{"Invitation", "email", maxEmailLength},
		{"InvitationCreate", "email", maxEmailLength},
	} {
		schema := specNode(spec, "components", "schemas", tc.schema)
		// Response schemas put their properties in the second allOf branch.
		if branches, ok := specNode(schema, "allOf").([]any); ok {
			schema = branches[len(branches)-1]
		}
		if got := specNode(schema, "properties", tc.property, "maxLength"); got != tc.want {
			t.Errorf("%s.%s maxLength = %v, want %d", tc.schema, tc.property, got, tc.want)
		}
	}

	params, _ := specNode(spec, "paths", "/organizations/platform/memberships", "get", "parameters").([]any)
	var got any
	for _, p := range params {
		if specNode(p, "name") == "email" {
			got = specNode(p, "schema", "maxLength")
		}
	}
	if got != maxEmailLength {
		t.Errorf("platform lookup email maxLength = %v, want %d", got, maxEmailLength)
	}
}

// specNode walks a parsed document; nil if a key is missing.
func specNode(node any, keys ...string) any {
	for _, k := range keys {
		m, _ := node.(map[string]any)
		node = m[k]
	}
	return node
}
