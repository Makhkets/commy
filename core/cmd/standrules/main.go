// Command standrules serves three synthetic rule sets for the isolated emulator
// stand. All names are reserved for tests. No upstream network is involved.
package main

import (
	"bytes"
	"fmt"
	"log"
	"net/http"
	"time"

	"github.com/sagernet/sing-box/common/srs"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/option"
)

func main() {
	handler, err := fixtures()
	if err != nil {
		log.Fatal(err)
	}
	server := &http.Server{
		Addr:              "127.0.0.1:18555",
		Handler:           handler,
		ReadHeaderTimeout: 5 * time.Second,
		IdleTimeout:       10 * time.Second,
	}
	log.Fatal(server.ListenAndServe())
}

// The tags exercise the same substitutions as real geoip and geosite lists.
// Keep every match independent, so each request has an unambiguous result.
func fixtures() (http.Handler, error) {
	mux := http.NewServeMux()
	for tag, rule := range map[string]option.DefaultHeadlessRule{
		"geoip-ru":                 {IPCIDR: []string{"203.0.113.10/32"}},
		"geosite-ru":               {Domain: []string{"listed.stand.test"}},
		"geosite-category-ads-all": {Domain: []string{"ad.stand.test"}},
	} {
		var compiled bytes.Buffer
		err := srs.Write(&compiled, option.PlainRuleSet{Rules: []option.HeadlessRule{
			{Type: C.RuleTypeDefault, DefaultOptions: rule},
		}}, C.RuleSetVersionCurrent)
		if err != nil {
			return nil, fmt.Errorf("compile %s: %w", tag, err)
		}
		mux.HandleFunc("GET /"+tag+".srs", func(w http.ResponseWriter, _ *http.Request) {
			// Record only a fixed fixture name, never a request URL or headers.
			log.Print(tag)
			w.Header().Set("Content-Type", "application/octet-stream")
			w.Header().Set("Cache-Control", "no-store")
			_, _ = w.Write(compiled.Bytes())
		})
	}
	return mux, nil
}
