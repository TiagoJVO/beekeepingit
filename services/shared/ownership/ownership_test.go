package ownership_test

import (
	"context"
	"errors"
	"testing"

	"github.com/TiagoJVO/beekeepingit/services/shared/ownership"
)

func TestCheck(t *testing.T) {
	got, err := ownership.Check(context.Background(), []string{"a", "b", "a"}, func(_ context.Context, id string) (bool, error) {
		return id == "a", nil
	})
	if err != nil || len(got) != 2 || !got["a"] || got["b"] {
		t.Fatalf("Check = %v, %v", got, err)
	}

	boom := errors.New("boom")
	if _, err := ownership.Check(context.Background(), []string{"a", "b"}, func(context.Context, string) (bool, error) {
		return false, boom
	}); !errors.Is(err, boom) {
		t.Fatalf("err = %v, want boom", err)
	}

	cancelled, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err := ownership.Check(cancelled, []string{"a"}, func(context.Context, string) (bool, error) {
		return true, nil
	}); err == nil {
		t.Fatal("a cancelled request reported no error")
	}
}
