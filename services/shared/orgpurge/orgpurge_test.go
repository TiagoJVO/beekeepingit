package orgpurge_test

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/google/uuid"

	"github.com/TiagoJVO/beekeepingit/services/shared/orgpurge"
)

// The list is data from another container: anything but a few plain UUIDs is
// refused whole (#506).
func TestReadOrders(t *testing.T) {
	read := func(content string) ([]uuid.UUID, error) {
		path := filepath.Join(t.TempDir(), "orders")
		if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
			t.Fatal(err)
		}
		return orgpurge.ReadOrders(path)
	}
	id := uuid.NewString()
	for name, content := range map[string]string{
		"not a UUID": id + "\nall\n",
		"urn":        "urn:uuid:" + id,
		"braces":     "{" + id + "}",
		"no hyphens": strings.ReplaceAll(id, "-", ""),
		"blank line": id + "\n\n",
		"too many":   strings.Repeat(id+"\n", orgpurge.MaxOrders+1),
	} {
		if got, err := read(content); err == nil {
			t.Errorf("%s: accepted %v", name, got)
		}
	}
	if got, err := read(""); err != nil || len(got) != 0 {
		t.Errorf("empty = %v, %v", got, err)
	}
	if got, err := read(strings.Repeat(id+"\n", orgpurge.MaxOrders)); err != nil || len(got) != orgpurge.MaxOrders {
		t.Errorf("a full list = %d, %v", len(got), err)
	}
	if _, err := orgpurge.ReadOrders(filepath.Join(t.TempDir(), "missing")); err == nil {
		t.Error("a missing list was accepted")
	}
}

func TestWriteOrders_MarksWhatIsLeft(t *testing.T) {
	for _, more := range []bool{false, true} {
		path := filepath.Join(t.TempDir(), "orders")
		ids := []uuid.UUID{uuid.New(), uuid.New()}
		if err := orgpurge.WriteOrders(path, ids, more); err != nil {
			t.Fatal(err)
		}
		got, err := orgpurge.ReadOrders(path)
		if err != nil || len(got) != 2 || got[0] != ids[0] || got[1] != ids[1] {
			t.Errorf("read = %v, %v; want %v", got, err, ids)
		}
		if left, err := orgpurge.MoreWaiting(path); err != nil || left != more {
			t.Errorf("MoreWaiting = %v, %v; want %v", left, err, more)
		}
	}
}
