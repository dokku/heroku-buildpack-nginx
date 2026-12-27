#!/usr/bin/env bats

setup() {
  REPO_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  # shellcheck source=conf/nginx-configure-flags
  source "$REPO_DIR/conf/nginx-configure-flags"

  TEST_DIR="$(mktemp -d)"
  BUILD_DIR="$TEST_DIR/build"
  CACHE_DIR="$TEST_DIR/cache"
  export FIXTURE_DIR="$TEST_DIR/fixtures"
  mkdir -p "$BUILD_DIR" "$CACHE_DIR" "$FIXTURE_DIR" "$TEST_DIR/stubs"
  echo "hello" >"$BUILD_DIR/index.html"

  stub_curl
  create_source_tarballs
  export PATH="$TEST_DIR/stubs:$PATH"
}

teardown() {
  rm -rf "$TEST_DIR"
}

# logs requested urls and serves files from FIXTURE_DIR, failing like a 404 when a file is missing
stub_curl() {
  cat >"$TEST_DIR/stubs/curl" <<'STUB'
#!/usr/bin/env bash
while [[ $# -gt 0 ]]; do
  case "$1" in
    -o)
      output="$2"
      shift
      ;;
    http*) url="$1" ;;
  esac
  shift
done
echo "$url" >>"$FIXTURE_DIR/requests"
case "$url" in
  *sigil*) echo "sigil" >"$output" ;;
  *) cp "$FIXTURE_DIR/$(basename "$url")" "$output" || exit 22 ;;
esac
STUB
  chmod +x "$TEST_DIR/stubs/curl"
}

# source tarballs whose build installs a working nginx binary labelled "compiled"
create_source_tarballs() {
  local src="$TEST_DIR/src"
  mkdir -p "$src/nginx-$NGINX_VERSION" "$src/pcre2-$PCRE_VERSION" "$src/zlib-$ZLIB_VERSION"
  working_nginx "$src/nginx-$NGINX_VERSION/nginx" compiled
  cat >"$src/nginx-$NGINX_VERSION/configure" <<'CONFIGURE'
#!/usr/bin/env bash
mkdir -p objs
echo "CFLAGS = -O " >objs/Makefile
printf 'all:\n\t@true\ninstall:\n\tcp nginx "%s/nginx"\n' "${1#--prefix=}" >Makefile
CONFIGURE
  chmod +x "$src/nginx-$NGINX_VERSION/configure"
  tar czf "$FIXTURE_DIR/nginx-$NGINX_VERSION.tar.gz" -C "$src" "nginx-$NGINX_VERSION"
  tar czf "$FIXTURE_DIR/pcre2-$PCRE_VERSION.tar.gz" -C "$src" "pcre2-$PCRE_VERSION"
  tar czf "$FIXTURE_DIR/v$ZLIB_VERSION.tar.gz" -C "$src" "zlib-$ZLIB_VERSION"
}

# working_nginx <path> <label>
working_nginx() {
  printf '#!/usr/bin/env bash\necho "%s"\n' "$2" >"$1"
  chmod +x "$1"
}

# crashing_nginx <path>
crashing_nginx() {
  printf '#!/usr/bin/env bash\nkill -ILL $$\n' >"$1"
  chmod +x "$1"
}

# cache_nginx <marker>
cache_nginx() {
  mkdir -p "$CACHE_DIR/bin"
  working_nginx "$CACHE_DIR/bin/nginx" cached
  [[ -z "$1" ]] || echo "$1" >"$CACHE_DIR/bin/.nginx-version"
}

compile() {
  run "$REPO_DIR/bin/compile" "$BUILD_DIR" "$CACHE_DIR"
  echo "$output"
  [ "$status" -eq 0 ]
}

# assert_nginx <label>: the installed and cached binaries both carry the label and current marker
assert_nginx() {
  [ "$("$BUILD_DIR/nginx/nginx")" = "$1" ]
  [ "$("$CACHE_DIR/bin/nginx")" = "$1" ]
  [ "$(cat "$CACHE_DIR/bin/.nginx-version")" = "$NGINX_BUILD" ]
}

@test "downloads the precompiled binary for the current build" {
  working_nginx "$FIXTURE_DIR/nginx-$NGINX_BUILD-linux-amd64" downloaded
  compile
  assert_nginx downloaded
  grep -q "/releases/latest/download/nginx-$NGINX_VERSION-$NGINX_BUILD_REVISION-linux-amd64$" "$FIXTURE_DIR/requests"
}

@test "reuses a working cached binary from the current build" {
  cache_nginx "$NGINX_BUILD"
  compile
  assert_nginx cached
  run grep nginx "$FIXTURE_DIR/requests"
  [ "$status" -eq 1 ]
}

@test "replaces a cached binary marked with only the nginx version" {
  cache_nginx "$NGINX_VERSION"
  working_nginx "$FIXTURE_DIR/nginx-$NGINX_BUILD-linux-amd64" downloaded
  compile
  assert_nginx downloaded
}

@test "replaces a cached binary without a version marker" {
  cache_nginx ""
  working_nginx "$FIXTURE_DIR/nginx-$NGINX_BUILD-linux-amd64" downloaded
  compile
  assert_nginx downloaded
}

@test "replaces a cached binary that crashes on this host" {
  cache_nginx "$NGINX_BUILD"
  crashing_nginx "$CACHE_DIR/bin/nginx"
  working_nginx "$FIXTURE_DIR/nginx-$NGINX_BUILD-linux-amd64" downloaded
  compile
  assert_nginx downloaded
  [[ "$output" == *"does not run on this host, rebuilding"* ]]
  [[ "$output" != *"Illegal instruction"* ]]
}

@test "compiles from source when the precompiled binary crashes on this host" {
  crashing_nginx "$FIXTURE_DIR/nginx-$NGINX_BUILD-linux-amd64"
  compile
  assert_nginx compiled
  [[ "$output" == *"does not run on this host, ignoring"* ]]
  [[ "$output" != *"Illegal instruction"* ]]
}

@test "compiles from source when the precompiled binary is missing" {
  compile
  assert_nginx compiled
}
