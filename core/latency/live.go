package latency

import (
	"context"
	"net/url"
	"slices"
	"strconv"
	"strings"

	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/adapter"
	C "github.com/sagernet/sing-box/constant"
)

// MeasureLive times one request through an existing user outbound. The
// selector command in sing-box 1.13.21 tests every member with its own
// default URL. A reachability check must use the requested member and URL,
// including when a watchdog is checking an alternative before switching.
//
// Zero means no answer. Never fall back to a direct dial, the group default,
// or another URL when the request or the current service is unavailable.
func MeasureLive(ctx context.Context, instance *box.Box, group, tag, link string) uint16 {
	if instance == nil || ctx.Err() != nil || !strings.HasPrefix(tag, "node-") || len(tag) == len("node-") {
		return 0
	}
	target, err := url.Parse(link)
	if err != nil || (target.Scheme != "http" && target.Scheme != "https") ||
		target.Hostname() == "" || target.User != nil || target.RawQuery != "" ||
		target.ForceQuery || target.Fragment != "" || strings.HasSuffix(target.Host, ":") {
		return 0
	}
	if port := target.Port(); port != "" {
		if n, err := strconv.ParseUint(port, 10, 16); err != nil || n == 0 {
			return 0
		}
	}
	selected, found := instance.Outbound().Outbound(group)
	if !found {
		return 0
	}
	members, ok := selected.(adapter.OutboundGroup)
	if !ok || !slices.Contains(members.All(), tag) {
		return 0
	}
	outbound, found := instance.Outbound().Outbound(tag)
	if !found || outbound.Type() == C.TypeDirect {
		return 0
	}
	if _, isGroup := outbound.(adapter.OutboundGroup); isGroup {
		return 0
	}
	delay, _ := Get(ctx, link, outbound)
	return delay
}
