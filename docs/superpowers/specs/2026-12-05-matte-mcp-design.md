# Matte MCP server: design

Date: 2026-12-05. Status: draft for Geoff's approval.

## Intent

Let the coding agents on Geoff's Macs (Claude Code sessions and similar MCP clients) build and edit Matte screenshot sets. An agent should be able to take simulator captures, make a `.shotset` project, write captions, pick a look, check its own work by looking at rendered previews, and export the PNG set. Today an agent can only do this through the test harness environment variables (`SB_*` in `README.md`) or by driving the GUI with computer use. Both are slow and fragile.

## Goals

- An MCP server that works on `.shotset` files without the GUI, and that agents add with one `claude mcp add` line.
- Tools that cover the work an agent does in a screenshot pass: create a project, add and order shots, set captions and per-shot options, set style, apply a look, vary or reset layouts, preview, validate, export.
- Previews come back as MCP image content, so the agent can see the result and adjust.
- Every write goes through the same validation as opening a file in Matte, so an agent cannot save a project that Matte cannot open. The tools also reject bad input that the file decoder would only repair silently (see Input checks).
- Projects an agent makes open in Matte as normal, so Geoff can finish them by hand.

## Non-goals

- Driving a Matte window that is open. Agents edit files, not live windows. (Option B in Approaches; a later chapter if it turns out to matter.)
- Network access from other machines. The server is local stdio only.
- New rendering features or new style options. The server exposes what the model already has.
- Undo history. Agents work on copies or accept last-writer-wins.

## Anti-goals

- A second copy of the model or the renderer. The server must call the same `ShotDocument`, `SetStyle`, `Shot`, `Look`, `ShotRenderer`, and `SetExporter` code as the app, so a preview from the server matches the app pixel for pixel.
- A large refactor of the package to get there.
- Writing to a project's original file in `Dev Workstation` during tests. Tests use temporary copies.

## Constraints

- Swift package, macOS 14, Swift 6, no third-party dependencies today. Keep it that way.
- `ShotRenderer` and `SetExporter` are `@MainActor` and draw with AppKit (`NSFont`, `NSAttributedString`, `NSBitmapImageRep`). This already works without a running `NSApplication`: `SampleRenderTests` renders full sets in the test process.
- `ShotDocument.decode` enforces the file rules: version range, at most 10 shots, unique IDs, `imageScale` in 0.5...1, valid colors, every image decodable.
- The app is a `DocumentGroup` with `FileDocument`. Matte keeps no open-document state that the server could share.
- `scripts/build-app.sh` builds `build/Matte.app`. Geoff runs `/Applications/Matte.app`, updated only with `ditto`.

## Approaches

