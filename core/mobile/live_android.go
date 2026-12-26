package mobile

import (
	"context"
	"time"

	"github.com/Makhkets/commy/core/latency"
	"github.com/sagernet/sing-box/experimental/libbox"
)

// ProbeLive measures a single member of the running Android service. Both
// packages are bound together, so gomobile can reuse the CommandServer handle.
// The result is milliseconds, or zero when no response was received.
func ProbeLive(server *libbox.CommandServer, group, tag, link string, timeoutMillis int32) int32 {
	if server == nil || server.StartedService == nil || timeoutMillis <= 0 {
		return 0
	}
	instance := server.Instance()
	if instance == nil {
		return 0
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Duration(timeoutMillis)*time.Millisecond)
	defer cancel()
	return int32(latency.MeasureLive(ctx, instance.Box(), group, tag, link))
}
