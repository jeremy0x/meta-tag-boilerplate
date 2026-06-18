#!/usr/bin/env bash
#
# validate.sh — Automated quality gate for meta-tag-boilerplate
#
# Runs the 12-point quality gate defined in skills/seo-meta-tags/SKILL.md
# against a target directory. Designed for use after replacing placeholder
# tokens with real values.
#
# Usage:
#   ./scripts/validate.sh [--check-templates] [target-directory]
#
# Modes:
#   default            Run quality gate after placeholder substitution
#                      (checks no {{}} remain, validates URLs, alt text, etc.)
#   --check-templates  Verify template integrity against tokens.json
#                      (all {{TOKEN}}s are registered, no orphaned tokens)
#
# Exit codes:
#   0 — All checks passed
#   1 — One or more checks failed

set -euo pipefail

MODE="gate"
if [[ "${1:-}" == "--check-templates" ]]; then
  MODE="check-templates"
  shift
fi

TARGET_DIR="${1:-.}"
TOKENS_JSON="$(cd "$(dirname "$0")/.." && pwd)/skills/seo-meta-tags/references/tokens.json"

trap 'rm -f /tmp/validate_*.$$ 2>/dev/null' EXIT

PASSED=0
FAILED=0
WARNED=0

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
NC='\033[0m' # No Color

pass() {
  echo -e "  ${GREEN}✓${NC} $1"
  ((++PASSED))
}

fail() {
  echo -e "  ${RED}✗${NC} $1"
  ((++FAILED))
}

warn() {
  echo -e "  ${YELLOW}⚠${NC} $1"
  ((++WARNED))
}

summary_and_exit() {
  echo ""
  echo "─────────────────────────────────────"
  echo -e "  ${GREEN}Passed${NC}: $PASSED"
  echo -e "  ${RED}Failed${NC}: $FAILED"
  echo -e "  ${YELLOW}Warned${NC}: $WARNED"
  echo "─────────────────────────────────────"

  if [[ $FAILED -gt 0 ]]; then
    echo -e "\n${RED}Quality gate FAILED${NC}"
    exit 1
  else
    echo -e "\n${GREEN}Quality gate PASSED${NC}"
    exit 0
  fi
}

echo "Meta Tag Boilerplate — Quality Gate"
echo "Target: $TARGET_DIR"
echo ""

# Collect files to check
FILES=()
for f in \
  "$TARGET_DIR/html/index.html" \
  "$TARGET_DIR/vite/index.html" \
  "$TARGET_DIR/vite/SEO.tsx" \
  "$TARGET_DIR/vite/SEO.vue" \
  "$TARGET_DIR/nextjs/metadata.ts" \
  "$TARGET_DIR/nextjs/dynamic-metadata-example.tsx"; do
  if [[ -f "$f" ]]; then
    FILES+=("$f")
  fi
done

