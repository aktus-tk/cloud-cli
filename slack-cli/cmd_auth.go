package main

import (
	"fmt"
	"time"

	"slackt/internal/slackapi"
)

// cmdAuth dispatches "auth" group commands.
func (c *CmdCtx) cmdAuth(sub string) int {
	switch sub {
	case "test":
		return c.authTest()
	case "refresh":
		return c.authRefresh()
	default:
		fmt.Fprintf(c.Err, "slackt: unknown subcommand: auth %s\n", sub)
		return 2
	}
}

func (c *CmdCtx) authTest() int {
	resp, code := c.call("auth.test", map[string]any{})
	if code != 0 {
		return code
	}
	if !c.G.JSON {
		c.printKV(resp, "ok", "team_id", "team", "user_id", "user", "bot_id", "url")
	}
	return 0
}

func (c *CmdCtx) authRefresh() int {
	store := slackapi.DefaultTokenStore()
	// Rotation client must be token-less (tooling.tokens.rotate needs no auth header).
	rc := c.Client
	rc.Token = ""
	t, err := store.Rotate(c.Ctx, rc, time.Now())
	if err != nil {
		fmt.Fprintln(c.Err, "slackt: token rotation failed:", err)
		return 3
	}
	if c.G.JSON {
		// トークン実値は出力しない
		printJSON(c.Out, map[string]any{
			"ok":         true,
			"expires_at": t.ExpiresAt,
			"rotated_at": t.RotatedAt,
			"stored_at":  store.Path,
		})
	} else {
		fmt.Fprintf(c.Out, "ok\ttrue\n")
		fmt.Fprintf(c.Out, "expires_at\t%d\n", t.ExpiresAt)
		fmt.Fprintf(c.Out, "stored_at\t%s\n", store.Path)
	}
	return 0
}
