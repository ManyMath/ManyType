#!/usr/bin/env bash
# Capture the ManyType.com showcase screenshots into site/assets/shots/.
#
#   apps/ManyType.com/tool/capture_showcase.sh [--only desktop|web|phone]...
#                                              [--no-build]
#
# With no --only, every platform is captured; repeat --only to pick several.
# Each platform writes only its own files, so one can be refreshed alone:
#
#   desktop  desktop-{light,dark}.png and desktop-2-{light,dark}.png,
#            1152x720 at scale 2 (2304x1440), from the native Linux build
#            under Xvfb with GDK_SCALE=2
#   web      web-{light,dark}.png, 1152x720 at scale 2 (2304x1440), from the
#            web build in Chrome
#   phone    phone-{light,dark}.png and phone-2-{light,dark}.png, 390x844 CSS
#            pixels at scale 2 (780x1688), from the web build in Chrome with a
#            touch viewport
#
# Every view shows the app's own demo workspace, opened with "Explore demo
# workspace" in a fresh profile: invented projects, books and notes, no real
# people or data, and no requests off the machine. Afterwards run
# `python3 apps/ManyType.com/tool/showcase.py apps/ManyType.com/site` to
# update the page, and look at the images before committing them.
#
# Needs: Flutter (FLUTTER, default `flutter`; extra build flags such as
# --no-pub in FLUTTER_BUILD_ARGS), the Linux desktop toolchain, xvfb-run and
# xdotool for desktop; python3, Node.js with `playwright` on NODE_PATH and
# Google Chrome for web and phone.
#
# Environment:
#   SHOWCASE_DISPLAY  X display number for Xvfb (default: the first free one)
#   SHOWCASE_PORT     local port for serving the web build (default 8647)
#   --no-build        reuse the existing builds instead of rebuilding
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
site_root="$(cd "$script_dir/.." && pwd)"
repo_root="$(cd "$site_root/../.." && pwd)"
app_dir="$repo_root/apps/ManyType"
shots_dir="$site_root/site/assets/shots"
work_dir="$site_root/build/showcase"
flutter="${FLUTTER:-flutter}"
read -r -a build_args <<<"${FLUTTER_BUILD_ARGS:-}"

platforms=()
build=1
while (($#)); do
  case "$1" in
    --only)
      case "${2:-}" in
        desktop | web | phone) platforms+=("$2") ;;
        *) echo "--only takes desktop, web or phone" >&2; exit 2 ;;
      esac
      shift 2
      ;;
    --no-build) build=0; shift ;;
    -h | --help) sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
((${#platforms[@]})) || platforms=(desktop web phone)
wants() { [[ " ${platforms[*]} " == *" $1 "* ]]; }

mkdir -p "$shots_dir" "$work_dir"

# The views. Desktop: the self-hosting project and a meeting note made from
# a template. Web: the Projects collection. Phone: Start here and a project
# with a checklist.
desktop_views="desktop=Run my own sync server;desktop-2=Weekly check-in"

capture_desktop() {
  local bundle="$app_dir/build/linux/x64/profile/bundle/manytype"
  if ((build)); then
    (cd "$app_dir" && "$flutter" build linux --profile "${build_args[@]}" \
      -t tool/showcase_desktop.dart)
  fi
  test -x "$bundle" || { echo "missing desktop build: $bundle" >&2; exit 1; }

  local run_dir="$work_dir/desktop"
  rm -rf "$run_dir"
  mkdir -p "$run_dir/home" "$run_dir/data" "$run_dir/out"
  local display_args=(-a)
  [[ -n "${SHOWCASE_DISPLAY:-}" ]] && display_args=(-n "$SHOWCASE_DISPLAY")

  # A private HOME and no session bus: the app sees no real profile,
  # keyring or desktop settings. GDK_SCALE=2 makes the window render at
  # scale 2; the driver inside the build waits for a 1152x720 window at that
  # scale, which xdotool sets once the window appears. The X pointer is
  # parked on the header, so it hovers nothing in the page.
  env -u DBUS_SESSION_BUS_ADDRESS -u WAYLAND_DISPLAY \
    HOME="$run_dir/home" XDG_CONFIG_HOME="$run_dir/home/.config" \
    XDG_DATA_HOME="$run_dir/home/.local/share" \
    XDG_CACHE_HOME="$run_dir/home/.cache" GDK_BACKEND=x11 GDK_SCALE=2 \
    SHOWCASE_SIZE=1152x720 SHOWCASE_SCALE=2 \
    SHOWCASE_OUT="$run_dir/out" SHOWCASE_DATA="$run_dir/data" \
    SHOWCASE_VIEWS="$desktop_views" \
    xvfb-run "${display_args[@]}" -s "-screen 0 2304x1440x24" \
    bash -c '
      "$1" >"$2/app.log" 2>&1 &
      app=$!
      window=$(timeout 60 xdotool search --sync --name "^ManyType$" | head -1)
      xdotool windowsize "$window" 2304 1440
      xdotool mousemove 1152 56
      status=0
      timeout 300 tail --pid="$app" -f /dev/null || status=$?
      if kill -0 "$app" 2>/dev/null; then kill "$app"; status=1; fi
      wait "$app" || status=$?
      exit "$status"
    ' capture "$bundle" "$run_dir" || {
    echo "desktop capture failed; see $run_dir/app.log" >&2
    exit 1
  }
  for shot in desktop desktop-2; do
    for theme in light dark; do
      cp "$run_dir/out/$shot-$theme.png" "$shots_dir/$shot-$theme.png"
    done
  done
  echo "captured desktop shots"
}

# The static server for the web build. Stopped on return and on any exit,
# including a failed capture under set -e, which skips RETURN traps.
server_pid=""
stop_server() {
  if [[ -n "$server_pid" ]]; then
    kill "$server_pid" 2>/dev/null || true
    wait "$server_pid" 2>/dev/null || true
    server_pid=""
  fi
}
trap stop_server EXIT

capture_browser() {
  local dist="$site_root/build/dist"
  if ((build)) && [[ -z "${built_web:-}" ]]; then
    "$script_dir/build_web.sh"
    built_web=1
  fi
  test -s "$dist/home/index.html" || { echo "missing web build: $dist" >&2; exit 1; }
  local port="${SHOWCASE_PORT:-8647}"
  python3 -m http.server "$port" --bind 127.0.0.1 --directory "$dist" \
    >"$work_dir/http.log" 2>&1 &
  server_pid=$!
  for _ in $(seq 50); do
    curl --silent --fail "http://127.0.0.1:$port/home/" >/dev/null && break
    sleep 0.2
  done
  node "$script_dir/capture_showcase.js" "$1" "http://127.0.0.1:$port" \
    "$shots_dir" "$work_dir/logs"
  stop_server
}

wants desktop && capture_desktop
wants web && capture_browser web
wants phone && capture_browser phone
echo "shots in $shots_dir"
