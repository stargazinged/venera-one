import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  /// Active security-scoped URL for the persisted local comics directory bookmark.
  private var localPathSecuredURL: URL?
  /// Active transient security-scoped URLs opened via NSOpenPanel (keyed by standardized path).
  private var transientSecuredURLs: [String: URL] = [:]
  private static let localPathBookmarkKey = "venera.localPathBookmark"

  override func applicationDidFinishLaunching(_ notification: Notification) {
      let controller: FlutterViewController = mainFlutterWindow?.contentViewController as! FlutterViewController
      let methodChannel = FlutterMethodChannel(name: "venera/method_channel", binaryMessenger: controller.engine.binaryMessenger)

      // Restore access to previously chosen local comic path as early as possible.
      _ = self.restoreLocalPathBookmark()

      methodChannel.setMethodCallHandler { (call, result) in
        switch call.method {
        case "getProxy":
            if let proxySettings = CFNetworkCopySystemProxySettings()?.takeUnretainedValue() as NSDictionary? {
                if (proxySettings[kCFNetworkProxiesHTTPEnable] as? NSNumber)?.intValue == 1,
                   let httpProxy = proxySettings[kCFNetworkProxiesHTTPProxy] as? String,
                   !httpProxy.isEmpty,
                   let httpPort = proxySettings[kCFNetworkProxiesHTTPPort] as? NSNumber {
                    result("\(httpProxy):\(httpPort.intValue)")
                } else if (proxySettings[kCFNetworkProxiesHTTPSEnable] as? NSNumber)?.intValue == 1,
                          let httpsProxy = proxySettings[kCFNetworkProxiesHTTPSProxy] as? String,
                          !httpsProxy.isEmpty,
                          let httpsPort = proxySettings[kCFNetworkProxiesHTTPSPort] as? NSNumber {
                    result("\(httpsProxy):\(httpsPort.intValue)")
                } else if (proxySettings[kCFNetworkProxiesSOCKSEnable] as? NSNumber)?.intValue == 1,
                          let socksProxy = proxySettings[kCFNetworkProxiesSOCKSProxy] as? String,
                          !socksProxy.isEmpty,
                          let socksPort = proxySettings[kCFNetworkProxiesSOCKSPort] as? NSNumber {
                    result("socks5://\(socksProxy):\(socksPort.intValue)")
                } else {
                    result("")
                }
            } else {
                result("")
            }
        case "getDirectoryPath":
          self.getDirectoryPath(result: result)
        case "stopAccessingSecurityScopedResource":
          if let path = call.arguments as? String {
            self.stopAccessingTransientResource(path: path)
          } else {
            self.stopAllTransientResources()
          }
          result(nil)
        case "saveLocalPathBookmark":
          guard let path = call.arguments as? String else {
            result(false)
            return
          }
          result(self.saveLocalPathBookmark(path: path))
        case "restoreLocalPathBookmark":
          result(self.restoreLocalPathBookmark())
        case "clearLocalPathBookmark":
          self.clearLocalPathBookmark()
          result(nil)
        default:
          result(FlutterMethodNotImplemented)
        }
      }

      let clipboardChannel = FlutterMethodChannel(name: "venera/clipboard", binaryMessenger: controller.engine.binaryMessenger)

      clipboardChannel.setMethodCallHandler { (call, result) in
        switch call.method {
        case "writeImageToClipboard":
          guard let arguments = call.arguments as? [String: Any],
            let data = arguments["data"] as? FlutterStandardTypedData else {
            result(FlutterError(code: "INVALID_ARGUMENTS", message: "Invalid arguments", details: nil))
            return
          }

          guard let image = NSImage(data: data.data) else {
            result(FlutterError(code: "INVALID_IMAGE", message: "Could not create image from data", details: nil))
            return
          }

          let pasteboard = NSPasteboard.general
          pasteboard.clearContents()
          pasteboard.writeObjects([image])
          result(true)
        default:
          result(FlutterMethodNotImplemented)
        }
      }
    }

  func getDirectoryPath(result flutterResult: @escaping FlutterResult) {
      let openPanel = NSOpenPanel()
      openPanel.canChooseDirectories = true
      openPanel.canChooseFiles = false
      openPanel.allowsMultipleSelection = false

      openPanel.begin { [weak self] (response) in
          guard let self = self else {
              flutterResult(nil)
              return
          }
          if response == .OK {
              guard let url = openPanel.urls.first else {
                  flutterResult(nil)
                  return
              }
              if !url.startAccessingSecurityScopedResource() {
                  flutterResult(nil)
                  return
              }
              let key = url.standardizedFileURL.path
              if let previous = self.transientSecuredURLs.removeValue(forKey: key) {
                  previous.stopAccessingSecurityScopedResource()
              }
              self.transientSecuredURLs[key] = url
              flutterResult(url.path)
          } else {
              flutterResult(nil)
          }
      }
  }

  private func stopAccessingTransientResource(path: String) {
      let key = URL(fileURLWithPath: path).standardizedFileURL.path
      if let url = transientSecuredURLs.removeValue(forKey: key) {
          url.stopAccessingSecurityScopedResource()
      }
  }

  private func stopAllTransientResources() {
      for url in transientSecuredURLs.values {
          url.stopAccessingSecurityScopedResource()
      }
      transientSecuredURLs.removeAll()
  }

  @discardableResult
  private func saveLocalPathBookmark(path: String) -> Bool {
      let key = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
      let transientURL = transientSecuredURLs.removeValue(forKey: key)
      let url = transientURL ?? URL(fileURLWithPath: path, isDirectory: true)
      if !saveBookmarkData(for: url) {
          if let transientURL = transientURL {
              transientSecuredURLs[key] = transientURL
          }
          return false
      }
      if let previous = localPathSecuredURL {
          if previous.standardizedFileURL.path != key {
              previous.stopAccessingSecurityScopedResource()
              localPathSecuredURL = nil
          } else if transientURL != nil {
              previous.stopAccessingSecurityScopedResource()
              localPathSecuredURL = nil
          }
      }
      if let transientURL = transientURL {
          localPathSecuredURL = transientURL
      } else if localPathSecuredURL == nil {
          if url.startAccessingSecurityScopedResource() {
              localPathSecuredURL = url
          }
      }
      return true
  }

  @discardableResult
  private func saveBookmarkData(for url: URL) -> Bool {
      do {
          let data = try url.bookmarkData(
              options: [.withSecurityScope],
              includingResourceValuesForKeys: nil,
              relativeTo: nil
          )
          UserDefaults.standard.set(data, forKey: Self.localPathBookmarkKey)
          return true
      } catch {
          NSLog("venera: failed to save security-scoped bookmark: \(error)")
          return false
      }
  }

  /// Restore sandbox access for the saved local comics directory.
  /// Returns the restored absolute path, or nil if none / failed.
  @discardableResult
  private func restoreLocalPathBookmark() -> String? {
      guard let data = UserDefaults.standard.data(forKey: Self.localPathBookmarkKey) else {
          return nil
      }
      do {
          var isStale = false
          let url = try URL(
              resolvingBookmarkData: data,
              options: [.withSecurityScope],
              relativeTo: nil,
              bookmarkDataIsStale: &isStale
          )
          let key = url.standardizedFileURL.path
          if let existing = localPathSecuredURL,
             existing.standardizedFileURL.path == key,
             !isStale {
              return existing.path
          }
          if !url.startAccessingSecurityScopedResource() {
              NSLog("venera: startAccessingSecurityScopedResource failed for \(url.path)")
              return nil
          }
          localPathSecuredURL?.stopAccessingSecurityScopedResource()
          localPathSecuredURL = url
          if let transient = transientSecuredURLs.removeValue(forKey: key) {
              transient.stopAccessingSecurityScopedResource()
          }
          if isStale {
              _ = saveBookmarkData(for: url)
          }
          return url.path
      } catch {
          NSLog("venera: failed to restore security-scoped bookmark: \(error)")
          return nil
      }
  }

  private func clearLocalPathBookmark() {
      localPathSecuredURL?.stopAccessingSecurityScopedResource()
      localPathSecuredURL = nil
      UserDefaults.standard.removeObject(forKey: Self.localPathBookmarkKey)
  }

  override func applicationWillTerminate(_ notification: Notification) {
      localPathSecuredURL?.stopAccessingSecurityScopedResource()
      localPathSecuredURL = nil
      stopAllTransientResources()
      super.applicationWillTerminate(notification)
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
