package catalog

import "testing"

func TestValidateAttrs(t *testing.T) {
	cases := []struct {
		kind  string
		attrs map[string]any
		field string // "" = valid
	}{
		{"crop", map[string]any{"family": "Poaceae", "duration_days": 120.0}, ""},
		{"crop", map[string]any{"duration_days": 3.5}, "attrs.duration_days"},
		{"crop", map[string]any{"store_temp_min": 4.0, "store_temp_max": 1.0}, "attrs.store_temp_max"},
		{"crop", map[string]any{"colour": "red"}, "attrs.colour"},
		{"pesticide", map[string]any{}, "kind"}, // sprays and fertilisers are store items, not catalogue kinds
		{"crop", map[string]any{"perennial": "yes"}, "attrs.perennial"},
		{"spaceship", map[string]any{}, "kind"},
	}
	for _, c := range cases {
		errs := validateAttrs(c.kind, c.attrs)
		if c.field == "" && len(errs) > 0 {
			t.Errorf("%s %v: unexpected %v", c.kind, c.attrs, errs)
		}
		if c.field != "" && errs[c.field] == "" {
			t.Errorf("%s %v: want error on %s, got %v", c.kind, c.attrs, c.field, errs)
		}
	}
}
