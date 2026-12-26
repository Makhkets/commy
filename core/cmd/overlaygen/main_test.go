package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestWriteModfile(t *testing.T) {
	root := t.TempDir()
	mod := filepath.Join(root, "go.mod")
	original := "module example.test/core\n\ngo 1.26.8\n"
	if err := os.WriteFile(mod, []byte(original), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "go.sum"), nil, 0o600); err != nil {
		t.Fatal(err)
	}

	out := filepath.Join(root, "build", "_overlay")
	if err := os.MkdirAll(out, 0o700); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		name, base, prefix string
	}{
		{"standalone-modfile", "", filepath.ToSlash(out) + "/mod/"},
		{"android-module-copy", filepath.Join(root, "build", "_core"), "../_overlay/mod/"},
		{"module-parent", root, "./build/_overlay/mod/"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			order := []module{singBox, singTun}
			copies := make(map[module]string)
			for _, m := range order {
				copies[m] = filepath.Join(out, "mod", m.path+"@"+m.version)
			}
			generated, err := writeModfile(out, mod, tc.base, copies, order)
			if err != nil {
				t.Fatal(err)
			}
			content, err := os.ReadFile(generated)
			if err != nil {
				t.Fatal(err)
			}
			for _, m := range order {
				want := "replace " + m.path + " " + m.version + " => " + tc.prefix + m.path + "@" + m.version + "\n"
				if !strings.Contains(string(content), want) {
					t.Errorf("missing replacement %q in %s", want, content)
				}
			}
			if tc.base != "" && strings.Contains(string(content), filepath.ToSlash(root)) {
				t.Error("relative replacements include the checkout path")
			}
			source, err := os.ReadFile(mod)
			if err != nil || string(source) != original {
				t.Fatalf("source go.mod changed: %q, %v", source, err)
			}
		})
	}
}
