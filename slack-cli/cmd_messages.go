package main

import (
	"fmt"
	"io"
	"os"
)

func readAllStdin() ([]byte, error) {
	return io.ReadAll(os.Stdin)
}

func (c *CmdCtx) cmdMessages(sub string) int {
	switch sub {
	case "send":
		return c.messagesSend()
	case "update":
		return c.messagesUpdate()
	default:
		fmt.Fprintf(c.Err, "slackt: unknown subcommand: messages %s\n", sub)
		return 2
	}
}

func (c *CmdCtx) messagesSend() int {
	channel, text, threadTS := "", "", ""
	for i := 0; i < len(c.Args); i++ {
		switch c.Args[i] {
		case "--channel":
			if i+1 < len(c.Args) {
				i++
				channel = c.Args[i]
			}
		case "--text":
			if i+1 < len(c.Args) {
				i++
				text = c.Args[i]
			}
		case "--thread-ts":
			if i+1 < len(c.Args) {
				i++
				threadTS = c.Args[i]
			}
		default:
			fmt.Fprintf(c.Err, "slackt: unexpected argument: %s\n", c.Args[i])
			return 2
		}
	}
	if channel == "" || text == "" {
		fmt.Fprintln(c.Err, "slackt: usage: messages send --channel CH --text TEXT [--thread-ts TS]")
		return 2
	}
	id, code := c.resolveChannel(channel)
	if code != 0 {
		return code
	}
	payload := map[string]any{"channel": id, "text": text}
	if threadTS != "" {
		payload["thread_ts"] = threadTS
	}
	resp, code := c.call("chat.postMessage", payload)
	if code != 0 {
		return code
	}
	if !c.G.JSON {
		c.printKV(resp, "ok", "channel", "ts")
	}
	return 0
}

func (c *CmdCtx) messagesUpdate() int {
	channel, text, ts := "", "", ""
	for i := 0; i < len(c.Args); i++ {
		switch c.Args[i] {
		case "--channel":
			if i+1 < len(c.Args) {
				i++
				channel = c.Args[i]
			}
		case "--text":
			if i+1 < len(c.Args) {
				i++
				text = c.Args[i]
			}
		case "--ts":
			if i+1 < len(c.Args) {
				i++
				ts = c.Args[i]
			}
		default:
			fmt.Fprintf(c.Err, "slackt: unexpected argument: %s\n", c.Args[i])
			return 2
		}
	}
	if channel == "" || text == "" || ts == "" {
		fmt.Fprintln(c.Err, "slackt: usage: messages update --channel CH --ts TS --text TEXT")
		return 2
	}
	id, code := c.resolveChannel(channel)
	if code != 0 {
		return code
	}
	resp, code := c.call("chat.update", map[string]any{"channel": id, "text": text, "ts": ts})
	if code != 0 {
		return code
	}
	if !c.G.JSON {
		c.printKV(resp, "ok", "channel", "ts", "text")
	}
	return 0
}
