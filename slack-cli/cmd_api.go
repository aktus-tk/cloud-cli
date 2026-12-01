package main

import (
	"encoding/json"
	"fmt"
	"strings"
)

// cmdAPI handles the generic "api METHOD [key=value ...] [--data-json JSON]".
func (c *CmdCtx) cmdAPI(sub string) int {
	if sub == "" {
		fmt.Fprintln(c.Err, "slackt: usage: api METHOD [key=value ...] [--data-json JSON]")
		return 2
	}
	method := sub
	payload := map[string]any{}

	var args []string
	for i := 0; i < len(c.Args); i++ {
		if c.Args[i] == "--data-json" {
			if i+1 < len(c.Args) {
				i++
				var m map[string]any
				if err := json.Unmarshal([]byte(c.Args[i]), &m); err != nil {
					return c.fail(2, fmt.Errorf("--data-json is not valid JSON: %w", err))
				}
				for k, v := range m {
					payload[k] = v
				}
			} else {
				fmt.Fprintln(c.Err, "slackt: --data-json needs a value")
				return 2
			}
			continue
		}
		args = append(args, c.Args[i])
	}

	for _, kv := range args {
		k, v, ok := strings.Cut(kv, "=")
		if !ok || k == "" {
			fmt.Fprintf(c.Err, "slackt: argument must be key=value (got %q)\n", kv)
			return 2
		}
		payload[k] = parseValue(v)
	}

	resp, code := c.call(method, payload)
	if code != 0 {
		return code
	}
	if !c.G.JSON {
		// 汎用コマンドなので生レスポンスを出す (整形 JSON)
		printJSON(c.Out, resp)
	}
	return 0
}

// parseValue interprets a CLI value: JSON-typed when parseable, string otherwise.
func parseValue(v string) any {
	switch v {
	case "true":
		return true
	case "false":
		return false
	case "null":
		return nil
	}
	if strings.HasPrefix(v, "{") || strings.HasPrefix(v, "[") || strings.HasPrefix(v, `"`) {
		var parsed any
		if err := json.Unmarshal([]byte(v), &parsed); err == nil {
			return parsed
		}
	}
	if n, err := fmt.Sscanf(v, "%d", new(int)); err == nil && n == 1 && isNumeric(v) {
		var i int
		fmt.Sscanf(v, "%d", &i)
		return i
	}
	return v
}

func isNumeric(v string) bool {
	for _, r := range v {
		if (r < '0' || r > '9') && r != '-' && r != '+' {
			return false
		}
	}
	return len(v) > 0
}
