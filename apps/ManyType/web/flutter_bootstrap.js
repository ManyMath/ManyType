{{flutter_js}}
{{flutter_build_config}}

// CanvasKit loads from the build's own canvaskit/ directory. The bundled
// Roboto covers the app's own text, so startup stays on this origin.
// fontFallbackBaseUrl is left at the engine's default on purpose: pages can
// hold any script or emoji a person types, and the engine fetches the Noto
// font for a character no bundled font has. Pointing it at this origin
// would draw those characters as empty boxes.
_flutter.loader.load({
  config: {
    canvasKitBaseUrl: "canvaskit/",
  },
});
