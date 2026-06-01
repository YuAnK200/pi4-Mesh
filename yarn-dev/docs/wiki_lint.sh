#!/bin/bash
# wiki_lint.sh — Check wiki health and detect new raw sources
# Usage: ./docs/wiki_lint.sh

DOCS_DIR="$(cd "$(dirname "$0")" && pwd)"
RAW_DIR="$DOCS_DIR/raw"
WIKI_DIR="$DOCS_DIR/wiki"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

echo "=== Wiki Lint Report ==="
echo ""

# 1. Check for raw files without wiki source summaries
echo "--- Raw sources without wiki summaries ---"
missing=0
for f in $(find "$RAW_DIR" -name "*.md" -type f | sort); do
  base=$(basename "$f")
  if [ ! -f "$WIKI_DIR/sources/$base" ]; then
    echo -e "  ${RED}MISSING:${NC} $f"
    missing=$((missing+1))
  fi
done
if [ $missing -eq 0 ]; then
  echo -e "  ${GREEN}All covered${NC}"
else
  echo -e "  ${YELLOW}$missing files need ingestion${NC}"
fi
echo ""

# 2. Check for orphan wiki pages (no matching raw source)
echo "--- Wiki sources without matching raw ---"
orphans=0
for f in $(find "$WIKI_DIR/sources" -name "*.md" -type f | sort); do
  base=$(basename "$f")
  if [ ! -f "$RAW_DIR/specs/$base" ] && \
      [ ! -f "$RAW_DIR/guides/$base" ] && \
      [ ! -f "$RAW_DIR/design/$base" ] && \
      [ ! -f "$RAW_DIR/reports/$base" ] && \
      [ ! -f "$RAW_DIR/plans/$base" ]; then
    echo -e "  ${YELLOW}ORPHAN:${NC} $f"
    orphans=$((orphans+1))
  fi
done
if [ $orphans -eq 0 ]; then
  echo -e "  ${GREEN}No orphans${NC}"
fi
echo ""

# 3. Check for wiki pages missing frontmatter
echo "--- Wiki pages missing frontmatter ---"
bad_fm=0
for f in $(find "$WIKI_DIR" -name "*.md" -type f | sort); do
  first_line=$(head -1 "$f")
  if [ "$first_line" != "---" ]; then
    echo -e "  ${YELLOW}NO FRONTMATTER:${NC} $f"
    bad_fm=$((bad_fm+1))
  fi
done
if [ $bad_fm -eq 0 ]; then
  echo -e "  ${GREEN}All have frontmatter${NC}"
fi
echo ""

# 4. Check for broken [[links]] in wiki pages
echo "--- Broken [[links]] in wiki ---"
broken=0
for f in $(find "$WIKI_DIR" -name "*.md" -type f); do
  while IFS= read -r link; do
    target=$(echo "$link" | sed 's/\[\[//;s/\]\]//')
    # Check if target exists as a wiki page (any subdir)
    if ! find "$WIKI_DIR" -name "${target}.md" -type f | grep -q .; then
      echo -e "  ${RED}BROKEN LINK:${NC} [[${target}]] in $(basename $f)"
      broken=$((broken+1))
    fi
  done < <(grep -oP '\[\[[^\]]+\]\]' "$f" 2>/dev/null)
done
if [ $broken -eq 0 ]; then
  echo -e "  ${GREEN}No broken links${NC}"
else
  echo -e "  ${YELLOW}$broken broken links${NC}"
fi
echo ""

# 5. Summary
raw_total=$(find "$RAW_DIR" -name "*.md" -type f | wc -l)
wiki_total=$(find "$WIKI_DIR" -name "*.md" -type f | wc -l)
echo "=== Summary ==="
echo "Raw sources: $raw_total"
echo "Wiki pages: $wiki_total"
echo "Coverage: $(( (raw_total - missing) * 100 / raw_total ))%"

if [ $missing -gt 0 ]; then
  echo ""
  echo -e "${YELLOW}To ingest new files, run:${NC}"
  echo "  # The LLM agent will read AGENTS.md and ingest automatically"
fi