if [[ ${#FILES[@]} -eq 0 ]]; then
  echo "No template files found in $TARGET_DIR"
  exit 1
fi

echo "Checking ${#FILES[@]} files..."
echo ""

if [[ "$MODE" == "check-templates" ]]; then
  echo "── Template Validation Mode ──"
  echo ""

  # Build list of registered tokens from tokens.json
  REGISTERED_TOKENS=$(grep -o '"name": *"[^"]*"' "$TOKENS_JSON" 2>/dev/null | sed 's/"name": *"//' | sed 's/"$//' || true)

  if [[ -z "$REGISTERED_TOKENS" ]]; then
    fail "Could not parse registered tokens from $TOKENS_JSON"
    summary_and_exit
  fi

  REGISTERED_COUNT=$(echo "$REGISTERED_TOKENS" | wc -l | tr -d ' ')
  pass "Found $REGISTERED_COUNT registered tokens in tokens.json"

  # Check every {{TOKEN}} in every template file against the registry
  echo ""
  echo "1. All template {{TOKEN}}s are registered"
  ALL_REGISTERED=true
  for file in "${FILES[@]}"; do
    TOKENS_IN_FILE=$(grep -o '\{\{[A-Z0-9_-]+\}\}' "$file" 2>/dev/null | sort -u || true)
    if [[ -z "$TOKENS_IN_FILE" ]]; then
      continue
    fi
    while IFS= read -r token; do
      # Strip {{ and }}
      name="${token#\{\{}"
      name="${name%\}\}}"
      if ! echo "$REGISTERED_TOKENS" | grep -qx "$name"; then
        fail "Unknown token $token in $(basename "$file") — not found in tokens.json"
        ALL_REGISTERED=false
      fi
    done <<< "$TOKENS_IN_FILE"
  done
  if $ALL_REGISTERED; then
    pass "All template tokens exist in tokens.json"
  fi

  # Check every token's usedIn array matches actual file contents
  echo ""
  echo "2. usedIn arrays match actual file contents"
  USEDIN_OK=true
  while IFS= read -r name; do
    USED_IN=$(grep -A10 "\"name\": *\"$name\"," "$TOKENS_JSON" 2>/dev/null | grep '"usedIn"' | grep -o '\[.*\]' || true)
    if [[ -z "$USED_IN" || "$USED_IN" == "[]" ]]; then
      continue
    fi
    # Extract file paths from usedIn array (use temp file to avoid pipefail)
    echo "$USED_IN" | grep -o '"[^"]*"' 2>/dev/null | sed 's/"//g' > /tmp/validate_paths.$$ || true
    while IFS= read -r claimed_file; do
      resolved="$TARGET_DIR/$claimed_file"
      if [[ -f "$resolved" ]]; then
        if ! grep -qF "{{$name}}" "$resolved" 2>/dev/null; then
          fail "tokens.json says {{${name}}} appears in $claimed_file but it does not"
          USEDIN_OK=false
        fi
      fi
    done < /tmp/validate_paths.$$
  done <<< "$REGISTERED_TOKENS"

  if $USEDIN_OK; then
    pass "All usedIn entries are accurate"
  fi

  echo ""
  summary_and_exit
fi

# ── 1. No placeholders ──────────────────────────────────────────────
echo "1. No leftover placeholders"
PLACEHOLDER_COUNT=$(grep '{{' "${FILES[@]}" 2>/dev/null | wc -l | tr -d ' ' || true)
if [[ "$PLACEHOLDER_COUNT" -eq 0 ]]; then
  pass "No {{...}} placeholders found"
else
  fail "Found $PLACEHOLDER_COUNT lines with {{...}} placeholders:"
  grep -rn '{{' "${FILES[@]}" 2>/dev/null | head -5 | while read -r line; do
    echo "       $line"
  done
fi

# ── 2. Absolute URLs ────────────────────────────────────────────────
echo "2. Absolute URLs"
URL_FIELDS=("canonical" "og:url" "og:image" "twitter:image")
ABS_URL_OK=true
for field in "${URL_FIELDS[@]}"; do
  MATCHES=$(grep -rn "$field" "${FILES[@]}" 2>/dev/null | grep -v ':alt' | grep -v 'https://' | grep -v '{{' | grep -v '^ *//' | grep -v 'import' | grep -v 'interface' | grep -v 'Props' | grep -v 'canonicalUrl' || true)
  if [[ -n "$MATCHES" ]]; then
    ABS_URL_OK=false
    fail "$field may not use absolute URLs"
  fi
done
if $ABS_URL_OK; then
  pass "URL fields use absolute URLs (or placeholders)"
fi

# ── 3. Image alt text ───────────────────────────────────────────────
echo "3. Image alt text"
Q='["'"'"']'  # bracket expression matching either " or ' for Vue vs React/HTML files
ALT_OK=true
for file in "${FILES[@]}"; do
  HAS_IMAGE=$(grep -c "og:image${Q}" "$file" 2>/dev/null) || true
  HAS_ALT=$(grep -c "og:image:alt${Q}" "$file" 2>/dev/null) || true
  if [[ "$HAS_IMAGE" -gt 0 && "$HAS_ALT" -eq 0 ]]; then
    fail "$(basename "$file") has og:image without og:image:alt"
    ALT_OK=false
  fi
done
if $ALT_OK; then
  pass "OG images have alt text"
fi

# ── 3b. Twitter image alt text ─────────────────────────────────────
echo "3b. Twitter image alt text"
TW_ALT_OK=true
for file in "${FILES[@]}"; do
  HAS_TW_IMAGE=$(grep -c "twitter:image${Q}" "$file" 2>/dev/null) || true
  HAS_TW_ALT=$(grep -c "twitter:image:alt${Q}" "$file" 2>/dev/null) || true
  if [[ "$HAS_TW_IMAGE" -gt 0 && "$HAS_TW_ALT" -eq 0 ]]; then
    fail "$(basename "$file") has twitter:image without twitter:image:alt"
    TW_ALT_OK=false
  fi
done
if $TW_ALT_OK; then
  pass "Twitter images have alt text"
fi

# ── 4. No duplicate or missing tags ─────────────────────────────────
echo "4. No duplicate or missing tags"
DUP_OK=true
for file in "${FILES[@]}"; do
  extension="${file##*.}"
  if [[ "$extension" == "html" ]]; then
    TITLE_COUNT=$(grep -c '<title>' "$file" 2>/dev/null) || true
    if [[ "$TITLE_COUNT" -eq 0 ]]; then
      fail "$(basename "$file") missing <title> tag"
      DUP_OK=false
    elif [[ "$TITLE_COUNT" -gt 1 ]]; then
      fail "Duplicate <title> in $(basename "$file")"
      DUP_OK=false
    fi
  fi
done
if $DUP_OK; then
  pass "No duplicate or missing title tags"
fi

# ── 5. Title length ─────────────────────────────────────────────────
echo "5. Title length (< 60 chars)"
warn "Cannot validate title length while placeholders are present — check after substitution"

# ── 6. Description length ───────────────────────────────────────────
echo "6. Description length (150-160 chars)"
warn "Cannot validate description length while placeholders are present — check after substitution"

# ── 7. JSON-LD validity ─────────────────────────────────────────────
echo "7. JSON-LD validity"
JSONLD_OK=true
for file in "${FILES[@]}"; do
  if grep -q 'application/ld+json' "$file" 2>/dev/null; then
    # Extract JSON-LD block and check for basic JSON structure
    JSONLD=$(sed -n '/<script type="application\/ld+json">/,/<\/script>/p' "$file" | grep -v '<script' | grep -v '</script>')
    if [[ -n "$JSONLD" ]]; then
      if echo "$JSONLD" | grep -q '"@context"' && echo "$JSONLD" | grep -q '"@type"'; then
        pass "JSON-LD in $(basename "$file") has @context and @type"
      else
        fail "JSON-LD in $(basename "$file") missing @context or @type"
        JSONLD_OK=false
      fi
    fi
  fi
done

# ── 8. OG/Twitter parity ───────────────────────────────────────────
echo "8. OG/Twitter parity"
PARITY_OK=true
for file in "${FILES[@]}"; do
  HAS_OG=$(grep -c 'og:title' "$file" 2>/dev/null) || true
  HAS_TW=$(grep -c 'twitter:title' "$file" 2>/dev/null) || true
  if [[ "$HAS_OG" -gt 0 && "$HAS_TW" -eq 0 ]]; then
    fail "$(basename "$file") has og:title but no twitter:title"
    PARITY_OK=false
  elif [[ "$HAS_TW" -gt 0 && "$HAS_OG" -eq 0 ]]; then
    fail "$(basename "$file") has twitter:title but no og:title"
    PARITY_OK=false
  fi
done
if $PARITY_OK; then
  pass "OG and Twitter tags are in parity"
fi

# ── 9. Canonical URL present ────────────────────────────────────────
echo "9. Canonical URL present"
CAN_OK=true
for file in "${FILES[@]}"; do
  if [[ "$file" == *".html" ]]; then
    if ! grep -q 'rel="canonical"' "$file" 2>/dev/null; then
      fail "$(basename "$file") missing canonical link (rel=\"canonical\")"
      CAN_OK=false
    fi
  elif [[ "$file" == *"metadata.ts" ]]; then
    if ! grep -q "canonical:" "$file" 2>/dev/null; then
      fail "$(basename "$file") missing canonical link (alternates.canonical)"
      CAN_OK=false
    fi
  fi
done
if $CAN_OK; then
  pass "Canonical URLs present in all files"
fi

# ── 10. Theme color variants ───────────────────────────────────────
echo "10. Theme color (light + dark)"
THEME_OK=true
for file in "${FILES[@]}"; do
  if [[ "$file" == *".html" ]]; then
    HAS_LIGHT=$(grep -c 'prefers-color-scheme: light' "$file" 2>/dev/null) || true
    HAS_DARK=$(grep -c 'prefers-color-scheme: dark' "$file" 2>/dev/null) || true
    if [[ "$HAS_LIGHT" -eq 0 || "$HAS_DARK" -eq 0 ]]; then
      fail "$(basename "$file") missing light/dark theme-color variants"
      THEME_OK=false
    fi
  elif [[ "$file" == *"metadata.ts" ]]; then
    HAS_LIGHT=$(grep -c 'prefers-color-scheme: light' "$file" 2>/dev/null) || true
    HAS_DARK=$(grep -c 'prefers-color-scheme: dark' "$file" 2>/dev/null) || true
    if [[ "$HAS_LIGHT" -eq 0 || "$HAS_DARK" -eq 0 ]]; then
      fail "$(basename "$file") missing light/dark theme-color variants"
      THEME_OK=false
    fi
  fi
done
if $THEME_OK; then
  pass "Theme color includes light and dark variants"
fi

# ── 11. hreflang x-default ─────────────────────────────────────────
echo "11. hreflang x-default"
HREF_OK=true
for file in "${FILES[@]}"; do
  HAS_HREFLANG=$(grep -c 'hreflang' "$file" 2>/dev/null) || true
  HAS_XDEFAULT=$(grep -c 'x-default' "$file" 2>/dev/null) || true
  if [[ "$HAS_HREFLANG" -gt 0 && "$HAS_XDEFAULT" -eq 0 ]]; then
    fail "$(basename "$file") has hreflang tags but no x-default"
    HREF_OK=false
  fi
done
if $HREF_OK; then
  pass "hreflang includes x-default where alternates exist"
fi

# ── 12. Robots allows indexing ─────────────────────────────────────
echo "12. Robots allows indexing"
ROBOTS_OK=true
for file in "${FILES[@]}"; do
  if grep -q 'noindex' "$file" 2>/dev/null; then
    fail "$(basename "$file") has noindex — remove unless intentional"
    ROBOTS_OK=false
  fi
done
if $ROBOTS_OK; then
  pass "Robots allows indexing"
fi

# ── Summary ─────────────────────────────────────────────────────────
summary_and_exit
