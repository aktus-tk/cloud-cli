package main

import (
	"encoding/json"
	"fmt"
	"os"
	"strings"
)

func (c *CmdCtx) cmdApps(sub string) int {
	switch sub {
	case "export":
		return c.appsExport()
	case "validate":
		return c.appsValidate()
	case "create":
		return c.appsCreate()
	case "update":
		return c.appsUpdate()
	default:
		fmt.Fprintf(c.Err, "slackt: unknown subcommand: apps %s\n", sub)
		return 2
	}
}

// readManifest loads a JSON manifest from --manifest FILE, "-" (stdin) or
// trailing argument. YAML は対応しない (事前に JSON 変換すること)。
func (c *CmdCtx) readManifest(args []string) (map[string]any, int) {
	var src string
	for i := 0; i < len(args); i++ {
		if args[i] == "--manifest" {
			if i+1 < len(args) {
				i++
				src = args[i]
			}
			continue
		}
		if strings.HasPrefix(args[i], "--") {
			fmt.Fprintf(c.Err, "slackt: unknown option for apps: %s\n", args[i])
			return nil, 2
		}
		if src == "" {
			src = args[i]
		} else {
			fmt.Fprintf(c.Err, "slackt: unexpected argument: %s\n", args[i])
			return nil, 2
		}
	}
	if src == "" {
		fmt.Fprintln(c.Err, "slackt: manifest is required (--manifest FILE|- or positional path)")
		return nil, 2
	}
	if strings.HasSuffix(src, ".yaml") || strings.HasSuffix(src, ".yml") {
		fmt.Fprintf(c.Err, "slackt: %s is YAML; convert it to JSON first (e.g. `yq -o=json` or `slack manifest`)\n", src)
		return nil, 2
	}
	var b []byte
	var err error
	if src == "-" {
		b, err = readAllStdin()
	} else {
		b, err = os.ReadFile(src)
	}
	if err != nil {
		return nil, c.fail(2, fmt.Errorf("read manifest: %w", err))
	}
	var m map[string]any
	if err := json.Unmarshal(b, &m); err != nil {
		return nil, c.fail(2, fmt.Errorf("manifest is not valid JSON: %w", err))
	}
	return m, 0
}

func (c *CmdCtx) appsExport() int {
	appID, args, err := takeFlag(c.Args, "--app-id")
	if err != nil || len(args) > 0 || appID == "" {
		fmt.Fprintln(c.Err, "slackt: usage: apps export --app-id APP_ID")
		return 2
	}
	resp, code := c.call("apps.manifest.export", map[string]any{"app_id": appID})
	if code != 0 {
		return code
	}
	if !c.G.JSON {
		if m, ok := resp["manifest"]; ok {
			printJSON(c.Out, m)
		}
	}
	return 0
}

func (c *CmdCtx) appsValidate() int {
	appID, args, _ := takeFlag(c.Args, "--app-id")
	manifest, code := c.readManifest(args)
	if code != 0 {
		return code
	}
	payload := map[string]any{"manifest": manifest}
	if appID != "" {
		payload["app_id"] = appID
	}
	resp, code := c.call("apps.manifest.validate", payload)
	if code != 0 {
		return code
	}
	if !c.G.JSON {
		c.printKV(resp, "ok")
		if errs, ok := resp["errors"].([]any); ok && len(errs) > 0 {
			printJSON(c.Out, errs)
		}
	}
	return 0
}

func (c *CmdCtx) appsCreate() int {
	_, args, _ := takeFlag(c.Args, "--app-id") // create は app_id 不要だがオプション誤用は readManifest 側で検出
	manifest, code := c.readManifest(args)
	if code != 0 {
		return code
	}
	resp, code := c.call("apps.manifest.create", map[string]any{"manifest": manifest})
	if code != 0 {
		return code
	}
	if !c.G.JSON {
		c.printKV(resp, "ok", "app_id", "oauth_authorize_url")
		if w, ok := resp["warnings"].([]any); ok && len(w) > 0 {
			printJSON(c.Out, w)
		}
		fmt.Fprintln(c.Err, "slackt: oauth_authorize_url の承認は人間がブラウザで行ってください (agent は代行しない)")
	}
	return 0
}

func (c *CmdCtx) appsUpdate() int {
	appID, args, _ := takeFlag(c.Args, "--app-id")
	manifest, code := c.readManifest(args)
	if code != 0 {
		return code
	}
	if appID == "" {
		fmt.Fprintln(c.Err, "slackt: apps update requires --app-id APP_ID (export と差分確認のうえ実行すること)")
		return 2
	}
	resp, code := c.call("apps.manifest.update", map[string]any{"manifest": manifest, "app_id": appID})
	if code != 0 {
		return code
	}
	if !c.G.JSON {
		c.printKV(resp, "ok", "app_id")
		if errs, ok := resp["errors"].([]any); ok && len(errs) > 0 {
			printJSON(c.Out, errs)
		}
		if w, ok := resp["warnings"].([]any); ok && len(w) > 0 {
			printJSON(c.Out, w)
		}
	}
	return 0
}

// takeFlag removes --flag VALUE from args and returns the value + remaining args.
func takeFlag(args []string, flagName string) (string, []string, error) {
	var out []string
	val := ""
	for i := 0; i < len(args); i++ {
		if args[i] == flagName && i+1 < len(args) {
			i++
			val = args[i]
			continue
		}
		out = append(out, args[i])
	}
	if args != nil && val == "" && contains(args, flagName) {
		return "", out, fmt.Errorf("%s needs a value", flagName)
	}
	return val, out, nil
}

func contains(args []string, s string) bool {
	for _, a := range args {
		if a == s {
			return true
		}
	}
	return false
}