1. **Same binary, `--mcp` mode (chosen, Claude's call).** Replace the `@main` on `ScreenshotBuilderApp` with a small entry point. With `--mcp` in the arguments it runs the stdio server loop; otherwise it calls `ScreenshotBuilderApp.main()`. Agents run `/Applications/Matte.app/Contents/MacOS/ScreenshotBuilder --mcp`. No package restructure, no access-control changes, and the server always matches the installed app. Trade-off: the server code ships inside the app binary, and a stdio process is the GUI executable started without an app run loop.
2. **Separate `matte-mcp` executable on a `MatteCore` library.** Move `Model/` and `Rendering/` into a library target used by the app, the server, and the tests. Cleaner separation, but `executableTarget` code is `internal`, so most model and renderer types and members must become `public`. That is a wide, noisy diff across about 3,600 lines for no user-visible gain.
3. **Live server inside the running app (option B).** Local HTTP MCP in the app process that edits open windows. Needs a bridge into each window's document binding and undo manager, an auth token, and edit-conflict rules. Several sessions; touches shared editor code. Not now.

Geoff picked the headless direction (1 or 2) on 2026-12-05. Choosing 1 over 2 is Claude's call, for the smaller diff.

## Design

### Process and transport

- New folder `Sources/ScreenshotBuilder/MCP/`. The entry point (`Main.swift` or similar) checks `CommandLine.arguments.contains("--mcp")`.
- MCP over stdio: newline-delimited JSON-RPC 2.0 on stdin and stdout. Logs go to stderr only; nothing else may write to stdout.
- Hand-rolled, no SDK (Claude's call, to keep zero dependencies). It needs `initialize`, `notifications/initialized`, `tools/list`, `tools/call`, and `ping`. The builder checks the current MCP specification for the protocol version string and the exact `initialize` and content shapes before writing them.
- The server is `@MainActor` and handles one request at a time, in order. Rendering is fast enough that a serial loop is fine.

### Stateless file model

Every tool takes `project`, an absolute path to a `.shotset` file. Each call reads the file, decodes it with `ShotDocument.decode`, applies the change, encodes it, decodes the encoded bytes again as a check, and writes atomically. The server keeps no open-project state, so several agents and Matte itself can all use it without a session to manage. Concurrent writers are last-writer-wins (Claude's call; see Open questions).

Shots are addressed by 1-based `shot` index (what agents and Geoff see in the filmstrip). Tool results always return the shot list with each shot's `id`, so a `companion` can be set by ID.

### Tools

Enum-valued arguments carry a JSON Schema `enum` built from the Swift `CaseIterable` raw values, so `tools/list` alone tells an agent the valid values. Unknown keys and bad values return a tool error that names the field and lists the valid values.

| Tool | Arguments | Does |
|---|---|---|
| `create_project` | `project`, `images` (absolute paths, 1–10), optional `preset`, `landscape`, `look` | Makes a new project. Fails if `project` exists. Imports images with `Shot.importing`, PNG and JPEG only, as the app's importer does. |
| `get_project` | `project` | Returns the style, and for each shot its index, `id`, name, capture pixel size, captions, per-shot options, effective composition, and its `warnings` and `blocking` issues. No image data. |
| `add_shots` | `project`, `images`, optional `at` | Inserts shots. Fails past 10. |
| `move_shot` | `project`, `shot`, `to` | Reorders. |
| `remove_shot` | `project`, `shot` | Removes one shot. Clears any `companion` that pointed at it. |
| `replace_image` | `project`, `shot`, `image` | Swaps the capture, keeps captions and options. |
| `update_shot` | `project`, `shot`, then any of: `headline`, `subtitle`, `accents`, `badge`, `stat`, `eyebrow`, `composition` (or `"set"` to follow the set), `arrangement`, `companion`, `calloutRegion`, `calloutMarker`, `lensStyle`, `calloutRect`, `macFit`, `macCropPosition` | Partial update; omitted fields stay. Runs `Shot.validate()`. |
| `update_style` | `project`, then any of: `preset`, `landscape`, `layout`, `composition`, `font`, `weight`, `textSize`, `alignment`, `theme` (by name), `background` (`kind`, hex `colors`, `angle`), `foreground`, `accent` (hex), `imageScale`, `frameStyle`, `finish`, `shadow`, `spanSet`, `grain`, `decor` (`eyebrow`, `appName`, `monoEyebrow`, `rule`, `shapes`), `backdrop` (`kind`, `hueShift`) | Partial update of `SetStyle`. `theme` and explicit colors in one call is an error. |
| `apply_look` | `project`, `look` | Calls `ShotDocument.apply(_:)`. |
| `set_layout_mix` | `project`, `mode` (`vary` or `uniform`) | Calls `varyLayouts()` or `makeUniform()`. |
| `render_preview` | `project`, optional `shot`, optional `maxDimension` | With `shot`: one image, longest side `maxDimension` (default 1200, max 2868). Without: a contact sheet of the whole set, whose longest side overall is `maxDimension` (default 2000, max 4000), so ten tiles stay a reasonable size for MCP clients. Returns MCP image content (PNG, base64) plus a text line with each shot's issues. Writes nothing. |
| `export` | `project`, `folder` | Calls `SetExporter.export`. Returns the new folder path and file names, or the blocking issues. |

### Input checks

`ShotDocument.decode` and `Shot.validate()` repair some bad values silently: they drop an unusable `calloutRect` (a Custom region goes back to Auto) and reset a non-finite `macCropPosition`. Decoding again after a write therefore does not catch bad shot input. The handlers check input before they touch the model and return an error instead:

- `calloutRect`: finite, width and height at least 0.01, inside the unit square (the same test as `Shot.isUsableCalloutRect`). Setting `calloutRect` also sets `calloutRegion` to Custom, because the renderer uses the rect only for a Custom region.
- `macCropPosition`: finite and in 0...1.
- `imageScale`: in 0.5...1. Hex colors: `#RRGGBB`.
- `companion`: the ID of another shot in the project.
- `shot`, `to`, `at`: in range.

`Shot.validate()` still runs after the change, as a backstop.

Every mutating tool returns the same summary as `get_project`, so the agent sees issues after each change without a second call.

Previews pass the same `position`, `captionBand`, and `companion` that `SetExporter` passes, so a preview matches the export. Move the contact-sheet helper out of `SampleRenderTests.swift` into shared code so the server and the tests use one copy.

### Setup for agents

Document in `README.md`:

```bash
claude mcp add --scope user matte -- /Applications/Matte.app/Contents/MacOS/ScreenshotBuilder --mcp
```

The installed copy updates only when Geoff runs `ditto`, so agents get a stable server. A dev session can point at `build/Matte.app` instead.

### Open files

If Geoff has a project open in Matte while an agent writes it, macOS document handling should notice the change on disk. Assumption, not verified: it reloads or shows a conflict and does not overwrite silently. The plan includes one manual check of this. Until it is checked, the README tells agents to work on projects Geoff does not have open.

If the check shows a silent overwrite in either direction, v1 still ships with the README warning only (Claude's call: detecting an open document from another process needs file coordination or `lsof`, which is extra design and tests). Record the result in `DECISIONS.md`. A refusal to write open files becomes a follow-up only if it causes a real loss.

## Testing

- Unit tests call the tool handlers directly (no stdio) on temporary copies: create, update, reorder, remove with a companion, limits (11th shot, bad enum, bad hex, out-of-range `imageScale`), and that every written file decodes with `ShotDocument.decode`.
- One test pipes a scripted `initialize` → `tools/list` → `tools/call get_project` session through the JSON-RPC loop and checks the replies.
- One check that `render_preview` for a shot matches the export PNG for that shot at the same size.
- Manual: add the server to a Claude Code session, build a three-shot set from simulator captures, open the result in Matte.

## Left to the builder

- File layout inside `MCP/`, the JSON-RPC types, and the schema generation.
- Exact error wording, in the app's existing style.
- How the contact sheet lays out tiles.
- Whether `get_project` includes the list of finishes for the current device.

## Open questions for Geoff

None blocking. Claude's calls to check while reading: same-binary `--mcp` mode over a separate executable; no SDK; stateless last-writer-wins; 1-based shot indexes; no backups before writes; README warning only for open files, even if the manual check fails; contact sheet capped at 2000 px by default; PNG and JPEG only.

A fresh reviewer read this design against the code on 2026-12-05. Its points are folded in: input checks, the preview size limit, the import formats, and the open-file fallback.
