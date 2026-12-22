# ManyType.com

ManyType.com packages its website and app in one static distribution:

- `/` is the public ManyType ecosystem site.
- `/home/` is the ManyType Flutter application.

The site shows the app on the desktop, on the web and on a phone, in light
and dark screenshots of the ManyType demo workspace; see "Screenshots" below.
The application build stays self-contained and serves its Drift worker and
SQLite WebAssembly runtime beneath `/home/`.

## Build and verify

Building requires Flutter. The `manyui`, `manyui_hooks`, and `manyui_riverpod`
packages are fetched by `flutter pub get` from a pinned commit of ManyUI on
the ManyMath Gitea, so the build needs SSH read access there; see the root
`pubspec.yaml`.

From the ManyType repository root, build the Flutter application with a
`/home/` base path, compose both routes, and verify the resulting static files:

```sh
./apps/ManyType.com/tool/build_web.sh
./apps/ManyType.com/tool/verify_web_dist.sh
```

The build disables Flutter's service worker and assembles the complete static
distribution at `apps/ManyType.com/build/dist`. The routes are:

- `/` serves the product site from `apps/ManyType.com/site`.
- `/home/` serves the Flutter application and its Drift worker and SQLite WASM
  runtime.

To preview the build locally:

```sh
python3 -m http.server 8080 --directory apps/ManyType.com/build/dist
```

Open `http://127.0.0.1:8080/` for the public site and
`http://127.0.0.1:8080/home/` for the application.

## Screenshots

`tool/capture_showcase.sh` captures every screenshot the site uses into
`site/assets/shots/`, then `tool/showcase.py` writes the hero and platforms
markup into `site/index.html` from `site/showcase.json`. It also writes the
header's GitHub link and the open source band from `site/opensource.json`,
and the family list from its own table:

```sh
./apps/ManyType.com/tool/capture_showcase.sh                 # every platform
./apps/ManyType.com/tool/capture_showcase.sh --only desktop  # one platform
python3 apps/ManyType.com/tool/showcase.py apps/ManyType.com/site
```

`--only` takes `desktop`, `web` or `phone` and can be repeated; each platform
rewrites only its own files. `--no-build` reuses the existing builds.

| Platform | Files | Source | Views |
| --- | --- | --- | --- |
| desktop | `desktop-*`, `desktop-2-*` (1152x720 at 2x) | native Linux build under Xvfb, `GDK_SCALE=2` | Run my own sync server; Weekly check-in |
| web | `web-*` (1152x720 at 2x) | web build in Chrome | the Projects collection |
| phone | `phone-*`, `phone-2-*` (390x844 at 2x) | web build in Chrome with a touch viewport | Start here; Weekend on the coast |

Every view comes from the app's own demo workspace, opened with "Explore demo
workspace" in a fresh profile, so the content is invented and the same as
anyone sees on first run. No run makes a request off the machine.

- Desktop: the script builds `apps/ManyType/tool/showcase_desktop.dart` with
  `flutter build linux --profile`. That is the app with a small driver around
  it, which finds controls in the widget tree, clicks them with `xdotool`,
  opens each page, and writes PNGs of the window in both themes. It runs under `xvfb-run` with a private
  `HOME`, a throwaway account directory and no session bus, so it never
  touches a real profile or keyring. Needs the Linux desktop toolchain,
  `xvfb-run` and `xdotool`.
- Web and phone: the script serves `build/dist` on 127.0.0.1 (port 8647, or
  `SHOWCASE_PORT`) and runs `tool/capture_showcase.js` with Playwright
  through Google Chrome. Point `NODE_PATH` at a `node_modules` that has
  `playwright`; it is not a dependency of this repository.

`FLUTTER` picks the flutter command and `FLUTTER_BUILD_ARGS` adds build flags
(for example `--no-pub`); `SHOWCASE_DISPLAY` picks the Xvfb display number.
Look at the images before committing them, and keep the alt text in
`site/showcase.json` in step with what they show. `verify_web_dist.sh` runs
`showcase.py --check`, which fails when the page is out of date.

## Deployment requirements

Serve the distribution as static files. In particular:

- Do not rewrite missing JavaScript, worker, or WASM paths to an HTML entry point.
- Serve `.wasm` files as `application/wasm` and JavaScript workers as JavaScript.
- Keep the application at `/home/`; its base href and local database runtime
  paths are built for that location.
- Prefer cross-origin isolation headers when the host supports them so Drift
  can select the strongest available browser storage implementation.

The verification script checks the composed routes, file signatures, runtime
asset paths, and missing-asset behavior with a local static server.
