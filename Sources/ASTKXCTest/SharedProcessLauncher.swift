import ASTK
import XCTest
#if os(macOS)
import AppKit
#endif

/// How `SharedProcessLauncher` delivers an apply URL to the app under test.
public struct ApplyURLOpener: Sendable {
	public let open: @MainActor @Sendable (XCUIApplication, URL) async throws -> Void

	public init(_ open: @escaping @MainActor @Sendable (XCUIApplication, URL) async throws -> Void) {
		self.open = open
	}

	/// `XCUIDevice.shared.system.open(url)`, after activating the app. The default on iOS: after in-app
	/// navigation, `XCUIApplication.open` often fails to deliver the URL.
	public static let system = ApplyURLOpener { app, url in
		app.activate()
		XCUIDevice.shared.system.open(url)
	}

	#if os(macOS)
	/// Opens the URL with `NSWorkspace` in the running app whose bundle identifier is given.
	///
	/// On macOS, `XCUIDevice.shared.system.open(_:)` waits on the state of every registered app, so one
	/// unresponsive background app ("Unable to update application state promptly for Application …") fails
	/// every test. Opening the URL in the running app's own bundle avoids that, and also never routes the
	/// URL to another installed copy of the app.
	public static func workspace(bundleIdentifier: String) -> ApplyURLOpener {
		ApplyURLOpener { _, url in
			guard let bundleURL = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
				.first?.bundleURL
			else {
				throw ApplyURLOpenerError.appNotRunning(bundleIdentifier)
			}
			let configuration = NSWorkspace.OpenConfiguration()
			configuration.activates = true
			_ = try await NSWorkspace.shared.open([url], withApplicationAt: bundleURL, configuration: configuration)
		}
	}
	#endif
}

public enum ApplyURLOpenerError: Error, Equatable {
	case appNotRunning(String)
}

@MainActor
public final class SharedProcessLauncher<Configuration: Encodable, RootPage: PageObject> {
	public let settings: UITestSessionSettings
	public private(set) var app: XCUIApplication?
	public private(set) var sessionGeneration = 0
	private let makeRootPage: (XCUIApplication) -> RootPage
	private let prepareForApply: (XCUIApplication) -> Void
	private let urlOpener: ApplyURLOpener

	/// - Parameter urlOpener: how apply URLs reach the app. On macOS, prefer
	///   `.workspace(bundleIdentifier:)` with the app's bundle identifier.
	public init(
		settings: UITestSessionSettings,
		makeRootPage: @escaping (XCUIApplication) -> RootPage,
		prepareForApply: @escaping (XCUIApplication) -> Void = { _ in },
		urlOpener: ApplyURLOpener = .system
	) {
		self.settings = settings
		self.makeRootPage = makeRootPage
		self.prepareForApply = prepareForApply
		self.urlOpener = urlOpener
	}

	/// Launches the app once under shared-process UI testing (`UITESTING=1`).
	public func ensureLaunched() throws -> RootPage {
		if let app, app.state == .runningForeground {
			return makeRootPage(app)
		}
		let application = XCUIApplication()
		application.terminate()
		application.launchEnvironment = [
			settings.testingKey: "1",
		]
		application.launch()
		app = application
		sessionGeneration = 1
		try application.waitForUITestReady(sessionGeneration: sessionGeneration)
		return makeRootPage(application)
	}

	/// Applies a scenario without relaunching: prepare, open the DEBUG deep link with `urlOpener`, wait for the ready marker.
	@discardableResult
	public func apply(configuration: Configuration) async throws -> RootPage {
		_ = try ensureLaunched()
		guard let app else {
			preconditionFailure("Shared-process UI test app was not launched")
		}
		sessionGeneration += 1
		let generation = sessionGeneration
		prepareForApply(app)
		let url = configuration.makeApplyDeepLinkURL(settings: settings)
		try await urlOpener.open(app, url)
		try await app.waitForUITestReadyAsync(sessionGeneration: generation)
		return makeRootPage(app)
	}
}
