#!/bin/sh
# Installs the secret-scanning pre-commit hook (plan 17). Run once after cloning:
#   scripts/install-hooks.sh
set -eu

root=$(git rev-parse --show-toplevel)
hooks=$(git rev-parse --git-path hooks)
case "$hooks" in /*) ;; *) hooks="$root/$hooks" ;; esac
mkdir -p "$hooks"
hook="$hooks/pre-commit"

if [ -e "$hook" ] && ! grep -q 'check-secrets.sh' "$hook"; then
    echo "A different pre-commit hook already exists at $hook; add this line to it yourself:" >&2
    echo '  "$(git rev-parse --show-toplevel)/scripts/check-secrets.sh" --staged' >&2
    exit 1
fi

cat > "$hook" <<'HOOK'
#!/bin/sh
# Installed by scripts/install-hooks.sh: refuse commits that contain API keys or tokens.
exec "$(git rev-parse --show-toplevel)/scripts/check-secrets.sh" --staged
HOOK
chmod +x "$hook"
echo "installed $hook"
