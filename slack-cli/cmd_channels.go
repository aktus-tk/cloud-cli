package main

import (
	"fmt"
	"regexp"
	"strings"
)

var idRe = regexp.MustCompile(`^[CDGWTU][A-Z0-9]{6,}$`)

// resolveChannel converts a channel name (e.g. #general or general) to an ID.
func (c *CmdCtx) resolveChannel(ref string) (string, int) {
	if idRe.MatchString(ref) {
		return ref, 0
	}
	name := strings.TrimPrefix(strings.TrimPrefix(ref, "#"), "@")
	params := map[string]any{"limit": 200, "types": "public_channel,private_channel"}
	items, err := c.Client.CollectPages(c.Ctx, "conversations.list", params, 0)
	if err != nil {
		return "", c.failAPI(err)
	}
	for _, it := range items {
		m, ok := it.(map[string]any)
		if !ok {
			continue
		}
		if itemString(m, "name") == name {
			id, _ := m["id"].(string)
			return id, 0
		}
	}
	return "", c.fail(2, fmt.Errorf("channel not found: %s", ref))
}

// resolveUser converts a user name (or email) to an ID.
func (c *CmdCtx) resolveUser(ref string) (string, int) {
	if idRe.MatchString(ref) {
		return ref, 0
	}
	items, err := c.Client.CollectPages(c.Ctx, "users.list", map[string]any{"limit": 200}, 0)
	if err != nil {
		return "", c.failAPI(err)
	}
	lower := strings.ToLower(ref)
	for _, it := range items {
		m, ok := it.(map[string]any)
		if !ok {
			continue
		}
		if strings.EqualFold(itemString(m, "name"), lower) ||
			strings.EqualFold(itemString(m, "real_name"), ref) ||
			strings.EqualFold(itemString(m, "email"), lower) {
			id, _ := m["id"].(string)
			return id, 0
		}
	}
	return "", c.fail(2, fmt.Errorf("user not found: %s", ref))
}

func (c *CmdCtx) cmdChannels(sub string) int {
	switch sub {
	case "list":
		return c.channelsList()
	case "create":
		return c.channelsCreate()
	case "members":
		return c.channelsMembers()
	default:
		fmt.Fprintf(c.Err, "slackt: unknown subcommand: channels %s\n", sub)
		return 2
	}
}

func (c *CmdCtx) channelsList() int {
	max := 0
	types := "public_channel,private_channel"
	var args []string
	for i := 0; i < len(c.Args); i++ {
		switch c.Args[i] {
		case "-n", "--max":
			if i+1 < len(c.Args) {
				i++
				fmt.Sscanf(c.Args[i], "%d", &max)
			}
		case "--types":
			if i+1 < len(c.Args) {
				i++
				types = c.Args[i]
			}
		default:
			args = append(args, c.Args[i])
		}
	}
	if len(args) > 0 {
		fmt.Fprintf(c.Err, "slackt: unexpected argument: %s\n", args[0])
		return 2
	}
	items, err := c.Client.CollectPages(c.Ctx, "conversations.list", map[string]any{
		"limit": 200, "types": types,
	}, max)
	if err != nil {
		return c.failAPI(err)
	}
	if c.G.JSON {
		printJSON(c.Out, map[string]any{"ok": true, "channels": items})
		return 0
	}
	c.printTable(items,
		[]string{"ID", "NAME", "PRIVATE", "ARCHIVED", "MEMBERS"},
		func(m map[string]any) []string {
			return []string{
				itemString(m, "id"), itemString(m, "name"),
				itemBool(m, "is_private"), itemBool(m, "is_archived"),
				itemString(m, "num_members"),
			}
		})
	return 0
}

func (c *CmdCtx) channelsCreate() int {
	var name, purpose string
	private := false
	for i := 0; i < len(c.Args); i++ {
		switch c.Args[i] {
		case "--private":
			private = true
		case "--purpose":
			if i+1 < len(c.Args) {
				i++
				purpose = c.Args[i]
			}
		default:
			if name == "" {
				name = c.Args[i]
			} else {
				fmt.Fprintf(c.Err, "slackt: unexpected argument: %s\n", c.Args[i])
				return 2
			}
		}
	}
	if name == "" {
		fmt.Fprintln(c.Err, "slackt: usage: channels create NAME [--private] [--purpose TEXT]")
		return 2
	}
	payload := map[string]any{"name": name}
	if private {
		payload["is_private"] = true
	}
	if purpose != "" {
		payload["purpose"] = purpose
	}
	resp, code := c.call("conversations.create", payload)
	if code != 0 {
		return code
	}
	if !c.G.JSON {
		if ch, ok := resp["channel"].(map[string]any); ok {
			c.printKV(ch, "id", "name", "is_private")
		}
	}
	return 0
}

func (c *CmdCtx) channelsMembers() int {
	var ref string
	for i := 0; i < len(c.Args); i++ {
		switch c.Args[i] {
		case "--csv":
			c.G.CSV = true
		default:
			if ref == "" {
				ref = c.Args[i]
			} else {
				fmt.Fprintf(c.Err, "slackt: unexpected argument: %s\n", c.Args[i])
				return 2
			}
		}
	}
	if ref == "" {
		fmt.Fprintln(c.Err, "slackt: usage: channels members CHANNEL [--csv]")
		return 2
	}
	id, code := c.resolveChannel(ref)
	if code != 0 {
		return code
	}
	items, err := c.Client.CollectPages(c.Ctx, "conversations.members", map[string]any{
		"channel": id, "limit": 200,
	}, 0)
	if err != nil {
		return c.failAPI(err)
	}
	if c.G.JSON {
		printJSON(c.Out, map[string]any{"ok": true, "members": items})
		return 0
	}
	for _, it := range items {
		// conversations.members returns an array of user ID strings
		if s, ok := it.(string); ok {
			fmt.Fprintln(c.Out, s)
		} else if m, ok := it.(map[string]any); ok {
			fmt.Fprintln(c.Out, itemString(m, "user"))
		}
	}
	return 0
}
