# Designer Workbench modules

Shared native SwiftUI/AppKit modules for the local Designer Notch fork.

- `IslandCore`: shelf ownership/limits, shortcut persistence, single-writer lock, metadata-only Codex protocol, optional sanitized hook inbox.
- `WorkbenchKit`: UI, bounded raster thumbnails, copy-only drag representations, system screenshot workflow, application shortcuts and read-only process transport.
- `DesignerIsland`: secondary standalone shell for module debugging. The main integrated app is the parent repository's `DesignerNotch` target.
- `Integrations/codex-hooks`: optional, uninstalled local lifecycle-event bridge. Building the app never installs hooks or changes Codex configuration.

Run tests from this directory:

```sh
swift test
```

For the main app, run `../scripts/build-designer-app.sh release`. See the parent [Designer Notch guide](../DESIGNER_NOTCH.md).

The repository's existing LICENSE applies. Preserve the upstream notices when distributing the integrated target.
