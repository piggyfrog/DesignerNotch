import WorkbenchKit

@main enum ChromeHostMain {
  @MainActor static func main() async { await DesignerNotchChromeHost.run() }
}
