package catalog

import (
	"fmt"
	"math"
	"slices"
	"sort"
)

// Attribute types for catalogue attrs (RULES.md §9: schemas per kind live in code).
type attrType int

const (
	tNumber attrType = iota // float ≥ 0
	tInt                    // whole number ≥ 0
	tText                   // ≤ 200 chars
	tBool
	tTemp // °C, −60…60 (may be negative)
)

type schema map[string]attrType

// Schemas maps every kind to its allowed attrs. Unknown keys are rejected so
// typos never become silent data. What a farm buys and applies (fertiliser, sprays, seed) is not here: those are its
// own store items.
var Schemas = map[string]schema{
	"crop": {"family": tText, "perennial": tBool, "spacing_row_m": tNumber, "spacing_plant_m": tNumber, "expected_yield_kg_per_acre": tNumber, "duration_days": tInt,
		"store_temp_min": tTemp, "store_temp_max": tTemp}, // cold chain default range (M13-B4)
	"variety":       {"duration_days": tInt, "expected_yield_kg_per_acre": tNumber, "spacing_row_m": tNumber, "spacing_plant_m": tNumber, "notes": tText},
	"rootstock":     {"vigour": tText, "notes": tText},
	"machine_model": {"type": tText, "power_hp": tNumber, "fuel": tText},
	"equipment":     {"type": tText},
	"pest":          {"scientific_name": tText, "crops": tText},
	"disease":       {"scientific_name": tText, "pathogen": tText, "crops": tText},
	"weed":          {"scientific_name": tText},
	"pollinator":    {"scientific_name": tText},
	// M12 livestock. code: stable key (cattle, buffalo, goat, sheep, poultry, pig); per_animal: kept with tags
	// (false = flock count); gestation/incubation days drive the expected birth (RULES §16).
	"species": {"code": tText, "gestation_days": tInt, "incubation_days": tInt, "per_animal": tBool, "milk": tBool},
	"breed":   {"origin": tText, "notes": tText},
}

// Kinds returns the catalogue kinds, sorted.
func Kinds() []string {
	k := make([]string, 0, len(Schemas))
	for name := range Schemas {
		k = append(k, name)
	}
	sort.Strings(k)
	return k
}

// childKinds must name a parent: a crop, or a species for breeds.
var childKinds = []string{"variety", "rootstock", "breed"}

// parentKind is the kind a child kind's parent must have.
func parentKind(kind string) string {
	if kind == "breed" {
		return "species"
	}
	return "crop"
}

// validateAttrs checks attrs against the kind's schema and returns field errors.
func validateAttrs(kind string, attrs map[string]any) map[string]string {
	s, ok := Schemas[kind]
	if !ok {
		return map[string]string{"kind": "oneof"}
	}
	errs := map[string]string{}
	for key, v := range attrs {
		t, ok := s[key]
		if !ok {
			errs["attrs."+key] = "unknown"
			continue
		}
		if v == nil {
			continue
		}
		if msg := checkType(t, v); msg != "" {
			errs["attrs."+key] = msg
		}
	}
	if lo, ok := attrs["store_temp_min"].(float64); ok {
		if hi, ok := attrs["store_temp_max"].(float64); ok && hi < lo {
			errs["attrs.store_temp_max"] = "below_min"
		}
	}
	return errs
}

func checkType(t attrType, v any) string {
	switch t {
	case tNumber, tInt:
		f, ok := v.(float64)
		if !ok || f < 0 || math.IsInf(f, 0) || math.IsNaN(f) {
			return "number"
		}
		if t == tInt && f != math.Trunc(f) {
			return "integer"
		}
	case tTemp:
		f, ok := v.(float64)
		if !ok || f < -60 || f > 60 || math.IsNaN(f) {
			return "number"
		}
	case tText:
		s, ok := v.(string)
		if !ok || len([]rune(s)) > 200 {
			return "text"
		}
	case tBool:
		if _, ok := v.(bool); !ok {
			return "bool"
		}
	default:
		return fmt.Sprintf("type %d", t)
	}
	return ""
}

func needsParent(kind string) bool { return slices.Contains(childKinds, kind) }
