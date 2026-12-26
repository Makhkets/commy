package main

import (
	"net/http"
	"net/http/httptest"
	"slices"
	"testing"

	"github.com/sagernet/sing-box/common/srs"
)

func TestStandRuleSets(t *testing.T) {
	handler, err := fixtures()
	if err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		path   string
		domain string
		cidr   string
	}{
		{"/geoip-ru.srs", "", "203.0.113.10/32"},
		{"/geosite-ru.srs", "listed.stand.test", ""},
		{"/geosite-category-ads-all.srs", "ad.stand.test", ""},
	} {
		t.Run(tc.path, func(t *testing.T) {
			out := httptest.NewRecorder()
			handler.ServeHTTP(out, httptest.NewRequest(http.MethodGet, tc.path, nil))
			if out.Code != http.StatusOK || out.Header().Get("Cache-Control") != "no-store" {
				t.Fatalf("unexpected response for %s: %d", tc.path, out.Code)
			}
			set, err := srs.Read(out.Body, true)
			if err != nil {
				t.Fatal(err)
			}
			if len(set.Options.Rules) != 1 {
				t.Fatalf("expected one rule for %s", tc.path)
			}
			rule := set.Options.Rules[0].DefaultOptions
			if tc.domain != "" {
				if !slices.Equal(rule.Domain, []string{tc.domain}) || len(rule.IPCIDR) != 0 {
					t.Fatalf("unexpected domain rules for %s", tc.path)
				}
			} else if !slices.Equal(rule.IPCIDR, []string{tc.cidr}) || len(rule.Domain) != 0 {
				t.Fatalf("unexpected IP rules for %s: %v", tc.path, rule.IPCIDR)
			}
		})
	}
}

func TestStandRefusesUnknownListsAndUploads(t *testing.T) {
	handler, err := fixtures()
	if err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		method, path string
		status       int
	}{
		{http.MethodGet, "/geoip-unknown.srs", http.StatusNotFound},
		{http.MethodPost, "/geoip-ru.srs", http.StatusMethodNotAllowed},
	} {
		out := httptest.NewRecorder()
		handler.ServeHTTP(out, httptest.NewRequest(tc.method, tc.path, nil))
		if out.Code != tc.status {
			t.Fatalf("%s %s: got %d, want %d", tc.method, tc.path, out.Code, tc.status)
		}
	}
}
