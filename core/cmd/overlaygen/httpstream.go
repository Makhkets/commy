package main

import "fmt"

// Both clients open HTTP/2 requests asynchronously. Use a reader that is
// already safe to read or close before the headers arrive. Leave the upstream
// framing, transport, destination, TLS configuration and request intact.
var grpcStream = target{
	module: singBox,
	path:   "transport/v2raygrpclite/client.go",
	sha256: "3811444d5494aaa95a1ea670f8972281d4b346785b0830f7fd90af543c34af41",
	edits: []edit{
		streamImport,
		{anchor: "\tE \"github.com/sagernet/sing/common/exceptions\"\n"},
		streamDial("v2ray-grpc", "newLateGunConn", "setup", "return newGunConn(reader, pipeInWriter, nil), nil"),
	},
}

var httpStream = target{
	module: singBox,
	path:   "transport/v2rayhttp/client.go",
	sha256: "9fd30406b588cd07c0a578a15670945da231ada7732261bc54af7fb1bbb0d1f5",
	edits: []edit{
		streamImport,
		streamDial("v2ray-http", "NewLateHTTPConn", "Setup", "conn := NewHTTPConn(reader, pipeInWriter)\n\treturn &conn, nil"),
	},
}

var streamImport = edit{
	anchor:      "\t\"github.com/sagernet/sing-box/adapter\"\n",
	replacement: "\t\"github.com/Makhkets/commy/core/httpstream\"\n\t\"github.com/sagernet/sing-box/adapter\"\n",
}

func streamDial(protocol, constructor, setup, wrap string) edit {
	return edit{
		anchor: fmt.Sprintf(`	conn := %[1]s(pipeInWriter)
	go func() {
		response, err := c.transport.RoundTrip(request)
		if err != nil {
			conn.%[2]s(nil, err)
		} else if response.StatusCode != 200 {
			response.Body.Close()
			conn.%[2]s(nil, E.New("%[3]s: unexpected status: ", response.Status))
		} else {
			conn.%[2]s(response.Body, nil)
		}
	}()
	return conn, nil
`, constructor, setup, protocol),
		replacement: fmt.Sprintf(`	reader, err := httpstream.Dial(c.ctx, c.transport, request, %q)
	if err != nil {
		return nil, err
	}
	%s
`, protocol, wrap),
	}
}
