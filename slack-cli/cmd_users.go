package main

import (
	"fmt"
)

func (c *CmdCtx) cmdUsers(sub string) int {
	switch sub {
	case "list":
		return c.usersList()
	case "get":
		return c.usersGet()
	default:
		fmt.Fprintf(c.Err, "slackt: unknown subcommand: users %s\n", sub)
		return 2
	}
}

func (c *CmdCtx) usersList() int {
	max := 0
	var args []string
	for i := 0; i < len(c.Args); i++ {
		switch c.Args[i] {
		case "-n", "--max":
			if i+1 < len(c.Args) {
				i++
				fmt.Sscanf(c.Args[i], "%d", &max)
			}
		default:
			args = append(args, c.Args[i])
		}
	}
	if len(args) > 0 {
		fmt.Fprintf(c.Err, "slackt: unexpected argument: %s\n", args[0])
		return 2
	}
	items, err := c.Client.CollectPages(c.Ctx, "users.list", map[string]any{"limit": 200}, max)
	if err != nil {
		return c.failAPI(err)
	}
	if c.G.JSON {
		printJSON(c.Out, map[string]any{"ok": true, "users": items})
		return 0
	}
	c.printTable(items,
		[]string{"ID", "NAME", "REAL_NAME", "BOT", "DELETED"},
		func(m map[string]any) []string {
			return []string{
				itemString(m, "id"), itemString(m, "name"), itemString(m, "real_name"),
				itemBool(m, "is_bot"), itemBool(m, "deleted"),
			}
		})
	return 0
}

func (c *CmdCtx) usersGet() int {
	if len(c.Args) != 1 {
		fmt.Fprintln(c.Err, "slackt: usage: users get USER")
		return 2
	}
	id, code := c.resolveUser(c.Args[0])
	if code != 0 {
		return code
	}
	resp, code := c.call("users.info", map[string]any{"user": id})
	if code != 0 {
		return code
	}
	if !c.G.JSON {
		if u, ok := resp["user"].(map[string]any); ok {
			profile, _ := u["profile"].(map[string]any)
			out := map[string]any{
				"id":        u["id"],
				"name":      u["name"],
				"real_name": u["real_name"],
				"is_bot":    u["is_bot"],
				"tz":        u["tz"],
			}
			if profile != nil {
				out["email"] = profile["email"]
				out["display_name"] = profile["display_name"]
			}
			c.printKV(out, "id", "name", "real_name", "display_name", "email", "is_bot", "tz")
		}
	}
	return 0
}
