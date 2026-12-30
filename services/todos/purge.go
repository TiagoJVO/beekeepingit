package main

import (
	"context"
	"fmt"
	"os"

	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/config"
	"github.com/TiagoJVO/beekeepingit/services/shared/orgpurge"
)

// runPurge erases this service's rows, history included, of the organizations
// the nightly purge lists, as this schema's migrator role (#506, history.md
// §7.1).
func runPurge(ctx context.Context) error {
	dbCfg, err := config.LoadDB()
	if err != nil {
		return fmt.Errorf("load db config: %w", err)
	}
	return orgpurge.Run(ctx, dbCfg, os.Getenv("PURGE_ORDERS_FILE"))
}
